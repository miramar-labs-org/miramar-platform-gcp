#!/usr/bin/env zsh
set -euo pipefail

###############################################################################
# MIRAMAR PLATFORM — ONE-TIME PROJECT BOOTSTRAP
#
# Creates if missing:
#   - miramar-platform GCP project
#   - billing link
#   - $50/month billing budget alert
#   - required APIs
#   - GitHub Workload Identity Federation pool/provider
#   - per-namespace GitHub deploy service accounts + WIF/GKE/SA IAM bindings
#   - cluster operations service account + IAM bindings
#
# Run once before miramar-platform-create. Idempotent — existing resources
# are left untouched. After completion, set WIF_PROVIDER and
# GCP_SERVICE_ACCOUNT as GitHub Actions secrets, then run
# miramar-platform-create to provision GKE and the cluster state bucket.
###############################################################################

export CLOUDSDK_CORE_DISABLE_PROMPTS=1

###############################################################################
# CONFIG
###############################################################################

PROJECT_ID="miramar-platform"

PARENT_TYPE=""
PARENT_ID=""

# Not committed (public repo). Pass it in: BILLING_ACCOUNT_ID=XXXXXX-XXXXXX-XXXXXX zsh ./gcp/bootstrap-...
# Find it with: gcloud billing accounts list
BILLING_ACCOUNT_ID="${BILLING_ACCOUNT_ID:-}"

BUDGET_NAME="Miramar Kubernetes Free Tier Guardrail"
BUDGET_AMOUNT_USD="50"

REGION="us-central1"

GHA_CLUSTER_SA_NAME="gke-cluster-ops"

GITHUB_OWNER="miramar-labs-org"

# Per-project deploy SAs (e.g. a serving repo that deploys to GKE). Each is WIF-bound to
# ITS OWN repo only (need-to-know) and set as that repo's GCP_SERVICE_ACCOUNT secret.
# (mlops-torch-triton-gke-pipeline removed 2026-11-17: repo deleted, SA deleted.)
PROJECT_NAMES=()

# The platform repo — the ONLY repo the cluster-ops SA (container.admin/storage.admin) trusts.
# Project repos never bind to it: add them to PROJECT_NAMES for their own deploy SA.
PLATFORM_REPO="miramar-platform-gcp"

PER_NAMESPACE_SERVICE_ACCOUNTS="true"

WIF_POOL_ID="github-actions"
WIF_PROVIDER_ID="github"

###############################################################################
# HELPERS
###############################################################################

log() {
  print -P "%F{cyan}==>%f $*" >&2
}

warn() {
  print -P "%F{yellow}WARNING:%f $*" >&2
}

die() {
  print -P "%F{red}ERROR:%f $*" >&2
  exit 1
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Missing required command: $1"
}

project_exists() {
  gcloud --quiet projects describe "$1" >/dev/null 2>&1
}

create_project_if_missing() {
  local project_id="$1"
  local name="$2"

  if project_exists "$project_id"; then
    log "Project already exists: ${project_id}"
    return 0
  fi

  log "Creating project: ${project_id}"

  local args=("$project_id" "--name=${name}")

  if [[ -n "$PARENT_TYPE" && -n "$PARENT_ID" ]]; then
    case "$PARENT_TYPE" in
      folder)
        args+=("--folder=${PARENT_ID}")
        ;;
      organization|org)
        args+=("--organization=${PARENT_ID}")
        ;;
      *)
        die "PARENT_TYPE must be blank, folder, or organization"
        ;;
    esac
  fi

  gcloud --quiet projects create "${args[@]}"
}

enable_base_apis_for_billing_checks() {
  log "Enabling base APIs needed for non-interactive billing checks in ${PROJECT_ID}"

  gcloud --quiet services enable \
    serviceusage.googleapis.com \
    cloudbilling.googleapis.com \
    billingbudgets.googleapis.com \
    --project "$PROJECT_ID"
}

link_billing_if_configured() {
  if [[ -z "$BILLING_ACCOUNT_ID" ]]; then
    warn "BILLING_ACCOUNT_ID is blank; not linking billing."
    return 0
  fi

  log "Checking billing for project: ${PROJECT_ID}"

  local current_billing
  current_billing="$(
    gcloud --quiet beta billing projects describe "$PROJECT_ID" \
      --billing-project="$PROJECT_ID" \
      --format='value(billingAccountName)' 2>/dev/null || true
  )"

  if [[ "$current_billing" == "billingAccounts/${BILLING_ACCOUNT_ID}" ]]; then
    log "Billing already linked: ${BILLING_ACCOUNT_ID}"
    return 0
  fi

  log "Linking billing account ${BILLING_ACCOUNT_ID} to ${PROJECT_ID}"

  gcloud --quiet beta billing projects link "$PROJECT_ID" \
    --billing-account="$BILLING_ACCOUNT_ID" \
    --billing-project="$PROJECT_ID"
}

ensure_budget_alert() {
  if [[ -z "$BILLING_ACCOUNT_ID" ]]; then
    warn "BILLING_ACCOUNT_ID is blank; skipping budget alert."
    return 0
  fi

  log "Checking billing budget alert: ${BUDGET_NAME}"

  if gcloud --quiet beta billing budgets list \
      --billing-account="$BILLING_ACCOUNT_ID" \
      --billing-project="$PROJECT_ID" \
      --format="value(displayName)" 2>/dev/null \
      | grep -qx "$BUDGET_NAME"; then
    log "Budget alert already exists: ${BUDGET_NAME}"
    return 0
  fi

  log "Creating billing budget alert: ${BUDGET_NAME}"

  gcloud --quiet beta billing budgets create \
    --billing-account="$BILLING_ACCOUNT_ID" \
    --billing-project="$PROJECT_ID" \
    --display-name="$BUDGET_NAME" \
    --budget-amount="${BUDGET_AMOUNT_USD}USD" \
    --threshold-rule=percent=0.25,basis=current-spend \
    --threshold-rule=percent=0.50,basis=current-spend \
    --threshold-rule=percent=0.75,basis=current-spend \
    --threshold-rule=percent=0.90,basis=current-spend \
    --threshold-rule=percent=1.00,basis=current-spend
}

enable_apis() {
  log "Enabling required APIs in ${PROJECT_ID}"

  gcloud --quiet services enable \
    cloudbilling.googleapis.com \
    billingbudgets.googleapis.com \
    iam.googleapis.com \
    iamcredentials.googleapis.com \
    sts.googleapis.com \
    cloudresourcemanager.googleapis.com \
    serviceusage.googleapis.com \
    artifactregistry.googleapis.com \
    container.googleapis.com \
    compute.googleapis.com \
    storage.googleapis.com \
    --project "$PROJECT_ID"
}

get_project_number() {
  gcloud --quiet projects describe "$PROJECT_ID" --format='value(projectNumber)'
}

ensure_wif_pool() {
  if gcloud --quiet iam workload-identity-pools describe "$WIF_POOL_ID" \
      --project "$PROJECT_ID" \
      --location="global" >/dev/null 2>&1; then
    log "Workload Identity Pool already exists: ${WIF_POOL_ID}"
    return 0
  fi

  log "Creating Workload Identity Pool: ${WIF_POOL_ID}"

  gcloud --quiet iam workload-identity-pools create "$WIF_POOL_ID" \
    --project="$PROJECT_ID" \
    --location="global" \
    --display-name="GitHub Actions"
}

# What the provider accepts: platform-repo jobs on main in the GitHub environment `gcp`
# (required reviewer), plus main-branch jobs of repos listed in PROJECT_NAMES. Never the whole
# org (Nov 2026 incident). The service account bindings below narrow this further.
wif_attribute_condition() {
  local app
  local cond="assertion.repository == '${GITHUB_OWNER}/${PLATFORM_REPO}' && assertion.environment == 'gcp' && assertion.ref == 'refs/heads/main'"
  (( ${#PROJECT_NAMES} )) && cond="(${cond})"
  for app in "${PROJECT_NAMES[@]}"; do
    cond+=" || (assertion.repository == '${GITHUB_OWNER}/${app}' && assertion.ref == 'refs/heads/main')"
  done
  print -r -- "$cond"
}

ensure_wif_provider() {
  local want have
  want="$(wif_attribute_condition)"

  if gcloud --quiet iam workload-identity-pools providers describe "$WIF_PROVIDER_ID" \
      --project "$PROJECT_ID" \
      --location="global" \
      --workload-identity-pool="$WIF_POOL_ID" >/dev/null 2>&1; then
    log "Workload Identity Provider already exists: ${WIF_PROVIDER_ID}"
    have="$(gcloud --quiet iam workload-identity-pools providers describe "$WIF_PROVIDER_ID" \
      --project "$PROJECT_ID" \
      --location="global" \
      --workload-identity-pool="$WIF_POOL_ID" \
      --format='value(attributeCondition)')"
    [[ "$have" == "$want" ]] && return 0
    log "Resetting provider condition (was: ${have})"
    gcloud --quiet iam workload-identity-pools providers update-oidc "$WIF_PROVIDER_ID" \
      --project="$PROJECT_ID" \
      --location="global" \
      --workload-identity-pool="$WIF_POOL_ID" \
      --attribute-condition="$want"
    return
  fi

  log "Creating GitHub OIDC provider: ${WIF_PROVIDER_ID}"

  gcloud --quiet iam workload-identity-pools providers create-oidc "$WIF_PROVIDER_ID" \
    --project="$PROJECT_ID" \
    --location="global" \
    --workload-identity-pool="$WIF_POOL_ID" \
    --display-name="GitHub OIDC" \
    --issuer-uri="https://token.actions.githubusercontent.com" \
    --attribute-mapping="google.subject=assertion.sub,attribute.actor=assertion.actor,attribute.repository=assertion.repository,attribute.repository_owner=assertion.repository_owner,attribute.ref=assertion.ref" \
    --attribute-condition="$want"
}

ensure_service_account() {
  local sa_name="$1"
  local display_name="$2"
  local sa_email="${sa_name}@${PROJECT_ID}.iam.gserviceaccount.com"

  if gcloud --quiet iam service-accounts describe "$sa_email" \
      --project "$PROJECT_ID" >/dev/null 2>&1; then
    log "Service account already exists: ${sa_email}"
  else
    log "Creating service account: ${sa_email}"

    gcloud --quiet iam service-accounts create "$sa_name" \
      --project "$PROJECT_ID" \
      --display-name="$display_name"
  fi

  echo "$sa_email"
}

add_project_iam_binding() {
  local project_id="$1"
  local member="$2"
  local role="$3"

  if gcloud --quiet projects get-iam-policy "$project_id" \
      --flatten="bindings[].members" \
      --filter="bindings.role=${role} AND bindings.members=${member}" \
      --format="value(bindings.members)" | grep -qx "$member"; then
    log "IAM binding already exists on ${project_id}: ${member} ${role}"
    return 0
  fi

  log "Adding IAM binding on ${project_id}: ${member} ${role}"

  gcloud --quiet projects add-iam-policy-binding "$project_id" \
    --member="$member" \
    --role="$role" >/dev/null
}

add_service_account_iam_binding() {
  local sa_email="$1"
  local member="$2"
  local role="$3"

  if gcloud --quiet iam service-accounts get-iam-policy "$sa_email" \
      --project "$PROJECT_ID" \
      --flatten="bindings[].members" \
      --filter="bindings.role=${role} AND bindings.members=${member}" \
      --format="value(bindings.members)" | grep -qx "$member"; then
    log "Service account IAM binding already exists: ${sa_email}: ${member} ${role}"
    return 0
  fi

  log "Adding service account IAM binding: ${sa_email}: ${member} ${role}"

  gcloud --quiet iam service-accounts add-iam-policy-binding "$sa_email" \
    --project "$PROJECT_ID" \
    --member="$member" \
    --role="$role" >/dev/null
}

sanitize_sa_name() {
  local raw="$1"
  local cleaned
  cleaned="$(echo "$raw" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9-]+/-/g; s/^-+//; s/-+$//')"

  local base="gh-${cleaned}"

  echo "${base:0:30}" | sed -E 's/-+$//'
}

###############################################################################
# MAIN
###############################################################################

require_cmd gcloud
require_cmd sed
require_cmd grep

log "Active gcloud account:"
gcloud --quiet auth list --filter=status:ACTIVE --format='value(account)' || true

log "Setting active project to ${PROJECT_ID}"
gcloud --quiet config set project "$PROJECT_ID" >/dev/null || true
# billing/quota_project is set AFTER the project is confirmed to exist —
# setting it to a deleted project poisons all subsequent API calls.

log "Creating/checking project"
create_project_if_missing "$PROJECT_ID" "Miramar Platform"

gcloud --quiet config set billing/quota_project "$PROJECT_ID" >/dev/null || true

log "Enabling base APIs before billing checks"
enable_base_apis_for_billing_checks

log "Linking billing"
link_billing_if_configured

log "Creating/checking billing budget alert"
ensure_budget_alert || warn "Budget alert creation failed; continuing."

log "Enabling required APIs"
enable_apis

PROJECT_NUMBER="$(get_project_number)"
log "PROJECT_NUMBER=${PROJECT_NUMBER}"

ensure_wif_pool
ensure_wif_provider

WIF_PROVIDER_RESOURCE="projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WIF_POOL_ID}/providers/${WIF_PROVIDER_ID}"
# Need-to-know: principals are per repository, never the whole org (Nov 2026 incident).
wif_principal_for_repo() {
  print -r -- "principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WIF_POOL_ID}/attribute.repository/${GITHUB_OWNER}/$1"
}
WIF_PRINCIPAL_SET="$(wif_principal_for_repo "$PLATFORM_REPO")"
# The GCP-admin SA trusts exactly ONE subject: platform-repo jobs running in the GitHub
# environment `gcp` (required reviewer, main only). GitHub sets the OIDC sub claim to
# repo:<owner>/<repo>:environment:<name> for such jobs; any other job/branch/repo gets no
# GCP credentials. Create the environment FIRST: scripts/gha/ensure-gcp-environment.sh.
WIF_CLUSTER_PRINCIPAL="principal://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WIF_POOL_ID}/subject/repo:${GITHUB_OWNER}/${PLATFORM_REPO}:environment:gcp"

log "WIF provider resource: ${WIF_PROVIDER_RESOURCE}"
log "WIF principal set (platform): ${WIF_PRINCIPAL_SET}"

typeset -A APP_TO_SA

if [[ "$PER_NAMESPACE_SERVICE_ACCOUNTS" == "false" ]]; then
  SHARED_SA_EMAIL="$(ensure_service_account "github-deploy" "GitHub deploy shared")"
  for APP in "${PROJECT_NAMES[@]}"; do
    add_service_account_iam_binding "$SHARED_SA_EMAIL" "$(wif_principal_for_repo "$APP")" "roles/iam.workloadIdentityUser"
  done
  add_project_iam_binding "$PROJECT_ID" "serviceAccount:${SHARED_SA_EMAIL}" "roles/container.clusterViewer"
  add_project_iam_binding "$PROJECT_ID" "serviceAccount:${SHARED_SA_EMAIL}" "roles/iam.serviceAccountUser"
fi

for APP in "${PROJECT_NAMES[@]}"; do
  if [[ "$PER_NAMESPACE_SERVICE_ACCOUNTS" == "true" ]]; then
    SA_NAME="$(sanitize_sa_name "github-deploy-${APP}")"
    SA_EMAIL="$(ensure_service_account "$SA_NAME" "GitHub deploy for ${APP}")"

    add_service_account_iam_binding "$SA_EMAIL" "$(wif_principal_for_repo "$APP")" "roles/iam.workloadIdentityUser"
    add_project_iam_binding "$PROJECT_ID" "serviceAccount:${SA_EMAIL}" "roles/container.clusterViewer"
    add_project_iam_binding "$PROJECT_ID" "serviceAccount:${SA_EMAIL}" "roles/iam.serviceAccountUser"
  else
    SA_EMAIL="$SHARED_SA_EMAIL"
  fi

  APP_TO_SA[$APP]="$SA_EMAIL"
done

# Cluster management SA
CLUSTER_SA_NAME="$(sanitize_sa_name "$GHA_CLUSTER_SA_NAME")"
GHA_CLUSTER_SA="${CLUSTER_SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"

ensure_service_account "$CLUSTER_SA_NAME" "GKE cluster operations"
add_service_account_iam_binding "$GHA_CLUSTER_SA" "$WIF_CLUSTER_PRINCIPAL" "roles/iam.workloadIdentityUser"
# Reconcile: each SA's workloadIdentityUser members must be EXACTLY its declared repo
# principal. Anything else (the pre-Nov-2026 org-wide attribute.repository_owner principal,
# other repos, hand-added grants) is revoked so re-runs never leave stale trust behind.
reconcile_wif_members() {  # sa_email expected_member
  local sa="$1" want="$2" m
  for m in $(gcloud --quiet iam service-accounts get-iam-policy "$sa" --project "$PROJECT_ID" \
      --flatten="bindings[].members" --filter="bindings.role=roles/iam.workloadIdentityUser" \
      --format="value(bindings.members)"); do
    [[ "$m" == "$want" ]] && continue
    log "Revoking stale WIF member on ${sa}: ${m}"
    gcloud --quiet iam service-accounts remove-iam-policy-binding "$sa" --project "$PROJECT_ID" \
      --role=roles/iam.workloadIdentityUser --member="$m" >/dev/null
  done
}
reconcile_wif_members "$GHA_CLUSTER_SA" "$WIF_CLUSTER_PRINCIPAL"
if [[ "$PER_NAMESPACE_SERVICE_ACCOUNTS" == "true" ]]; then
  for APP in "${PROJECT_NAMES[@]}"; do
    reconcile_wif_members "${APP_TO_SA[$APP]}" "$(wif_principal_for_repo "$APP")"
  done
fi
add_project_iam_binding "$PROJECT_ID" "serviceAccount:${GHA_CLUSTER_SA}" "roles/container.admin"
add_project_iam_binding "$PROJECT_ID" "serviceAccount:${GHA_CLUSTER_SA}" "roles/storage.admin"
add_project_iam_binding "$PROJECT_ID" "serviceAccount:${GHA_CLUSTER_SA}" "roles/artifactregistry.admin"
add_project_iam_binding "$PROJECT_ID" "serviceAccount:${GHA_CLUSTER_SA}" "roles/serviceusage.serviceUsageConsumer"
# Terraform reads instance group managers after node pool creation to confirm state
add_project_iam_binding "$PROJECT_ID" "serviceAccount:${GHA_CLUSTER_SA}" "roles/compute.viewer"
# NO roles/compute.instanceAdmin: it let any workflow `gcloud compute instances create` GPU VMs
# (the Nov 2026 miner path). Revoked here if an older bootstrap granted it. GPU nodes come only
# from GKE node pools (roles/container.admin), bounded by the GPU quota caps
# (scripts/gcp/lockdown-gpu.sh).
for _r in roles/compute.instanceAdmin roles/compute.instanceAdmin.v1 roles/compute.admin roles/editor roles/owner; do
  if gcloud --quiet projects get-iam-policy "$PROJECT_ID" --flatten="bindings[].members" \
      --filter="bindings.role=${_r} AND bindings.members=serviceAccount:${GHA_CLUSTER_SA}" \
      --format="value(bindings.role)" | grep -q .; then
    log "Revoking ${_r} from ${GHA_CLUSTER_SA}"
    gcloud --quiet projects remove-iam-policy-binding "$PROJECT_ID" \
      --member="serviceAccount:${GHA_CLUSTER_SA}" --role="$_r" >/dev/null
  fi
done
# GCP Platform Create reserves a global static IP + managed SSL cert for the GKE Gateway
add_project_iam_binding "$PROJECT_ID" "serviceAccount:${GHA_CLUSTER_SA}" "roles/compute.loadBalancerAdmin"

# Node identity: dedicated minimal SA (gcp/terraform*/variables.tf node_service_account_id),
# never the default Compute SA (roles/editor + cloud-platform scope = any pod can launch VMs).
NODE_SA_EMAIL="$(ensure_service_account "gke-nodes" "GKE node identity (minimal)")"
for _r in roles/logging.logWriter roles/monitoring.metricWriter roles/monitoring.viewer \
    roles/stackdriver.resourceMetadata.writer roles/artifactregistry.reader; do
  add_project_iam_binding "$PROJECT_ID" "serviceAccount:${NODE_SA_EMAIL}" "$_r"
done
add_service_account_iam_binding "$NODE_SA_EMAIL" "serviceAccount:${GHA_CLUSTER_SA}" "roles/iam.serviceAccountUser"
# Old grant on the default Compute SA is no longer needed -- revoke it (no-op if absent).
DEFAULT_COMPUTE_SA="${PROJECT_NUMBER}-compute@developer.gserviceaccount.com"
gcloud --quiet iam service-accounts remove-iam-policy-binding "$DEFAULT_COMPUTE_SA" --project "$PROJECT_ID" \
  --member="serviceAccount:${GHA_CLUSTER_SA}" --role=roles/iam.serviceAccountUser >/dev/null 2>&1 || true
log "Cluster management SA: ${GHA_CLUSTER_SA}"

###############################################################################
# OUTPUT
###############################################################################

cat <<OUT

===============================================================================
BOOTSTRAP COMPLETE
===============================================================================

Project:
  ${PROJECT_ID}

Billing budget alert:
  ${BUDGET_NAME}
  ${BUDGET_AMOUNT_USD} USD/month

GitHub owner:
  ${GITHUB_OWNER}

Workload Identity Provider:
  ${WIF_PROVIDER_RESOURCE}

Cluster management SA (set as GCP_SERVICE_ACCOUNT secret for cluster workflows):
  ${GHA_CLUSTER_SA}

Namespaces and deploy service accounts:
OUT

for APP in "${PROJECT_NAMES[@]}"; do
  echo "  ${APP}: ${APP_TO_SA[$APP]}"
done

cat <<OUT

Next steps:
  1. Set these GitHub Actions secrets in miramar-labs-org/miramar-platform-gcp:
       WIF_PROVIDER        = ${WIF_PROVIDER_RESOURCE}
       GCP_SERVICE_ACCOUNT = ${GHA_CLUSTER_SA}

  2. Run the "Miramar Platform Create" workflow to provision GKE and storage.

OUT

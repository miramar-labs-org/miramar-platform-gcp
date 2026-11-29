#!/usr/bin/env bash
# Lock the GCP project down so a stolen CI identity can't launch GPUs (Nov 2026 incident).
# Run from your workstation with your own gcloud login (project owner). Idempotent.
#
#   scripts/gcp/lockdown-gpu.sh                  # read-only audit (default; changes nothing)
#   scripts/gcp/lockdown-gpu.sh --quota          # cap project GPUs (all regions) at GPU_CAP (default 1)
#   scripts/gcp/lockdown-gpu.sh --apis           # disable GPU-capable APIs we don't use (Vertex, TPU, ...)
#   scripts/gcp/lockdown-gpu.sh --default-sa     # strip roles/editor from the default Compute SA
#   scripts/gcp/lockdown-gpu.sh --killswitch BILLING_ACCOUNT_ID AMOUNT_USD
#                                                # monthly budget -> Pub/Sub -> function that unlinks billing
#
# Layering: quota cap (hard, can't be raised by CI SAs) > API disable > IAM > billing kill switch
# (lags hours; bounds the bill). Combine flags freely.
set -euo pipefail

PROJECT="${PROJECT:-miramar-platform}"
GPU_CAP="${GPU_CAP:-1}" # GKE GPU pool is one L4 node
# GPU-capable services the platform does not use. run.googleapis.com is deliberately NOT here:
# the gen2 kill-switch function runs on Cloud Run (CI SAs have no run.* permissions anyway).
UNUSED_GPU_APIS=(aiplatform.googleapis.com notebooks.googleapis.com tpu.googleapis.com
  batch.googleapis.com dataproc.googleapis.com ml.googleapis.com composer.googleapis.com
  workstations.googleapis.com)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

log() { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33mWARN:\033[0m %s\n' "$*"; }

audit() {
  log "Compute instances (any GPU VM here that you didn't create = active compromise)"
  gcloud compute instances list --project "$PROJECT" \
    --format='table(name,zone.basename(),machineType.basename(),status,creationTimestamp,guestAccelerators[0].acceleratorType.basename())'
  log "GKE clusters + node pools"
  for c in $(gcloud container clusters list --project "$PROJECT" --format='value(name)'); do
    loc="$(gcloud container clusters list --project "$PROJECT" --filter="name=$c" --format='value(location)')"
    gcloud container node-pools list --project "$PROJECT" --cluster "$c" --location "$loc" \
      --format="table[no-heading](\"$c\",name,config.machineType,config.accelerators[0].acceleratorType,config.serviceAccount)"
  done
  log "Enabled GPU-capable APIs (should be none of: ${UNUSED_GPU_APIS[*]})"
  gcloud services list --enabled --project "$PROJECT" --format='value(config.name)' |
    grep -xF -f <(printf '%s\n' "${UNUSED_GPU_APIS[@]}" run.googleapis.com) || echo "(none)"
  if gcloud services list --enabled --project "$PROJECT" --format='value(config.name)' | grep -qx aiplatform.googleapis.com; then
    log "Vertex custom jobs (all regions)"
    for r in $(gcloud compute regions list --project "$PROJECT" --format='value(name)'); do
      gcloud ai custom-jobs list --project "$PROJECT" --region "$r" --format='value(displayName,state,createTime)' 2>/dev/null | sed "s/^/$r  /"
    done
  fi
  log "GPU quota (project-wide)"
  gcloud compute project-info describe --project "$PROJECT" --format=json |
    python3 -I -c 'import json,sys
for q in json.load(sys.stdin)["quotas"]:
    if "GPUS" in q["metric"]: print("  %-30s limit=%g usage=%g" % (q["metric"], q["limit"], q["usage"]))'
  log "Service accounts + user-managed keys (any key = static credential; there should be none)"
  for sa in $(gcloud iam service-accounts list --project "$PROJECT" --format='value(email)'); do
    keys="$(gcloud iam service-accounts keys list --iam-account "$sa" --managed-by user --format='value(name.basename())' | wc -l)"
    printf '  %-70s user-keys=%s\n' "$sa" "$keys"
  done
  log "Project IAM: who holds powerful roles"
  gcloud projects get-iam-policy "$PROJECT" --flatten='bindings[].members' \
    --format='table(bindings.role,bindings.members)'
  log "Audit log: create/IAM/quota activity during the incident window (2026-11-14..17)"
  gcloud logging read --project "$PROJECT" --limit 200 --format='table(timestamp,protoPayload.authenticationInfo.principalEmail,protoPayload.methodName,protoPayload.resourceName.basename())' \
    'logName:"cloudaudit.googleapis.com%2Factivity" AND timestamp>="2026-11-14T00:00:00Z" AND timestamp<="2026-11-17T23:59:59Z" AND (protoPayload.methodName:("insert" OR "create" OR "SetIamPolicy" OR "setIamPolicy" OR "Quota" OR "EnableService" OR "CreateServiceAccountKey"))' ||
    warn "log read failed (Admin Activity logs are kept 400 days; check permissions)"
}

do_quota() {
  log "Capping GPUS_ALL_REGIONS at ${GPU_CAP} (covers every GPU type in every region; decreases apply immediately)"
  gcloud beta quotas preferences create --project "$PROJECT" --service=compute.googleapis.com \
    --quota-id=GPUS-ALL-REGIONS-per-project --preferred-value="$GPU_CAP" \
    --preference-id=gpu-lockdown-cap --justification="Nov 2026 incident: cap GPUs" \
    --allow-quota-decrease-below-usage 2>/dev/null ||
    gcloud beta quotas preferences update gpu-lockdown-cap --project "$PROJECT" \
      --service=compute.googleapis.com --quota-id=GPUS-ALL-REGIONS-per-project \
      --preferred-value="$GPU_CAP" --allow-quota-decrease-below-usage
  gcloud beta quotas preferences describe gpu-lockdown-cap --project "$PROJECT" \
    --format='value(quotaConfig.preferredValue,quotaConfig.grantedValue)'
}

do_apis() {
  local enabled
  enabled="$(gcloud services list --enabled --project "$PROJECT" --format='value(config.name)')"
  for api in "${UNUSED_GPU_APIS[@]}"; do
    if grep -qx "$api" <<<"$enabled"; then
      log "Disabling $api"
      gcloud services disable "$api" --project "$PROJECT" --force
    fi
  done
}

do_default_sa() {
  local num sa
  num="$(gcloud projects describe "$PROJECT" --format='value(projectNumber)')"
  sa="${num}-compute@developer.gserviceaccount.com"
  log "Removing roles/editor from ${sa} (GKE nodes now use gke-nodes@; verify node pools first)"
  if gcloud container node-pools list --project "$PROJECT" --cluster "$(gcloud container clusters list --project "$PROJECT" --format='value(name)' | head -1)" \
    --location "$(gcloud container clusters list --project "$PROJECT" --format='value(location)' | head -1)" \
    --format='value(config.serviceAccount)' 2>/dev/null | grep -qE '^(default|.*-compute@developer)'; then
    warn "a node pool still runs as the default SA -- apply terraform (gke-nodes) first; skipping"
    return 0
  fi
  gcloud projects remove-iam-policy-binding "$PROJECT" --member="serviceAccount:${sa}" \
    --role=roles/editor >/dev/null 2>&1 && echo "removed" || echo "(not bound)"
}

do_killswitch() {
  local acct="$1" amount="$2" topic="billing-killswitch" fsa bsa r
  [[ "$amount" =~ ^[0-9]+$ ]] || { echo "AMOUNT_USD must be an integer" >&2; exit 1; }
  fsa="billing-killswitch@${PROJECT}.iam.gserviceaccount.com"
  # Cloud Build would otherwise run as the default Compute SA, which --default-sa leaves with no
  # roles (so the build fails). Give the build its own SA instead of re-granting the default one.
  bsa="killswitch-build@${PROJECT}.iam.gserviceaccount.com"
  log "Enabling budget/pubsub/functions APIs"
  gcloud services enable billingbudgets.googleapis.com cloudbilling.googleapis.com pubsub.googleapis.com \
    cloudfunctions.googleapis.com run.googleapis.com cloudbuild.googleapis.com eventarc.googleapis.com \
    --project "$PROJECT"
  gcloud pubsub topics describe "$topic" --project "$PROJECT" >/dev/null 2>&1 ||
    gcloud pubsub topics create "$topic" --project "$PROJECT"
  gcloud iam service-accounts describe "$fsa" --project "$PROJECT" >/dev/null 2>&1 ||
    gcloud iam service-accounts create billing-killswitch --project "$PROJECT" --display-name="Billing kill switch"
  # Needed to unlink billing from this project (and nothing else).
  gcloud projects add-iam-policy-binding "$PROJECT" --member="serviceAccount:${fsa}" \
    --role=roles/billing.projectManager --condition=None >/dev/null
  gcloud iam service-accounts describe "$bsa" --project "$PROJECT" >/dev/null 2>&1 ||
    gcloud iam service-accounts create killswitch-build --project "$PROJECT" --display-name="Kill switch function build"
  for r in roles/logging.logWriter roles/artifactregistry.writer roles/storage.objectViewer; do
    gcloud projects add-iam-policy-binding "$PROJECT" --member="serviceAccount:${bsa}" \
      --role="$r" --condition=None >/dev/null
  done
  log "Deploying function (unlinks billing when cost > budget)"
  # First deploy after enabling Eventarc can 403 while its permissions propagate; retry once.
  local deploy=(gcloud functions deploy billing-killswitch --gen2 --project "$PROJECT" --region us-east1
    --runtime python312 --entry-point stop_billing --source "${SCRIPT_DIR}/billing-killswitch"
    --trigger-topic "$topic" --service-account "$fsa" --trigger-service-account "$fsa"
    --build-service-account "projects/${PROJECT}/serviceAccounts/${bsa}"
    --set-env-vars "PROJECT_ID=${PROJECT}" --no-allow-unauthenticated --max-instances 1)
  "${deploy[@]}" || {
    warn "deploy failed; retrying in 90s (Eventarc/IAM propagation)"
    sleep 90
    "${deploy[@]}"
  }
  # The trigger calls the function as $fsa; without run.invoker every budget message is rejected
  # (401) and the kill switch silently never fires.
  gcloud run services add-iam-policy-binding billing-killswitch --region us-east1 --project "$PROJECT" \
    --member="serviceAccount:${fsa}" --role=roles/run.invoker >/dev/null
  log "Budget ${amount} USD/month on ${PROJECT} -> ${topic} (alerts at 50/90/100%)"
  if ! gcloud billing budgets list --billing-account "$acct" --format='value(displayName)' | grep -qx "${PROJECT}-killswitch"; then
    gcloud billing budgets create --billing-account "$acct" --display-name "${PROJECT}-killswitch" \
      --budget-amount "${amount}USD" --filter-projects "projects/${PROJECT}" \
      --threshold-rule percent=0.5 --threshold-rule percent=0.9 --threshold-rule percent=1.0 \
      --notifications-rule-pubsub-topic "projects/${PROJECT}/topics/${topic}"
  else
    warn "budget ${PROJECT}-killswitch exists; edit amount in the console if needed"
  fi
}

[[ $# -eq 0 ]] && {
  audit
  exit 0
}
while [[ $# -gt 0 ]]; do
  case "$1" in
  --audit) audit ;;
  --quota) do_quota ;;
  --apis) do_apis ;;
  --default-sa) do_default_sa ;;
  --killswitch)
    do_killswitch "${2:?billing account id}" "${3:?amount USD}"
    shift 2
    ;;
  *)
    echo "unknown flag: $1" >&2
    exit 2
    ;;
  esac
  shift
done

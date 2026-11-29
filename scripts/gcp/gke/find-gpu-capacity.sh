#!/usr/bin/env bash
# Find where each GPU type is offered and whether quota allows it. Read-only.
#
# Never creates instances. The old version probed capacity by creating (and deleting) GPU VMs,
# which is exactly what the Nov 2026 attacker abused; physical stock can't be known without
# trying, so this reports what *could* run and leaves the attempt to GKE Expand GPU.
#
# Tiers (cheapest first):
#   [QUOTA OK]        regional quota and the project-wide GPU cap both have headroom
#   [REQUEST QUOTA]   the zone offers it, but regional quota or GPUS_ALL_REGIONS is 0/used up
#
# Usage:
#   ./find-gpu-capacity.sh [region_filter]
#
# Examples:
#   ./find-gpu-capacity.sh              # all US regions (default)
#   ./find-gpu-capacity.sh us-central1  # us-central1 only
#   ./find-gpu-capacity.sh ""           # all regions globally

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TFVARS="${SCRIPT_DIR}/../../../gcp/terraform/terraform.tfvars"
tfvar() { grep -E "^[[:space:]]*$1[[:space:]]*=" "$TFVARS" 2>/dev/null | head -1 | sed 's/.*=[[:space:]]*//' | tr -d "\"' "; }
PROJECT="${GCP_PROJECT_ID:-$(tfvar project_id)}"
CLUSTER_ZONE="$(tfvar zone)"
REGION_FILTER="${1-us-}"
[[ -n "$PROJECT" ]] || {
  echo "ERROR: no project (set GCP_PROJECT_ID or project_id in $TFVARS)" >&2
  exit 1
}

# GPU types: name  machine_type  on_demand_cost  spot_cost  quota_metric
GPU_TYPES=(
  "nvidia-tesla-p4   n1-standard-4  0.42  0.13  NVIDIA_P4_GPUS"
  "nvidia-tesla-t4   n1-standard-4  0.54  0.16  NVIDIA_T4_GPUS"
  "nvidia-l4         g2-standard-4  0.74  0.22  NVIDIA_L4_GPUS"
  "nvidia-tesla-p100 n1-standard-8  1.46  0.44  NVIDIA_P100_GPUS"
  "nvidia-tesla-v100 n1-standard-8  2.48  0.74  NVIDIA_V100_GPUS"
)

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Run gcloud; on failure print its error and stop (a disabled SA or missing role must be visible).
gc() {
  if ! gcloud "$@" --project "$PROJECT" 2>"$TMP/err"; then
    echo "ERROR: gcloud $1 $2 failed:" >&2
    sed 's/^/  /' "$TMP/err" >&2
    exit 1
  fi
}

# headroom METRIC JSON_FILE -> limit-usage (0 if the metric is absent)
headroom() {
  python3 -I -c 'import json,sys
q={x["metric"]:x for x in json.load(open(sys.argv[2])).get("quotas",[])}.get(sys.argv[1])
print(int(q["limit"]-q["usage"]) if q else 0)' "$1" "$2"
}

echo "Project      : $PROJECT"
echo "Cluster zone : ${CLUSTER_ZONE:-unknown}"
echo "Region filter: ${REGION_FILTER:-all}"
echo ""

gc compute project-info describe --format=json >"$TMP/project.json"
GLOBAL_FREE="$(headroom GPUS_ALL_REGIONS "$TMP/project.json")"
echo "Project-wide GPU cap headroom (GPUS_ALL_REGIONS): $GLOBAL_FREE"
echo ""

: >"$TMP/rows"
for entry in "${GPU_TYPES[@]}"; do
  read -r gpu machine od_cost spot_cost metric <<<"$entry"
  filter="name=${gpu}"
  [[ -n "$REGION_FILTER" ]] && filter="${filter} AND zone~${REGION_FILTER}"
  zones="$(gc compute accelerator-types list --filter="$filter" --format='value(zone.basename())' | sort -u)"
  [[ -z "$zones" ]] && continue
  while IFS= read -r zone; do
    region="${zone%-*}"
    [[ -f "$TMP/region-$region.json" ]] || gc compute regions describe "$region" --format=json >"$TMP/region-$region.json"
    for spot in false true; do
      m="$metric" cost="$od_cost"
      [[ "$spot" == "true" ]] && m="PREEMPTIBLE_${metric}" cost="$spot_cost"
      free="$(headroom "$m" "$TMP/region-$region.json")"
      if ((free > 0 && GLOBAL_FREE > 0)); then
        tier="QUOTA OK"
      elif ((free > 0)); then
        tier="REQUEST QUOTA: GPUS_ALL_REGIONS"
      else
        tier="REQUEST QUOTA: $m in $region"
      fi
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$cost" "$zone" "$gpu" "$machine" "$spot" "$tier" >>"$TMP/rows"
    done
  done <<<"$zones"
done

if [[ ! -s "$TMP/rows" ]]; then
  echo "No zone matching '${REGION_FILTER}' offers any of: ${GPU_TYPES[*]%% *}"
  exit 0
fi

echo "Offered GPU options (quota-ready first, then cheapest):"
echo ""
awk -F'\t' -v OFS='\t' '{ print ($6 == "QUOTA OK" ? 0 : 1), $0 }' "$TMP/rows" |
  sort -t$'\t' -k1,1n -k2,2n | head -n 15 |
  awk -F'\t' -v cz="$CLUSTER_ZONE" '{
    printf "  $%-5s %-9s %-15s %-18s %-14s [%s]%s\n", $2, ($6 == "true" ? "spot" : "on-demand"),
      $3, $4, $5, $7, ($3 == cz ? "  (cluster zone)" : "") }'

echo ""
echo "============================================================"
best="$(awk -F'\t' '$6 == "QUOTA OK"' "$TMP/rows" | sort -t$'\t' -k1,1n | head -1)"
if [[ -n "$best" ]]; then
  IFS=$'\t' read -r cost zone gpu machine spot _ <<<"$best"
  echo "Cheapest quota-ready option: \$$cost/hr, $gpu on $machine in $zone (spot=$spot)."
  echo "Physical stock isn't checked; if GKE Expand GPU reports ZONE_RESOURCE_POOL_EXHAUSTED, try the next row."
  if [[ -n "$CLUSTER_ZONE" && "$zone" != "$CLUSTER_ZONE" ]]; then
    echo "The cluster is in $CLUSTER_ZONE: update zone/region in gcp/terraform/terraform.tfvars and"
    echo "gcp/terraform-gpu/gpu.tfvars, then GKE Restore GPU -> Platform Destroy -> Platform Create."
  fi
  echo "Then run GKE Expand GPU with gpu_type=$gpu machine_type=$machine spot=$spot."
else
  echo "No option has quota headroom."
  ((GLOBAL_FREE > 0)) || echo "GPUS_ALL_REGIONS is 0 (incident lockdown). Raise it deliberately: scripts/gcp/lockdown-gpu.sh --quota (GPU_CAP=1)."
  echo "Quotas: https://console.cloud.google.com/iam-admin/quotas?project=$PROJECT"
fi

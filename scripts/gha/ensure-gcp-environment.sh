#!/usr/bin/env bash
# Create/reconcile the GitHub environment `gcp` on the platform repo: required reviewer
# (you) + deployable from `main` only. The GCP-admin service account's WIF binding trusts
# ONLY jobs in this environment (gcp/bootstrap-miramar-platform.zsh), so every GCP job
# waits for a human approval and no other branch can mint GCP credentials.
#
# Run with your interactive gh login (repo admin). Idempotent.
# Usage: scripts/gha/ensure-gcp-environment.sh [reviewer-login]   (default: gh user)
set -euo pipefail

REPO="${REPO:-miramar-labs-org/miramar-platform-gcp}"
ENV_NAME="gcp"
REVIEWER="${1:-$(gh api user --jq .login)}"
REVIEWER_ID="$(gh api "users/${REVIEWER}" --jq .id)"

echo "==> ${REPO}: environment '${ENV_NAME}', reviewer ${REVIEWER} (${REVIEWER_ID}), branch main"
gh api -X PUT "repos/${REPO}/environments/${ENV_NAME}" --input - >/dev/null <<JSON
{
  "wait_timer": 0,
  "prevent_self_review": false,
  "reviewers": [{ "type": "User", "id": ${REVIEWER_ID} }],
  "deployment_branch_policy": { "protected_branches": false, "custom_branch_policies": true }
}
JSON

if ! gh api "repos/${REPO}/environments/${ENV_NAME}/deployment-branch-policies" \
  --jq '.branch_policies[] | select(.type == "branch") | .name' | grep -qx main; then
  gh api -X POST "repos/${REPO}/environments/${ENV_NAME}/deployment-branch-policies" \
    -f name=main -f type=branch >/dev/null
fi

gh api "repos/${REPO}/environments/${ENV_NAME}" \
  --jq '"rules: " + ([.protection_rules[].type] | join(",")) + "  branches: custom"'
gh api "repos/${REPO}/environments/${ENV_NAME}/deployment-branch-policies" \
  --jq '"allowed: " + ([.branch_policies[].name] | join(","))'

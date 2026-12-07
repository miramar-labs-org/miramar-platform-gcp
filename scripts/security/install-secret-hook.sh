#!/usr/bin/env bash
# install-secret-hook.sh — block commits that contain a secret, in one or more local clones.
#
#   scripts/security/install-secret-hook.sh [REPO_DIR...]     default: this repo
#
# Works for any repo, including private ones, where GitHub push protection is not available.
# The hook uses a copy of the rules outside the clone, so it keeps working whatever branch this
# repo is on. Re-run to update. Never replaces a pre-commit hook it did not write.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MARKER="# miramar-secret-hook"

BIN="$("$ROOT/scripts/security/gitleaks.sh" --print-path)"
CONFIG="$(dirname "$(dirname "$BIN")")/gitleaks.toml"
install -m 0644 "$ROOT/.gitleaks.toml" "$CONFIG"

[[ $# -gt 0 ]] || set -- "$ROOT"

status=0
for repo in "$@"; do
  hooks="$(git -C "$repo" rev-parse --path-format=absolute --git-path hooks)"
  hook="$hooks/pre-commit"
  if [[ -e "$hook" ]] && ! grep -qF "$MARKER" "$hook"; then
    echo "SKIPPED $repo: it already has a pre-commit hook ($hook)" >&2
    status=1
    continue
  fi
  mkdir -p "$hooks"
  cat >"$hook" <<EOF
#!/usr/bin/env bash
$MARKER — written by miramar-platform-gcp/scripts/security/install-secret-hook.sh
if ! "$BIN" git --staged --pre-commit --config "$CONFIG" --redact=100 --no-banner --verbose --ignore-gitleaks-allow .; then
  echo "Commit blocked: secret found, or the scan could not run. Remove the value; if it was ever pushed, revoke it." >&2
  exit 1
fi
EOF
  chmod 0755 "$hook"
  echo "installed $hook"
done
exit "$status"

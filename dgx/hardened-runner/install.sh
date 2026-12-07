#!/usr/bin/env bash
# Install or upgrade the hardened GitHub Actions runner on the DGX. Run by hand, never from a job.
#
# First install (the registration token is read from stdin, so it stays out of the process list):
#   gh api -X POST orgs/miramar-labs-org/actions/runners/registration-token --jq .token \
#     | sudo dgx/hardened-runner/install.sh [--group <runner group>]
#
# Upgrade (keeps the registration; stops a running job): update VERSION and SHA256, then
#   sudo dgx/hardened-runner/install.sh
#
# Options: --name, --labels, --group, --skip-registration (install only; used by CI)
set -euo pipefail

# Self-update is off because jobs can't write the program files. GitHub stops sending jobs to a
# runner more than 30 days behind a release, so bump these monthly.
VERSION=2.338.2
SHA256=670adb2f268fe21dcbb58b3db0e0aa9d5b3bddfe2c651481336e561ff86de945

ORG_URL=https://github.com/miramar-labs-org
RUNNER_USER=gh-runner
DIR=/opt/gh-runner
STATE=/var/lib/gh-runner
UNIT=gh-runner.service
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

name="$(hostname)-hardened"
labels=dgx-hardened-test
group=Default
register=true

while [[ $# -gt 0 ]]; do
  case "$1" in
    --name)
      name="$2"
      shift 2
      ;;
    --labels)
      labels="$2"
      shift 2
      ;;
    --group)
      group="$2"
      shift 2
      ;;
    --skip-registration)
      register=false
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

[[ $EUID -eq 0 ]] || {
  echo "ERROR: run with sudo" >&2
  exit 1
}
[[ "$(uname -m)" == aarch64 ]] || {
  echo "ERROR: the pinned runner is arm64 only" >&2
  exit 1
}
[[ -f "$DIR/.runner" ]] && register=false

token=""
if $register; then
  [[ -t 0 ]] && echo "Paste the registration token:" >&2
  IFS= read -rs token || true
  [[ -n "$token" ]] || {
    echo "ERROR: no registration token on stdin" >&2
    exit 1
  }
fi

# Build the new install beside the live one, so a failure leaves the live one alone.
stage="$DIR.new"
tarball="$(mktemp)"
trap 'rm -rf "$stage" "$tarball"' EXIT
rm -rf "$stage"
curl -fsSL --retry 3 -o "$tarball" \
  "https://github.com/actions/runner/releases/download/v$VERSION/actions-runner-linux-arm64-$VERSION.tar.gz"
echo "$SHA256  $tarball" | sha256sum --check --quiet
install -d -m 0755 "$stage"
tar xzf "$tarball" -C "$stage" --no-same-owner
install -m 0644 "$HERE/resolv.conf" "$stage/resolv.conf"

if ! id "$RUNNER_USER" &>/dev/null; then
  useradd --system --user-group --no-create-home --home-dir "$STATE" --shell /usr/sbin/nologin "$RUNNER_USER"
fi

if $register; then
  # Registration writes to the top folder, so the runner account owns it for this step only.
  install -d -o "$RUNNER_USER" -g "$RUNNER_USER" "$stage/_diag"
  chown "$RUNNER_USER:$RUNNER_USER" "$stage"
  # No default labels: a job asking only for "self-hosted" must not land here.
  (
    cd "$stage"
    HOME="$stage/_diag" ACTIONS_RUNNER_INPUT_TOKEN="$token" \
      setpriv --reuid "$RUNNER_USER" --regid "$RUNNER_USER" --clear-groups --no-new-privs \
      ./bin/Runner.Listener configure --unattended --disableupdate --no-default-labels \
      --url "$ORG_URL" --name "$name" --labels "$labels" --runnergroup "$group" --work "$STATE/_work"
  )
  rm -rf "$stage/_diag"
elif [[ -f "$DIR/.runner" ]]; then
  cp "$DIR"/.runner "$DIR"/.credentials "$DIR"/.credentials_rsaparams "$stage/"
fi

# Jobs can read the program files but not change them. Logs go to the folder wiped between jobs.
ln -s "$STATE/_diag" "$stage/_diag"
chown -hR root:root "$stage"
chmod -R u=rwX,go=rX "$stage"
for f in "$stage"/.runner "$stage"/.credentials "$stage"/.credentials_rsaparams; do
  [[ -f "$f" ]] || continue
  chown "root:$RUNNER_USER" "$f"
  chmod 0640 "$f"
done

if systemctl is-active --quiet "$UNIT"; then systemctl stop "$UNIT"; fi
rm -rf "$DIR"
mv "$stage" "$DIR"
install -m 0644 "$HERE/$UNIT" "/etc/systemd/system/$UNIT"
systemctl daemon-reload

if [[ -f "$DIR/.runner" ]]; then
  systemctl enable --now "$UNIT"
  echo "Runner $VERSION is running. Logs: journalctl -u $UNIT -f"
else
  echo "Runner $VERSION is installed but not registered or started."
fi

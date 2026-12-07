#!/usr/bin/env bash
# Remove the hardened runner from the DGX: service, files and account. Run by hand with sudo.
set -euo pipefail

[[ $EUID -eq 0 ]] || {
  echo "ERROR: run with sudo" >&2
  exit 1
}

name=""
if [[ -f /opt/gh-runner/.runner ]]; then
  # The runner writes this file with a byte order mark.
  name="$(python3 -c 'import json; print(json.load(open("/opt/gh-runner/.runner", encoding="utf-8-sig"))["agentName"])')"
fi

if [[ -f /etc/systemd/system/gh-runner.service ]]; then
  systemctl disable --now gh-runner.service
  rm -f /etc/systemd/system/gh-runner.service
  systemctl daemon-reload
fi
rm -rf /opt/gh-runner /opt/gh-runner.new /var/lib/gh-runner
if id gh-runner &>/dev/null; then userdel gh-runner; fi

echo "Removed from this machine."
if [[ -n "$name" ]]; then
  echo "Now take it off GitHub (as yourself, not root): scripts/gha/unregister-runner.sh $name"
fi
echo "Then remove runner-breakout-test.yaml from the runner group's selected workflows."

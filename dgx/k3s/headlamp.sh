#!/usr/bin/env bash
set -euo pipefail

# Opens Headlamp, the Kubernetes web UI, to your Tailscale network until you press Ctrl-C.
# Run it on the k3s host. It switches Headlamp on, prints the address and a one-hour login
# token, and switches Headlamp off again when it ends.
#
#   headlamp.sh          view-only login, without secrets
#   headlamp.sh --admin  cluster-admin login; the account exists only while this runs

NS=headlamp
PORT=8444

admin=false
case "${1:-}" in
"") ;;
--admin) admin=true ;;
*) echo "usage: $0 [--admin]" >&2 && exit 2 ;;
esac

drop_admin() {
  kubectl delete clusterrolebinding headlamp-admin --ignore-not-found
  kubectl -n "$NS" delete serviceaccount headlamp-admin --ignore-not-found
}

tls_dir="$(mktemp -d)"
cleanup() {
  rm -rf "$tls_dir"
  # Each step runs even if the one before it fails.
  drop_admin || echo "WARNING: could not delete the headlamp-admin account" >&2
  kubectl -n "$NS" scale deployment headlamp --replicas=0 || echo "WARNING: Headlamp is still on" >&2
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

drop_admin # left over if an earlier run was killed

address="$(tailscale ip -4)"
host="$(tailscale status --json | jq -r '.CertDomains[0] // empty')"
[[ -n "$host" ]] || { echo "Tailscale HTTPS certificates are off for this network" >&2 && exit 1; }

# Tailscale returns its cached certificate, and renews it when it is close to expiry.
# shellcheck disable=SC2024 # the file is in our own temp directory
sudo tailscale cert --cert-file - --key-file - "$host" >"$tls_dir/both.pem"
openssl x509 -in "$tls_dir/both.pem" -noout -checkend 3600 >/dev/null
sed -n '/BEGIN CERTIFICATE/,/END CERTIFICATE/p' "$tls_dir/both.pem" >"$tls_dir/tls.crt"
sed -n '/BEGIN .*PRIVATE KEY/,/END .*PRIVATE KEY/p' "$tls_dir/both.pem" >"$tls_dir/tls.key"
kubectl -n "$NS" create secret tls headlamp-tls --cert="$tls_dir/tls.crt" --key="$tls_dir/tls.key" \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl -n "$NS" scale deployment headlamp --replicas=1
kubectl -n "$NS" rollout status deployment headlamp --timeout=180s

account=headlamp-viewer
if [[ "$admin" == true ]]; then
  account=headlamp-admin
  kubectl -n "$NS" create serviceaccount "$account"
  kubectl create clusterrolebinding "$account" --clusterrole=cluster-admin --serviceaccount="$NS:$account"
fi

printf '\nOpen https://%s:%s and log in with this %s token (valid for one hour):\n\n%s\n\nPress Ctrl-C to switch Headlamp off.\n\n' \
  "$host" "$PORT" "$account" "$(kubectl -n "$NS" create token "$account" --duration=1h)"
# In the background, so that a signal reaches the traps above straight away.
kubectl -n "$NS" port-forward --address "$address" service/headlamp "$PORT:443" &
forward=$!
trap 'kill "$forward" 2>/dev/null || true; cleanup' EXIT
wait "$forward"

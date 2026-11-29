#!/bin/bash
# setup-shared-ssh.sh — join the lab SSH mesh from inside a WSL2 distro.
#
# Usage (run as root):
#   setup-shared-ssh.sh <DGX_HOST_IP> <USER> [DISTRO_NAME] [SSH_PORT] [WINDOWS_HOST] [AUTHORIZED_KEYS_FILE]
#
# Configures the post-boot DGX CIFS mount service (//DGX/shared → ~/shared-dgx)
# and mounts once immediately. SSH is per-machine: the distro gets its own
# ed25519 identity and a local ~/.ssh. Nothing SSH-related is read from or
# written to the shared folder. Public keys listed in AUTHORIZED_KEYS_FILE are
# added to ~/.ssh/authorized_keys. Prints the distro's public key and the
# wsl2-<DISTRO_NAME> alias for the operator to add on the machines that need them.
# Idempotent: safe to run multiple times.

set -euo pipefail

DGX_HOST_IP="${1:-}"
MOUNT_USER="${2:-${SUDO_USER:-$USER}}"
DISTRO_NAME="${3:-$(cat /etc/wsl2-distro-name 2>/dev/null || true)}"
SSH_PORT="${4:-2222}"
WIN_HOSTNAME="${5:-}"         # Windows host for SSH config HostName (e.g. msi.local or IP)
AUTHORIZED_KEYS_FILE="${6:-}" # public keys allowed to log in to this distro

USER_HOME=$(getent passwd "$MOUNT_USER" | cut -d: -f6)
CREDS="$USER_HOME/.smbcredentials"
SSH_DIR="$USER_HOME/.ssh"
SHARED_DIR="$USER_HOME/shared-dgx"
MOUNT_CONF=/etc/mount-dgx-shared.conf
MOUNT_HELPER=/usr/local/sbin/mount-dgx-shared.sh

log() { echo "==> $*"; }
warn() { echo "WARN: $*"; }

resolve_cifs_host() {
  local host="$1"
  local ip=""

  if [[ "$host" =~ ^[0-9]+(\.[0-9]+){3}$ ]]; then
    printf '%s\n' "$host"
    return 0
  fi

  ip=$(awk -v host="$host" '
    $1 !~ /^#/ {
      for (i = 2; i <= NF; i++) {
        if ($i == host) {
          print $1
          exit
        }
      }
    }
  ' /etc/hosts 2>/dev/null || true)
  if [[ -n "$ip" ]]; then
    printf '%s\n' "$ip"
    return 0
  fi

  if [[ "$host" == *.local ]]; then
    return 1
  fi

  getent ahostsv4 "$host" 2>/dev/null | awk '{print $1; exit}'
}

# ─── 1. Prerequisites ────────────────────────────────────────────────────────

if [[ ! -f "$CREDS" ]]; then
  echo "ERROR: $CREDS not found — run rebuild-template.ps1 to bake credentials into the template" >&2
  exit 1
fi

if ! command -v mount.cifs >/dev/null 2>&1; then
  log "Installing cifs-utils..."
  apt-get install -y --no-install-recommends cifs-utils
fi

mkdir -p "$SSH_DIR"
chmod 700 "$SSH_DIR"
chown "$MOUNT_USER:$MOUNT_USER" "$SSH_DIR"

# ─── 2. Resolve DGX source without boot-time mDNS ────────────────────────────

DGX_CIFS_HOST=$(resolve_cifs_host "$DGX_HOST_IP" || true)
if [[ -z "$DGX_CIFS_HOST" ]]; then
  warn "$DGX_HOST_IP is not a static IP or /etc/hosts-resolved name; mount timer will wait for a safe source"
else
  log "CIFS service will use: $DGX_CIFS_HOST"
fi

# ─── 3. CIFS mount ───────────────────────────────────────────────────────────

mkdir -p "$SHARED_DIR"
chown "$MOUNT_USER:$MOUNT_USER" "$SHARED_DIR"

# Filter by mount point (handles stale entries with either hostname or IP).
# Do not write CIFS mounts to /etc/fstab on WSL2. WSL pre-systemd fstab
# handling and mDNS/CIFS can delay boot or disrupt p9io/Plan9, causing
# AcceptAsync canceled followed by distro powerdown.
grep -v " $SHARED_DIR " /etc/fstab >/tmp/fstab.new 2>/dev/null || true
cp /tmp/fstab.new /etc/fstab && rm -f /tmp/fstab.new
log "Removed legacy CIFS fstab entry for $SHARED_DIR"

cat >"$MOUNT_CONF" <<EOF
DGX_MOUNT_USER=$MOUNT_USER
DGX_CIFS_HOST=$DGX_CIFS_HOST
EOF
chmod 644 "$MOUNT_CONF"
log "Wrote $MOUNT_CONF"

if [[ -f /etc/systemd/system/mount-dgx-shared.timer ]]; then
  systemctl enable /etc/systemd/system/mount-dgx-shared.timer >/dev/null 2>&1 || true
  systemctl start mount-dgx-shared.timer >/dev/null 2>&1 || true
  log "Enabled mount-dgx-shared.timer"
else
  warn "mount-dgx-shared.timer is not installed"
fi

if [[ -x "$MOUNT_HELPER" ]]; then
  "$MOUNT_HELPER"
else
  warn "$MOUNT_HELPER is not installed"
fi

# ─── 4. Per-distro SSH identity (local ~/.ssh only) ──────────────────────────

# Older provisions symlinked ~/.ssh/* into the shared store. Turn readable
# links into local copies and drop dangling ones; never write back to the share.
for f in config known_hosts authorized_keys; do
  link="$SSH_DIR/$f"
  if [[ -L "$link" ]]; then
    if [[ -e "$link" ]]; then
      cp -L "$link" "$link.new"
      mv -f "$link.new" "$link"
      log "$f: replaced shared-store symlink with a local copy"
    else
      rm -f "$link"
      log "$f: removed dangling shared-store symlink"
    fi
  fi
done

KEY="$SSH_DIR/id_ed25519"
if [[ -L "$KEY" || -L "$KEY.pub" ]]; then
  rm -f "$KEY" "$KEY.pub"
  log "id_ed25519: removed shared-identity symlinks"
fi
if [[ ! -f "$KEY" ]]; then
  KEY_COMMENT="${MOUNT_USER}@wsl-${DISTRO_NAME:-$(hostname)}-$(date +%F)"
  ssh-keygen -q -t ed25519 -N '' -C "$KEY_COMMENT" -f "$KEY"
  log "id_ed25519: generated $KEY_COMMENT"
else
  log "id_ed25519: keeping existing local key"
fi

touch "$SSH_DIR/authorized_keys"
if [[ -n "$AUTHORIZED_KEYS_FILE" ]]; then
  if [[ -f "$AUTHORIZED_KEYS_FILE" ]]; then
    added=0
    while IFS= read -r line || [[ -n "$line" ]]; do
      line="${line%$'\r'}"
      [[ "$line" =~ ^(ssh-|ecdsa-|sk-) ]] || continue
      key_blob=$(awk '{print $2}' <<<"$line")
      if ! grep -qF "$key_blob" "$SSH_DIR/authorized_keys"; then
        printf '%s\n' "$line" >>"$SSH_DIR/authorized_keys"
        added=$((added + 1))
      fi
    done <"$AUTHORIZED_KEYS_FILE"
    log "authorized_keys: added $added key(s) from $AUTHORIZED_KEYS_FILE"
  else
    warn "$AUTHORIZED_KEYS_FILE not found — authorized_keys left unchanged"
  fi
elif [[ ! -s "$SSH_DIR/authorized_keys" ]]; then
  warn "authorized_keys is empty and no AUTHORIZED_KEYS_FILE given — nothing can SSH in yet"
fi

chown -R "$MOUNT_USER:$MOUNT_USER" "$SSH_DIR"
chmod 700 "$SSH_DIR"
find "$SSH_DIR" -maxdepth 1 -type f ! -name '*.pub' -exec chmod 600 {} +
chmod 644 "$KEY.pub"

# ─── 5. Print what the operator must add elsewhere ───────────────────────────

echo
log "This distro's public key — add it to authorized_keys on each machine it must reach (e.g. the DGX):"
cat "$KEY.pub"

if [[ -n "$DISTRO_NAME" ]]; then
  ALIAS="wsl2-${DISTRO_NAME}"
  if [[ -z "$WIN_HOSTNAME" ]]; then
    WIN_HOST=$(/mnt/c/Windows/System32/cmd.exe /c hostname 2>/dev/null | tr -d '\r\n' | tr '[:upper:]' '[:lower:]' || true)
    if [[ -n "$WIN_HOST" ]]; then
      WIN_HOSTNAME="$WIN_HOST.local"
    else
      warn "Windows host not provided and could not be detected; skipping $ALIAS SSH config block"
    fi
  fi

  if [[ -n "$WIN_HOSTNAME" ]]; then
    # The alias lives in the *client's* ~/.ssh/config (e.g. the DGX), and uses
    # the client's own key, which must be in this distro's authorized_keys and
    # in the Windows host's authorized_keys.
    echo
    log "$ALIAS alias — add to ~/.ssh/config on each client that should reach this distro:"
    printf 'Host %s\n    HostName %s\n    User %s\n    IdentityFile ~/.ssh/id_ed25519\n    IdentitiesOnly yes\n    ProxyCommand ssh -q -i ~/.ssh/id_ed25519 -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new %s@%s "wsl -d %s --user root --exec /bin/bash -lc \\"/usr/local/sbin/mount-dgx-shared.sh >/dev/null 2>&1 || true; exec /usr/sbin/sshd -i -e\\""\n' \
      "$ALIAS" "$ALIAS" "$MOUNT_USER" "$MOUNT_USER" "$WIN_HOSTNAME" "$DISTRO_NAME"
  fi
fi

log "setup-shared-ssh.sh complete"

#!/usr/bin/env bash
# gitleaks.sh — run the pinned gitleaks release; downloads it once and checks its sha256.
#
#   scripts/security/gitleaks.sh dir .              scan the files in this checkout
#   scripts/security/gitleaks.sh git .              scan the full git history
#   scripts/security/gitleaks.sh range BASE HEAD    scan the commits in BASE..HEAD
#   scripts/security/gitleaks.sh --print-path       install only, print the binary's path
#
# Findings are always redacted: PR check logs in this repo are public.
set -euo pipefail

VERSION=8.30.1
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) ARCH=x64 SHA256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb ;;
  Linux-aarch64) ARCH=arm64 SHA256=e4a487ee7ccd7d3a7f7ec08657610aa3606637dab924210b3aee62570fb4b080 ;;
  *)
    echo "gitleaks.sh: unsupported platform $(uname -s)-$(uname -m)" >&2
    exit 1
    ;;
esac

DIR="${XDG_DATA_HOME:-$HOME/.local/share}/miramar-gitleaks/$VERSION"
BIN="$DIR/gitleaks"

if [[ ! -x "$BIN" ]]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  curl -fsSL --retry 3 -o "$tmp/gitleaks.tar.gz" \
    "https://github.com/gitleaks/gitleaks/releases/download/v$VERSION/gitleaks_${VERSION}_linux_$ARCH.tar.gz"
  echo "$SHA256  $tmp/gitleaks.tar.gz" | sha256sum --check --quiet
  tar -xzf "$tmp/gitleaks.tar.gz" -C "$tmp" gitleaks
  mkdir -p "$DIR"
  install -m 0755 "$tmp/gitleaks" "$BIN"
  rm -rf "$tmp"
  trap - EXIT
fi

if [[ "${1:-}" == "--print-path" ]]; then
  echo "$BIN"
  exit 0
fi

if [[ "${1:-}" == "range" ]]; then
  # gitleaks exits 0 when git can't resolve the range, so check it first.
  git rev-list "$2..$3" -- >/dev/null
  set -- git --log-opts="$2..$3" .
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
exec "$BIN" "$@" --config "$ROOT/.gitleaks.toml" --redact=100 --no-banner --verbose --ignore-gitleaks-allow

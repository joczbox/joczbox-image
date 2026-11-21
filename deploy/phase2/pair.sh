#!/usr/bin/env bash
# Print a one-time pairing link (external URL when OPENCODE_PAIR_URL is set in
# the sandbox) and render a QR code when qrencode is available.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NAME="${SANDBOX_NAME:-sandbox-1}"

# gateway.sh refreshes the short-lived okd token when it has expired.
out="$(bash "$ROOT/deploy/phase2/gateway.sh" sandbox exec "$NAME" -- /usr/local/bin/k8s-pair)"
printf '%s\n' "$out"
url="$(printf '%s\n' "$out" | grep -oE 'https?://[^ ]+' | head -n1 || true)"
if [ -n "$url" ] && command -v qrencode >/dev/null 2>&1; then
  qrencode -t ANSIUTF8 "$url"
fi

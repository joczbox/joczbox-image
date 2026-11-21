#!/usr/bin/env bash
# Capture the running sandbox's generated OpenCode password into a Kubernetes
# Secret so the next sandbox start reuses it (via --env-from).
#
# Usage: bash deploy/phase1/capture-runtime-secret.sh
set -euo pipefail

NAME="${SANDBOX_NAME:-sandbox-1}"
NS="${IMAGE_NAMESPACE:-joczbox}"
OS="${OPENSHELL_CLI:-$HOME/.local/bin/openshell}"

PW="$("$OS" sandbox exec "$NAME" -- \
  sh -c 'sed -n "s/^OPENCODE_SERVER_PASSWORD=//p" /sandbox/tokens.env' \
  2>/dev/null | tr -d '\r' | head -n1)"

if [ -z "$PW" ]; then
  echo "ERROR: no OPENCODE_SERVER_PASSWORD in $NAME:/sandbox/tokens.env" >&2
  exit 1
fi

oc create secret generic joczbox-runtime -n "$NS" \
  --from-literal=OPENCODE_SERVER_PASSWORD="$PW" \
  --dry-run=client -o yaml | oc apply -f -

echo "Secret $NS/joczbox-runtime updated."
echo "Recreate the sandbox to pin this password (create-sandbox.sh reads it)."
echo "The zellij web token is per-start and is not captured."

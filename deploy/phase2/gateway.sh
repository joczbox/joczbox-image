#!/usr/bin/env bash
# Run an openshell command against the okd gateway, refreshing the
# short-lived runner token first when it has expired.
#
# Usage: bash deploy/phase2/gateway.sh sandbox list
set -euo pipefail

OS="${OPENSHELL_CLI:-$HOME/.local/bin/openshell}"
GW="${OPENSHELL_GATEWAY:-okd}"
DISCOVER="${GW_DISCOVER:-<workspace>/src/github.com/fullsend-ai/.opencode/scripts/gw-discover.sh}"

if ! "$OS" --gateway "$GW" whoami >/dev/null 2>&1; then
  echo "== refreshing the $GW gateway token ==" >&2
  bash "$DISCOVER" >/dev/null
fi

exec "$OS" --gateway "$GW" "$@"

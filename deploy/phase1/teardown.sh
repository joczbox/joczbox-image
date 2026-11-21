#!/usr/bin/env bash
# Tear down the Phase 1 sandbox and its forwards (leave the image/namespace).
set -euo pipefail

NAME="${SANDBOX_NAME:-sandbox-1}"
OS="${OPENSHELL_CLI:-$HOME/.local/bin/openshell}"

"$OS" gateway select okd >/dev/null
for port in 8082 4096 15000; do
  "$OS" forward stop "$port" "$NAME" 2>&1 || true
done
"$OS" sandbox delete "$NAME" 2>&1 || true

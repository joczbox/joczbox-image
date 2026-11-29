#!/usr/bin/env bash
# Forward the Phase 1 web surfaces from the cluster sandbox to this host.
#
# WARNING: this prints the live contents of /sandbox/tokens.env, which holds
# the OpenCode server password and the Zellij web token. Run it only in a
# private terminal: never paste the output into an issue or chat, never
# redirect it into a tracked file, and clear the scrollback afterwards.
set -euo pipefail

NAME="${SANDBOX_NAME:-sandbox-1}"
OS="${OPENSHELL_CLI:-$HOME/.local/bin/openshell}"

"$OS" gateway select okd >/dev/null
for port in 8082 4096 15000; do
  "$OS" forward start -d "$port" "$NAME" 2>&1 || true
done
"$OS" forward list

echo "== tokens (SENSITIVE: live credentials, do not paste or log) =="
"$OS" sandbox exec "$NAME" -- cat /sandbox/tokens.env 2>&1 || true
echo "== pairing link (run in the sandbox) =="
"$OS" sandbox exec "$NAME" -- /usr/local/bin/k8s-pair 2>&1 || true

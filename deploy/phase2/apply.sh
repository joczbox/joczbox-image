#!/usr/bin/env bash
# Phase 2: expose the sandbox's web client (4096) and OpenCode service (15000)
# through the OpenShell gateway and route the public hostnames.
#
# Prereq: the gateway accepts *.${BASE_DOMAIN} (run enable-service-domain.sh
# once) and the sandbox exists.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NAME="${SANDBOX_NAME:-sandbox-1}"
BASE_DOMAIN="${BASE_DOMAIN:-gw.example.com}"
WORKSPACE="${OPENSHELL_WORKSPACE:-default}"
OS="${OPENSHELL_CLI:-$HOME/.local/bin/openshell}"

WEB_EXPOSED="${WORKSPACE}--${NAME}--web.${BASE_DOMAIN}"
SVC_EXPOSED="${WORKSPACE}--${NAME}--svc.${BASE_DOMAIN}"
# Origin that OpenCode's service accepts (its own advertised loopback URL).
SERVICE_ORIGIN="${SERVICE_ORIGIN:-http://127.0.0.1:15000}"

NS="$(oc get pods -A -l openshell.ai/boundary-role=workload \
  -o jsonpath='{range .items[?(@.metadata.name=="'"$NAME"'")]}{.metadata.namespace}{"\n"}{end}' \
  2>/dev/null | head -n1)"
if [ -z "$NS" ]; then
  echo "ERROR: sandbox workload pod '$NAME' not found; create the sandbox first" >&2
  exit 1
fi

# The HTTPRoute backendRef must resolve in the gateway namespace, where the
# openshell-gateway Service lives (the sandbox namespace only has the workload).
GW_NS="${NS%-default}"
[ "$GW_NS" = "$NS" ] && GW_NS="$NS"
echo "== gateway namespace: $GW_NS =="
# Routes are named per sandbox (<sandbox>-services) so several sandboxes can be
# exposed simultaneously. Remove objects written by older versions: the shared
# joczbox-services route and the sandbox-namespace copies.
oc delete httproute -n "$GW_NS" joczbox-services --ignore-not-found >/dev/null 2>&1 || true
oc delete httproute -n "$NS" joczbox-services --ignore-not-found >/dev/null 2>&1 || true
oc delete backendtrafficpolicy -n "$NS" sandbox-1-streaming --ignore-not-found >/dev/null 2>&1 || true

# Route the exposed service hostname to the OpenShell gateway.
sed -e "s|__NAMESPACE__|$GW_NS|g" \
    -e "s|__NAME__|$NAME|g" \
    -e "s|__SVC_EXPOSED_HOST__|$SVC_EXPOSED|g" \
    -e "s|__SERVICE_ORIGIN__|$SERVICE_ORIGIN|g" \
    "$ROOT/deploy/phase2/httproute.yaml" | oc apply -f -

# Keep streaming connections alive through Envoy.
sed -e "s|__NAMESPACE__|$GW_NS|g" \
    -e "s|__NAME__|$NAME|g" \
    "$ROOT/deploy/phase2/timeout-policy.yaml" | oc apply -f -

# Expose the loopback ports through the gateway (idempotent).
#
# Keep authorization-mode=strip (the default). OpenCode's service authenticates
# browsers with a session COOKIE (opencode_session_<port>) set by
# /auth/connect/<code>, and the gateway does not touch cookies, so pairing works
# through the public --svc hostname. bearer-passthrough does not help: the
# service rejects Bearer credentials on /api (401) and still wants the cookie.
#
# Only the service (15000) is exposed: the web client (4096) cannot pair over a
# different hostname. Set EXPOSE_WEB=1 to also publish it (local forwards are
# the supported path for 4096).
for spec in "15000 svc"; do
  port="${spec%% *}"
  svc="${spec##* }"
  "$OS" service delete "$NAME" "$svc" >/dev/null 2>&1 || true
  "$OS" service expose "$NAME" "$port" "$svc" --authorization-mode strip
done

if [ "${EXPOSE_WEB:-0}" = "1" ]; then
  "$OS" service delete "$NAME" web >/dev/null 2>&1 || true
  "$OS" service expose "$NAME" 4096 web --authorization-mode strip
fi

"$OS" service list 2>&1 | grep -E "SANDBOX|$NAME" || true

echo
echo "app (open the pairing link first): https://$SVC_EXPOSED/"
echo "web client (local forward only):   http://127.0.0.1:4096/"
echo
echo "Recreate the sandbox with the public pairing URL and web origin:"
echo "  OPENCODE_PAIR_URL=https://$SVC_EXPOSED \\"
echo "  OPENCODE_WEB_ORIGIN=https://$WEB_EXPOSED \\"
echo "    bash deploy/phase1/create-sandbox.sh"

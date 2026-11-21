#!/usr/bin/env bash
# Enable public service URLs for the OpenShell gateway.
#
# The gateway derives service route domains from wildcard DNS SANs in
# server_sans. The Hypershell/Helm configuration only advertises the specific
# gw-<id> host, so exposed services fall back to *.openshell.localhost. This
# script adds "*.${BASE_DOMAIN}" to server_sans and restarts the gateway.
#
#   bash deploy/phase2/enable-service-domain.sh
#   bash deploy/phase2/enable-service-domain.sh --revert
#
# The ConfigMap is Helm-managed; a Helm upgrade may drop the change. Re-run
# this script after an upgrade.
set -euo pipefail

NS="${GATEWAY_NAMESPACE:-openshell-example}"
CM="${GATEWAY_CONFIGMAP:-openshell-gateway-config}"
DEPLOY="${GATEWAY_DEPLOYMENT:-openshell-gateway}"
DOMAIN="${BASE_DOMAIN:-gw.example.com}"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/uf-phase2"
TOML="$CACHE/gateway.toml"
PATCH="$CACHE/gateway-patch.json"
mkdir -p "$CACHE"

oc get cm -n "$NS" "$CM" -o jsonpath='{.data.gateway\.toml}' > "$TOML"

if [ "${1:-}" = "--revert" ]; then
  python3 - "$TOML" "$PATCH" <<'PY'
import json,sys
toml=open(sys.argv[1]).read()
json.dump({"data":{"gateway.toml":toml}}, open(sys.argv[2],"w"))
PY
  oc patch cm -n "$NS" "$CM" --type=merge --patch-file "$PATCH"
  oc rollout restart "deploy/$DEPLOY" -n "$NS"
  oc rollout status "deploy/$DEPLOY" -n "$NS" --timeout=180s
  echo "Reverted $CM to the captured copy and restarted $DEPLOY."
  exit 0
fi

python3 - "$TOML" "$PATCH" "$DOMAIN" <<'PY'
import json,re,sys
toml, patch_path, domain = sys.argv[1], sys.argv[2], sys.argv[3]
s=open(toml).read()
want=f'"*.{domain}"'
m=re.search(r'server_sans\s*=\s*\[([^\]]*)\]', s)
if not m:
    raise SystemExit("server_sans not found in gateway.toml")
if want in m.group(1):
    print("already present:", want)
else:
    s = s[:m.end(1)] + m.group(1).rstrip() + ", " + want + s[m.end(1):]
    open(toml,"w").write(s)
    print("added:", want)
json.dump({"data":{"gateway.toml":s}}, open(patch_path,"w"))
PY

oc patch cm -n "$NS" "$CM" --type=merge --patch-file "$PATCH"
oc rollout restart "deploy/$DEPLOY" -n "$NS"
oc rollout status "deploy/$DEPLOY" -n "$NS" --timeout=180s
oc get cm -n "$NS" "$CM" -o jsonpath='{.data.gateway\.toml}' | grep -E 'server_sans'
echo "Service URLs will now use *.${DOMAIN}."

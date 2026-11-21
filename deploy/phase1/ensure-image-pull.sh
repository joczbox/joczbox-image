#!/usr/bin/env bash
# Grant the OpenShell sandbox service account pull access to joczbox.
#
# The Kubernetes driver creates sandbox service accounts in gateway-managed
# namespaces; discover every namespace that hosts the SA and add
# system:image-puller there. Idempotent (oc policy add is additive).
set -euo pipefail

NS="${IMAGE_NAMESPACE:-joczbox}"
SA_NAME="${SANDBOX_SA:-openshell-gateway-sandbox}"
ROLE="${PULLER_ROLE:-system:image-puller}"

mapfile -t namespaces < <(
  oc get sa -A -o jsonpath='{range .items[?(@.metadata.name=="'"$SA_NAME"'")]}{.metadata.namespace}{"\n"}{end}' 2>/dev/null | sed '/^$/d'
)

if [ "${#namespaces[@]}" -eq 0 ]; then
  echo "WARNING: no service account '$SA_NAME' found; apply an image pull secret if needed" >&2
  exit 0
fi

for ns in "${namespaces[@]}"; do
  echo "== image puller: $ns/$SA_NAME -> $NS =="
  oc policy add-role-to-user "$ROLE" "system:serviceaccount:${ns}:${SA_NAME}" -n "$NS"
done

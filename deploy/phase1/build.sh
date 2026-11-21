#!/usr/bin/env bash
# Build and publish the Phase 1 workspace image to the internal registry.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS=joczbox
BUILD=joczbox-image

oc apply -f "$ROOT/deploy/phase1/namespace.yaml"
oc apply -f "$ROOT/deploy/phase1/buildconfig.yaml"

echo "== sandbox service accounts (for image pull access) =="
oc get sa -A 2>/dev/null | grep -E 'openshell.*sandbox' || true

echo "== starting binary build =="
oc start-build "$BUILD" -n "$NS" --from-dir="$ROOT" --follow

echo "== image =="
oc get istag -n "$NS" "${BUILD}:latest" \
  -o jsonpath='{.image.dockerImageReference}{"\n"}'

#!/usr/bin/env bash
# Build and publish the Phase 1 workspace image to the internal registry.
#
# Site values (lab endpoints) are not in the repository: the untracked overlay
# .opencode/site/site.env supplies them and this script rewrites the matching
# Containerfile ARGs in a staged copy of the context. Build args themselves are
# unusable here: this cluster's Docker builder drops both
# `oc start-build --build-arg` and `dockerStrategy.buildArgs`.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS=joczbox
BUILD=joczbox-image
STAGE="$ROOT/.opencode/tmp/image-stage"

# Optional site overlay: lab endpoints for this installation.
if [ -f "$ROOT/.opencode/site/site.env" ]; then
  # shellcheck disable=SC1091
  . "$ROOT/.opencode/site/site.env"
  echo "== site overlay: loaded .opencode/site/site.env =="
else
  echo "WARNING: no .opencode/site/site.env; the image will carry the public example endpoints" >&2
fi

oc apply -f "$ROOT/deploy/phase1/namespace.yaml"
oc apply -f "$ROOT/deploy/phase1/buildconfig.yaml"

echo "== sandbox service accounts (for image pull access) =="
oc get sa -A 2>/dev/null | grep -E 'openshell.*sandbox' || true

echo "== stage the build context =="
rm -rf "$STAGE"
mkdir -p "$STAGE"
tar -C "$ROOT" --exclude=.git --exclude=.opencode --exclude=.uf -cf - . | tar -x -C "$STAGE"

rewrite_arg() { # name value
  local name=$1 value=$2
  [ -n "$value" ] || return 0
  # Fail loudly: a rename in the Containerfile must not silently leave the
  # example default in place (this bit us once already).
  if ! grep -q "^ARG ${name}=" "$STAGE/Containerfile.k8s"; then
    echo "ERROR: ARG ${name} is not declared in Containerfile.k8s" >&2
    exit 1
  fi
  sed -i "s|^ARG ${name}=.*|ARG ${name}=${value}|" "$STAGE/Containerfile.k8s"
  echo "  ${name}=${value}"
}
rewrite_arg SITE_DEWEY_EMBEDDING_ENDPOINT "${DEWEY_EMBEDDING_ENDPOINT:-}"
rewrite_arg SITE_OPENCODE_LLM_BASE_URL "${OPENCODE_LLM_BASE_URL:-}"
rewrite_arg SITE_HOSTED_LLM_BASE_URL "${HOSTED_LLM_BASE_URL:-}"

if [ -e "$STAGE/.opencode" ] || [ -e "$STAGE/.git" ]; then
  echo 'ERROR: local-only paths leaked into the build context' >&2
  exit 1
fi

echo "== starting binary build =="
oc start-build "$BUILD" -n "$NS" --from-dir="$STAGE" --follow

echo "== image =="
oc get istag -n "$NS" "${BUILD}:latest" \
  -o jsonpath='{.image.dockerImageReference}{"\n"}'

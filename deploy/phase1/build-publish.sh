#!/usr/bin/env bash
# Build the publish image (gate + push + seed scripts) from the current sandbox
# image.
#
# Containerfile.publish defaults BASE_IMAGE to the public example registry, so a
# site build must pass the real sandbox image as a build arg; without it the
# build fails trying to pull registry.example.com.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS=joczbox
BUILD=joczbox-publish

BASE="$(oc get istag -n "$NS" joczbox-image:latest -o jsonpath='{.image.dockerImageReference}')"
if [ -z "$BASE" ]; then
  echo "ERROR: no joczbox-image:latest istag in $NS; run deploy/phase1/build.sh first" >&2
  exit 1
fi
echo "== base: $BASE =="

oc start-build "$BUILD" -n "$NS" --from-dir="$ROOT" \
  --build-arg="BASE_IMAGE=$BASE" --follow

echo "== image =="
oc get istag -n "$NS" "${BUILD}:latest" \
  -o jsonpath='{.image.dockerImageReference}{"\n"}'

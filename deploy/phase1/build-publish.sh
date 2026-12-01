#!/usr/bin/env bash
# Build the publish image (gate + push + seed scripts) from the current sandbox
# image.
#
# Containerfile.publish defaults BASE_IMAGE to the public example registry, so a
# site build must point it at the real sandbox image. This cluster's Docker
# builder drops both `oc start-build --build-arg` and
# `dockerStrategy.buildArgs` (the BuildConfig only keeps dockerfilePath), so the
# ARG default is rewritten in a staged copy of the build context instead.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NS=joczbox
BUILD=joczbox-publish
STAGE="$ROOT/.opencode/tmp/publish-stage"

BASE="$(oc get istag -n "$NS" joczbox-image:latest -o jsonpath='{.image.dockerImageReference}')"
if [ -z "$BASE" ]; then
  echo "ERROR: no joczbox-image:latest istag in $NS; run deploy/phase1/build.sh first" >&2
  exit 1
fi
echo "== base: $BASE =="

rm -rf "$STAGE"
mkdir -p "$STAGE"
tar -C "$ROOT" --exclude=.git --exclude=.opencode --exclude=.uf -cf - . | tar -x -C "$STAGE"
sed -i "s|^ARG BASE_IMAGE=.*|ARG BASE_IMAGE=$BASE|" "$STAGE/Containerfile.publish"
echo "== staged ARG =="
grep -n '^ARG BASE_IMAGE' "$STAGE/Containerfile.publish"

if [ -e "$STAGE/.opencode" ] || [ -e "$STAGE/.git" ]; then
  echo 'ERROR: local-only paths leaked into the build context' >&2
  exit 1
fi

oc start-build "$BUILD" -n "$NS" --from-dir="$STAGE" --follow

echo "== image =="
oc get istag -n "$NS" "${BUILD}:latest" \
  -o jsonpath='{.image.dockerImageReference}{"\n"}'

#!/usr/bin/env bash
# Copy a host clone into the sandbox org workspace as a git bundle.
#
# The sandbox egress policy allows only the lab endpoints, so GitHub/GitLab
# clones do not work from inside the sandbox. This script bundles the host
# clone (all refs) and installs it at
#   /sandbox/src/<host>/<org>/<repo>
#
# Usage:
#   bash deploy/sandbox/sync-repo.sh github.com/joczbox containerfile [sandbox]
#
# Host clones are read from ${HOST_SRC_ROOT:-<workspace>/src}.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ORG_REF="${1:?usage: sync-repo.sh <host/org> <repo> [sandbox]}"
REPO="${2:?usage: sync-repo.sh <host/org> <repo> [sandbox]}"
SANDBOX="${3:-sandbox-1}"
HOST="${ORG_REF%%/*}"
ORG="${ORG_REF#*/}"
HOST_SRC="${HOST_SRC_ROOT:-<workspace>/src}"
GATEWAY="$ROOT/deploy/phase2/gateway.sh"
TMP="$ROOT/.opencode/tmp"
BUNDLE="$TMP/${REPO}.bundle"

mkdir -p "$TMP"
if [ ! -d "$HOST_SRC/$HOST/$ORG/$REPO/.git" ]; then
  echo "ERROR: no git clone at $HOST_SRC/$HOST/$ORG/$REPO" >&2
  exit 1
fi

echo "== bundling $HOST_SRC/$HOST/$ORG/$REPO =="
git -C "$HOST_SRC/$HOST/$ORG/$REPO" bundle create "$BUNDLE" --all

bash "$GATEWAY" sandbox exec "$SANDBOX" -- sh -c \
  "mkdir -p /sandbox/src/$HOST/$ORG"
bash "$GATEWAY" sandbox upload "$SANDBOX" "$BUNDLE" /tmp/org-repo.bundle --no-git-ignore
bash "$GATEWAY" sandbox exec "$SANDBOX" -- sh -c "
  set -e
  target=/sandbox/src/$HOST/$ORG/$REPO
  if [ -d \"\$target/.git\" ]; then
    git -C \"\$target\" fetch /tmp/org-repo.bundle '+refs/heads/*:refs/remotes/bundle/*' || true
    echo \"updated: \$target (bundled refs fetched)\"
  else
    git clone -q /tmp/org-repo.bundle \"\$target\"
    echo \"cloned: \$target\"
  fi
  rm -f /tmp/org-repo.bundle
"
rm -f "$BUNDLE"

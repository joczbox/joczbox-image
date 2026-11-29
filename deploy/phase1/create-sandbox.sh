#!/usr/bin/env bash
# Create the Phase 1 OpenShell workspace sandbox on the OKD cluster.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NAME="${SANDBOX_NAME:-sandbox-1}"
NS=joczbox
DEFAULT_IMAGE="registry.example.com/${NS}/joczbox-image:latest"
IMAGE="${SANDBOX_IMAGE:-$(oc get istag -n "$NS" joczbox-image:latest -o jsonpath='{.image.dockerImageReference}' 2>/dev/null || true)}"
[ -n "$IMAGE" ] || IMAGE="$DEFAULT_IMAGE"
OS="${OPENSHELL_CLI:-$HOME/.local/bin/openshell}"
# The shipped policy is an example. Point SANDBOX_POLICY at your real policy
# rather than editing the tracked file.
POLICY="${SANDBOX_POLICY:-$ROOT/scripts/k8s-sandbox-policy.yaml}"
LOG="$ROOT/.opencode/tmp/phase1-sandbox-create.log"
mkdir -p "$ROOT/.opencode/tmp"
echo "== image: $IMAGE =="
echo "== policy: $POLICY =="
if [ ! -f "$POLICY" ]; then
  echo "ERROR: policy not found: $POLICY" >&2
  exit 1
fi

# Grant image-pull access to every namespace that hosts the sandbox SA.
bash "$ROOT/deploy/phase1/ensure-image-pull.sh"

"$OS" gateway select okd >/dev/null

# Optional Secrets: pass values through --env-from so they never appear in
# argv. joczbox-runtime pins the OpenCode server password; joczbox-gh
# supplies GH_TOKEN.
ENV_ARGS=()
if oc get secret -n "$NS" joczbox-runtime >/dev/null 2>&1; then
  RUNTIME_PW="$(oc get secret -n "$NS" joczbox-runtime \
    -o jsonpath='{.data.OPENCODE_SERVER_PASSWORD}' 2>/dev/null | base64 -d || true)"
  if [ -n "${RUNTIME_PW:-}" ]; then
    export OPENCODE_SERVER_PASSWORD="$RUNTIME_PW"
    ENV_ARGS+=(--env-from OPENCODE_SERVER_PASSWORD)
    echo "== using OPENCODE_SERVER_PASSWORD from secret joczbox-runtime =="
  fi
fi
if oc get secret -n "$NS" joczbox-gh >/dev/null 2>&1; then
  GH_VALUE="$(oc get secret -n "$NS" joczbox-gh \
    -o jsonpath='{.data.GH_TOKEN}' 2>/dev/null | base64 -d || true)"
  if [ -n "${GH_VALUE:-}" ]; then
    export GH_TOKEN="$GH_VALUE"
    ENV_ARGS+=(--env-from GH_TOKEN)
    echo "== using GH_TOKEN from secret joczbox-gh =="
  fi
fi

if [ -n "${OPENCODE_PAIR_URL:-}" ]; then
  ENV_ARGS+=(--env "OPENCODE_PAIR_URL=$OPENCODE_PAIR_URL")
  # The web client origin must be allowed by the service's CORS policy.
  if [ -z "${OPENCODE_WEB_ORIGIN:-}" ]; then
    OPENCODE_WEB_ORIGIN="${OPENCODE_PAIR_URL/--svc/--web}"
  fi
  echo "== pairing URL: $OPENCODE_PAIR_URL =="
fi
if [ -n "${OPENCODE_WEB_ORIGIN:-}" ]; then
  ENV_ARGS+=(--env "OPENCODE_WEB_ORIGIN=$OPENCODE_WEB_ORIGIN")
  echo "== web origin: $OPENCODE_WEB_ORIGIN =="
fi
if [ -n "${OPENCODE_PROJECT_DIR:-}" ]; then
  ENV_ARGS+=(--env "OPENCODE_PROJECT_DIR=$OPENCODE_PROJECT_DIR")
  echo "== project dir: $OPENCODE_PROJECT_DIR =="
fi

nohup "$OS" sandbox create \
  --from "$IMAGE" \
  --name "$NAME" \
  --policy "$POLICY" \
  ${ENV_ARGS[@]+"${ENV_ARGS[@]}"} \
  -- /usr/local/bin/k8s-entrypoint.sh >"$LOG" 2>&1 &
echo "sandbox create pid $! (log $LOG)"

for _ in $(seq 1 60); do
  phase="$("$OS" sandbox get "$NAME" 2>/dev/null | awk -F': ' '/Phase:/{print $2; exit}' || true)"
  echo "phase: ${phase:-pending}"
  [ "$phase" = "Ready" ] && break
  case "$phase" in Error|Failed) break;; esac
  sleep 5
done

"$OS" sandbox get "$NAME" 2>&1 || true

if [ "${phase:-}" != "Ready" ]; then
  echo "sandbox $NAME did not reach Ready (phase: ${phase:-unknown}); see $LOG" >&2
  exit 1
fi

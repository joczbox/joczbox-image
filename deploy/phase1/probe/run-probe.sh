#!/usr/bin/env bash
# Run the static syscall probe in a minimal cluster sandbox.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
NAME="${PROBE_SANDBOX:-uf-seccomp-probe}"
IMAGE="${PROBE_IMAGE:-nvcr.io/nvidia/base/ubuntu:24.04}"
OS="${OPENSHELL_CLI:-$HOME/.local/bin/openshell}"
TMP="$ROOT/.opencode/tmp"
BIN="$TMP/probe-static"
mkdir -p "$TMP"

echo "== build static probe =="
( cd "$ROOT/deploy/phase1/probe" && CGO_ENABLED=0 go build -o "$BIN" probe.go )
ls -lh "$BIN"

"$OS" gateway select okd >/dev/null

echo "== create probe sandbox =="
nohup "$OS" sandbox create --from "$IMAGE" --name "$NAME" --policy "$ROOT/scripts/k8s-sandbox-policy.yaml" -- sleep 600 >"$TMP/probe-sandbox.log" 2>&1 &
echo "probe sandbox pid $! (log $TMP/probe-sandbox.log)"

for _ in $(seq 1 60); do
  phase="$("$OS" sandbox get "$NAME" 2>/dev/null | awk -F': ' '/Phase:/{print $2; exit}' || true)"
  echo "phase: ${phase:-pending}"
  [ "$phase" = "Ready" ] && break
  case "$phase" in Error|Failed) break;; esac
  sleep 5
done

"$OS" sandbox upload "$NAME" "$BIN" /tmp/probe --no-git-ignore
echo "== probe =="
"$OS" sandbox exec "$NAME" -- /tmp/probe

echo "== cleanup =="
"$OS" sandbox delete "$NAME" 2>&1 || true

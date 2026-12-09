#!/usr/bin/env bash
# Local smoke test of the two-sandbox solution (agent + jumpstarter devcontainer)
# without Kubernetes/OpenShift or the joczbox operator. Uses a plain Podman
# network, a locally-built devcontainer variant with sshd, and the existing
# joczbox-image agent container.
#
# Usage:
#   deploy/local/two-sandbox.sh        # build, bring up, and verify
#   deploy/local/two-sandbox.sh --down # tear down
#   deploy/local/two-sandbox.sh --status
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REPO="${JUMPSTARTER_DIR:-/wip/worktrees/github.com/jumpstarter-dev/jumpstarter-devcontainer-openshell}"
SCRATCH="$ROOT/.opencode/tmp/local-two-sandbox"
NETWORK="${NETWORK:-two-sandbox}"
IMAGE_DEV=localhost/jumpstarter-openshell:local-two-sandbox
IMAGE_AGENT=localhost/joczbox-image:path-convention
KEY_VOLUME=local-two-sandbox-keys
DEV_NAME=jumpstarter-dev
AGENT_NAME=agent-dev
REPO_PATH=/sandbox/src/github.com/jumpstarter-dev/jumpstarter
BUNDLE="$SCRATCH/jumpstarter-dev.bundle"
ENVFILE="$SCRATCH/agent.env"

# Host-published ports (override via environment). Container ports stay fixed.
DEV_SSH_PORT="${DEV_SSH_PORT:-2222}"
ZELLIJ_PORT="${ZELLIJ_PORT:-8082}"
OPENCODE_PORT="${OPENCODE_PORT:-4096}"
OPENCODE_SERVICE_PORT="${OPENCODE_SERVICE_PORT:-15000}"
# 3333 is used by a local dewey on this workstation, so default to 13333.
DEWEY_PORT="${DEWEY_PORT:-13333}"

command -v podman >/dev/null || { echo "two-sandbox: podman is not on PATH" >&2; exit 1; }
command -v git >/dev/null || { echo "two-sandbox: git is not on PATH" >&2; exit 1; }
command -v kubectl >/dev/null || { echo "two-sandbox: kubectl is not on PATH" >&2; exit 1; }
command -v python3 >/dev/null || { echo "two-sandbox: python3 is not on PATH" >&2; exit 1; }
command -v ssh-keygen >/dev/null || { echo "two-sandbox: ssh-keygen is not on PATH" >&2; exit 1; }

cleanup() {
  podman rm -f "$DEV_NAME" "$AGENT_NAME" >/dev/null 2>&1 || true
}
if [ "${1:-}" = "--down" ]; then
  cleanup
  podman network rm "$NETWORK" >/dev/null 2>&1 || true
  exit 0
fi
if [ "${1:-}" = "--status" ]; then
  podman ps --format '{{.Names}} {{.Status}}' || true
  exit 0
fi

mkdir -p "$SCRATCH"
cleanup

# Images and network
if ! podman image inspect "$IMAGE_DEV" >/dev/null 2>&1; then
  echo "two-sandbox: building $IMAGE_DEV"
  podman build --no-cache -f "$ROOT/deploy/local/Dockerfile.devcontainer" -t "$IMAGE_DEV" "$ROOT/deploy/local" >/dev/null
fi
podman network inspect "$NETWORK" >/dev/null 2>&1 || podman network create "$NETWORK" >/dev/null

# Key volume for the agent <-> devcontainer SSH identity
if ! podman volume inspect "$KEY_VOLUME" >/dev/null 2>&1; then
  echo "two-sandbox: generating SSH key volume $KEY_VOLUME"
  podman volume create "$KEY_VOLUME" >/dev/null
  podman run --rm -v "$KEY_VOLUME":/keys localhost/jumpstarter-openshell:local-two-sandbox sh -c '
    ssh-keygen -t ed25519 -N "" -f /keys/id_ed25519 &&
    chmod 700 /keys && chmod 600 /keys/id_ed25519 && chmod 644 /keys/id_ed25519.pub'
fi

# Source bundle from the jumpstarter checkout
cd "$REPO"
git bundle create "$BUNDLE" --all >/dev/null

# Provider environment for remote-rh-enmaas (read from the cluster; values are
# never printed)
OPERATOR_REPO=/wip/src/github.com/joczbox/joczbox-operator
python3 - "$OPERATOR_REPO" "$ENVFILE" <<'PY'
import sys, yaml, base64, subprocess, os
operator_repo = sys.argv[1]
out = sys.argv[2]
p = yaml.safe_load(open(os.path.join(operator_repo, 'config/site/joczbox-remote-rh-enmaas-profile.yaml')))
base_url = None
for e in p.get('endpoints', []):
    if e.get('port') == 443:
        base_url = f'https://{e.get("host")}/v1'
        break
if not base_url:
    raise SystemExit('remote profile has no 443 endpoint')
secret_json = subprocess.check_output(
    ['kubectl', '-n', 'joczbox-bootstrap', 'get', 'secret', 'joczbox-enmaas',
     '-o', 'jsonpath={.data.ENMAAS_API_KEY}'],
    text=True).strip()
enmaas_key = base64.b64decode(secret_json).decode().strip()
with open(out, 'w') as f:
    f.write('JOCZBOX_DEVCONTAINER=jumpstarter-dev\n')
    f.write('JOCZBOX_INFERENCE=remote\n')
    f.write(f'ENMAAS_API_KEY={enmaas_key}\n')
    f.write(f'HOSTED_LLM_BASE_URL={base_url}\n')
    # The agent image bakes HOSTED_LLM_BASE_URL_SITE=https://llm.example.com/v1 into its
    # ENV, and k8s-entrypoint prefers the _SITE variant. Set it explicitly or the
    # hosted provider block ends up pointing at the placeholder.
    f.write(f'HOSTED_LLM_BASE_URL_SITE={base_url}\n')
os.chmod(out, 0o600)
PY

# Start the devcontainer and seed the source
podman run -d --name "$DEV_NAME" --network "$NETWORK" -p 127.0.0.1:$DEV_SSH_PORT:2222 -v "$KEY_VOLUME":/tmp/agent-key:ro "$IMAGE_DEV" >/dev/null
sleep 3
podman exec "$DEV_NAME" sh -c 'mkdir -p /sandbox/src/github.com/jumpstarter-dev'
podman cp "$BUNDLE" "$DEV_NAME":/tmp/repo.bundle
podman exec "$DEV_NAME" sh -c "set -e;
git clone -q /tmp/repo.bundle $REPO_PATH &&
cd $REPO_PATH &&
git log --oneline -1"

# Start the agent (root so it can read the bind-mounted identity; the agent image is otherwise unchanged)
podman run --user root -d --name "$AGENT_NAME" --network "$NETWORK" -p 127.0.0.1:$ZELLIJ_PORT:18082 -p 127.0.0.1:$OPENCODE_PORT:4096 -p 127.0.0.1:$OPENCODE_SERVICE_PORT:18500 -p 127.0.0.1:$DEWEY_PORT:13333 -v "$KEY_VOLUME":/tmp/agent-key:ro --env-file "$ENVFILE" "$IMAGE_AGENT" >/dev/null

# Forward the loopback-only web surfaces onto the container interface so the
# published host ports work. Local test only; the production exposure is the
# gateway/HTTPRoute.
podman cp "$ROOT/deploy/local/loopback-proxy.mjs" "$AGENT_NAME":/tmp/loopback-proxy.mjs
podman exec -d "$AGENT_NAME" node /tmp/loopback-proxy.mjs 18082:8082 18500:15000 13333:3333

# Wait for services
wait_for() {
  local port="$1"
  for _ in $(seq 1 60); do
    rc=$(podman exec "$AGENT_NAME" sh -c "curl -m 2 -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$port || true")
    if [ "$rc" = "200" ]; then return 0; fi
    sleep 2
  done
  return 1
}
for PORT in 8082 4096 15000; do
  if ! wait_for "$PORT"; then echo "two-sandbox: port $PORT not ready" >&2; exit 1; fi
  echo "agent service port=$PORT ready"
done

# SSH config for the agent
SC='Host devcontainer
    HostName jumpstarter-dev
    Port 2222
    User root
    IdentityFile /tmp/agent-key/id_ed25519
    StrictHostKeyChecking accept-new
    UserKnownHostsFile /sandbox/home/.ssh/known_hosts
    ServerAliveInterval 15
    ServerAliveCountMax 3
'
podman exec "$AGENT_NAME" sh -c "mkdir -p /sandbox/home/.ssh /root/.ssh
printf '%s' '$SC' > /sandbox/home/.ssh/config; printf '%s' '$SC' > /root/.ssh/config
chmod 700 /sandbox/home/.ssh /root/.ssh; chmod 600 /sandbox/home/.ssh/config /root/.ssh/config"

# Verify: SSH link and repo
podman exec "$AGENT_NAME" sh -c 'export HOME=/sandbox/home; ssh -o BatchMode=yes -T devcontainer "cd /sandbox/src/github.com/jumpstarter-dev/jumpstarter && git rev-parse --short HEAD"'

# Verify: services
for PORT in 8082 4096 15000; do
  rc=$(podman exec "$AGENT_NAME" sh -c "curl -m 5 -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$PORT || true")
  echo "agent service port=$PORT rc=$rc"
done

# Verify: Zellij session mode and marker
ok=
for _ in $(seq 1 60); do
  ok=$(podman exec "$AGENT_NAME" sh -c 'if test -f /sandbox/session-init.log && test -f /sandbox/home/.config/oczjflow-session; then grep -q "two-sandbox mode" /sandbox/session-init.log && echo ok || echo no; else echo no; fi')
  [ "$ok" = "ok" ] && break
  sleep 2
done
if [ "$ok" != "ok" ]; then echo "two-sandbox: session-init did not write the two-sandbox marker" >&2; exit 1; fi
podman exec "$AGENT_NAME" sh -c 'cat /sandbox/session-init.log; cat /sandbox/home/.config/oczjflow-session'

# Verify: build and test in the devcontainer
podman exec "$DEV_NAME" sh -c "export JUMPSTARTER_CACHE_DIR=/tmp/jumpstarter GOPATH=/tmp/jumpstarter/go GOCACHE=/tmp/jumpstarter/go-build GOMODCACHE=/tmp/jumpstarter/go/pkg/mod CARGO_HOME=/tmp/jumpstarter/cargo
export PATH=/opt/jumpstarter/tools:/usr/local/go/bin:/usr/local/bin:\$PATH
cd /sandbox/src/github.com/jumpstarter-dev/jumpstarter/controller &&
export KUBEBUILDER_ASSETS=/opt/jumpstarter/tools/k8s/1.37.0-linux-amd64 &&
make build >/tmp/controller-build.log 2>&1 &&
go list ./... | grep -v /e2e | xargs go test -count=1 >/tmp/controller-test.log 2>&1"
echo "controller build/test OK"

podman exec "$DEV_NAME" sh -c "export JUMPSTARTER_CACHE_DIR=/tmp/jumpstarter CARGO_HOME=/tmp/jumpstarter/cargo
export PATH=/opt/jumpstarter/tools:/usr/local/go/bin:/usr/local/bin:\$PATH
cd /sandbox/src/github.com/jumpstarter-dev/jumpstarter/rust && cargo test --test integration"
echo "rust integration OK"

# Verify: pairing link
podman exec "$AGENT_NAME" sh -c '/usr/local/bin/k8s-pair 2>&1 | tail -3'

echo "two-sandbox: PASS"

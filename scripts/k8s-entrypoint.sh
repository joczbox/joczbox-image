#!/usr/bin/env bash
# Local OpenShell sandbox supervisor: zellij web (8082) + opencode serve (4096).
set -uo pipefail

# The sandbox runtime can override HOME; pin the image home so OpenCode and
# replicator use the paths the entrypoint configures.
export HOME=/sandbox/home

SESSION="${ZELLIJ_SESSION:-uf-sandbox}"
ZELLIJ_PORT="${ZELLIJ_WEB_PORT:-8082}"
# TERM for every pane. Zellij forces xterm for CLI panes and the web client
# yields "dumb", so the value is set through the config `env` block (the only
# thing that overrides it). The web client renders with xterm.js, so use the
# 256-colour xterm entry; `vt100` costs colour and `xterm` caps at 8.
# Override per sandbox with --env ZELLIJ_PANE_TERM=vt100.
ZELLIJ_PANE_TERM="${ZELLIJ_PANE_TERM:-xterm-256color}"
OPENCODE_PORT="${OPENCODE_PORT:-4096}"
OPENCODE_SERVICE_PORT="${OPENCODE_SERVICE_PORT:-15000}"
# The hosted (remote-rh-enmaas) provider. A site build sets HOSTED_LLM_BASE_URL_SITE from
# the ARG; a sandbox may override it with a plain HOSTED_LLM_BASE_URL env. The
# fallback is the public example and is unreachable on purpose: a site build is
# required for the hosted provider to work.
HOSTED_LLM_BASE_URL="${HOSTED_LLM_BASE_URL_SITE:-${HOSTED_LLM_BASE_URL:-https://llm.example.com/v1}}"
TOKENS=/sandbox/tokens.env
: >"$TOKENS"

# gnu zellij; the sandbox seccomp is default-allow (no shim).
ZJ=(/usr/local/bin/zellij)

# zellij resolves its config directory from its own home lookup, which here is
# /sandbox/.config rather than XDG_CONFIG_HOME. Without this it loads its
# generated default config and every pane keeps TERM=dumb.
export ZELLIJ_CONFIG_FILE="$XDG_CONFIG_HOME/zellij/config.kdl"

mkdir -p "$XDG_CONFIG_HOME/zellij" "$XDG_CACHE_HOME/zellij" \
         "$XDG_CONFIG_HOME/opencode" "$XDG_DATA_HOME" "$XDG_STATE_HOME"

# The zellij pane shell is /usr/local/bin/k8s-shell (the default_shell below).
# It owns the web-session rename, initial-tab reuse and oczjflow tab setup, so
# there is no separate .bashrc hook to run twice.

# Optional seed volume: a read-only PVC mounted at /seed via the Kubernetes
# driver_config (requires allow_driver_config=true on the gateway). The seed
# runs before OpenCode starts; seed.sh can populate /sandbox/src or
# /sandbox/worktrees. A /seed/workspace tree is copied as a fallback.
if [ -d /seed ]; then
  if [ -x /seed/seed.sh ]; then
    /seed/seed.sh >/sandbox/seed.log 2>&1 || true
  elif [ -d /seed/workspace ]; then
    cp -a /seed/workspace/. /sandbox/ 2>/dev/null || true
  fi
fi

# Install the baked UF OpenCode kit globally (commands/agents/skills) and the
# project .specify tree so /uf.*, /speckit.*, and /opsx-* work in the sandbox.
if [ -d /usr/local/share/uf/opencode/commands ]; then
  mkdir -p "$XDG_CONFIG_HOME/opencode/commands" \
           "$XDG_CONFIG_HOME/opencode/agents" \
           "$XDG_CONFIG_HOME/opencode/skills"
  cp -a /usr/local/share/uf/opencode/commands/. "$XDG_CONFIG_HOME/opencode/commands/"
  cp -a /usr/local/share/uf/opencode/agents/. "$XDG_CONFIG_HOME/opencode/agents/"
  cp -a /usr/local/share/uf/opencode/skills/. "$XDG_CONFIG_HOME/opencode/skills/"
fi
if [ -d /usr/local/share/uf/specify ] && [ ! -d /sandbox/.specify ]; then
  cp -a /usr/local/share/uf/specify /sandbox/.specify
fi
# Project plugins back the uf.* workflow commands (invoke-agent, review-dispatch,
# uf-workflow, uf-finale).
if [ -d /usr/local/share/uf/opencode/plugins ]; then
  mkdir -p /sandbox/.opencode
  cp -a /usr/local/share/uf/opencode/plugins /sandbox/.opencode/plugins
  cp -a /usr/local/share/uf/opencode/node_modules /sandbox/.opencode/node_modules
  cp -a /usr/local/share/uf/opencode/uf /sandbox/.opencode/uf
  cp -a /usr/local/share/uf/opencode/lib /sandbox/.opencode/lib
  cp -a /usr/local/share/uf/opencode/references /sandbox/.opencode/references
  cp -a /usr/local/share/uf/opencode/package.json /sandbox/.opencode/ 2>/dev/null || true
  cp -a /usr/local/share/uf/opencode/dcp.jsonc /sandbox/.opencode/ 2>/dev/null || true
fi
# Replicator MCP: initialize the per-user config/database (idempotent).
if command -v replicator >/dev/null 2>&1; then
  replicator setup > /sandbox/replicator-setup.log 2>&1 || true
fi
cat >"$XDG_CONFIG_HOME/zellij/config.kdl" <<EOF
web_server false
web_sharing "on"
default_shell "/usr/local/bin/k8s-shell"
// Pane TERM. Set here because zellij overrides the server environment:
// CLI-created panes get xterm and web-client panes get "dumb" without it.
env {
    TERM "$ZELLIJ_PANE_TERM"
}
EOF

# OpenCode config: Dewey MCP (in-container) + the lab LLM.
# The lab endpoint is OpenAI-compatible (/v1/chat/completions); the model list
# is served at /v1/models. Override with OPENCODE_LLM_BASE_URL/MODEL/API_KEY.
# The sandbox runtime overwrites some endpoint variables (it sets
# DEWEY_EMBEDDING_ENDPOINT=host.containers.internal on this driver), so the
# image also carries *_SITE copies that the runtime does not touch.
OPENCODE_LLM_BASE_URL="${OPENCODE_LLM_BASE_URL_SITE:-${OPENCODE_LLM_BASE_URL:-http://10.0.0.20:8080/v1}}"
OPENCODE_LLM_MODEL="${OPENCODE_LLM_MODEL:-ISTA-DASLab/Qwen3.8-27B-GSQ-RCO-GGUF:IQ3_S}"
OPENCODE_LLM_API_KEY="${OPENCODE_LLM_API_KEY:-local}"
# The operator declares the class in the sandbox environment. It selects the
# provider block and therefore the model, so a workspace that may only use local
# inference can never fall back to the hosted one. Absent means local.
case "${JOCZBOX_INFERENCE:-local}" in
  remote) DEFAULT_MODEL="hosted/${HOSTED_MODEL:-rits/deepseek-ai/DeepSeek-V4.1-Flash-1017}" ;;
  *)      DEFAULT_MODEL="lab/$OPENCODE_LLM_MODEL" ;;
esac

cat >"$XDG_CONFIG_HOME/opencode/opencode.json" <<EOF
{
  "mcp": {
    "dewey": {
      "type": "remote",
      "url": "http://127.0.0.1:3333/mcp/"
    },
    "replicator": {
      "type": "local",
      "command": ["/usr/local/bin/replicator", "serve"],
      "enabled": true
    }
  },
  "provider": {
    "lab": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "Lab LLM",
      "options": {
        "baseURL": "$OPENCODE_LLM_BASE_URL",
        "apiKey": "$OPENCODE_LLM_API_KEY"
      },
      "models": {
        "$OPENCODE_LLM_MODEL": { "name": "Lab model" }
      }
    },
    "hosted": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "Hosted LLM",
      "options": {
        "baseURL": "$HOSTED_LLM_BASE_URL",
        "timeout": 7200000,
        "apiKey": "{env:ENMAAS_API_KEY}"
      },
      "models": {
        "rits/zai-org/glm-5-3": {
          "modalities": {
            "input": ["text"],
            "output": ["text"]
          },
          "name": "rits/zai-org/glm-5-3",
          "limit": {
            "context": 1000000,
            "output": 128000
          }
        },
        "rits/deepseek-ai/DeepSeek-V4.1-Flash-1017": {
          "modalities": {
            "input": ["text", "image"],
            "output": ["text"]
          },
          "name": "rits/deepseek-ai/DeepSeek-V4.1-Flash-1017",
          "limit": {
            "context": 1000000,
            "output": 262144
          }
        },
        "rits/thinkingmachines/Inkling-2-Small": {
          "modalities": {
            "input": ["text", "image"],
            "output": ["text"]
          },
          "name": "rits/thinkingmachines/Inkling-2-Small",
          "limit": {
            "context": 1048576,
            "output": 262144
          }
        }
      }
    }
  },
  "model": "$DEFAULT_MODEL",
  "policies": [
    { "action": "provider.use", "resource": "*", "effect": "deny" },
    { "action": "provider.use", "resource": "lab", "effect": "allow" },
    { "action": "provider.use", "resource": "hosted", "effect": "allow" }
  ],
  "plugin": [
    "/sandbox/.opencode/plugins/invoke-agent/index.ts",
    "/sandbox/.opencode/plugins/review-dispatch/index.ts",
    "/sandbox/.opencode/plugins/uf-workflow/index.ts",
    "/sandbox/.opencode/plugins/uf-finale/index.ts"
  ]
}
EOF

# Restrict the provider catalog to the platform's providers. The base policy
# denies everything and re-allows the two blocks above. An explicit /connect
# provider is allowed by listing its provider ID, one per line, in
# $XDG_CONFIG_HOME/opencode/allowed-providers; the file lives on the sandbox
# PVC and survives restarts. A "*" entry is ignored so the deny cannot be
# undone by accident.
allowed_providers="$XDG_CONFIG_HOME/opencode/allowed-providers"
if [ -f "$allowed_providers" ] && command -v jq >/dev/null 2>&1; then
  extra=$(jq -R -s '
    split("\n")
    | map(gsub("^\\s+|\\s+$"; ""))
    | map(select(length > 0 and . != "*"))
    | map({action: "provider.use", resource: ., effect: "allow"})
  ' "$allowed_providers" 2>/dev/null || true)
  if [ -n "$extra" ] && [ "$extra" != "[]" ]; then
    tmp=$(mktemp)
    if jq --argjson extra "$extra" '.policies = ((.policies // []) + $extra)' \
        "$XDG_CONFIG_HOME/opencode/opencode.json" >"$tmp" 2>/dev/null; then
      mv "$tmp" "$XDG_CONFIG_HOME/opencode/opencode.json"
    else
      rm -f "$tmp"
      echo "opencode: ignoring malformed allowed-providers overlay" >&2
    fi
  fi
fi

# Optional OpenCode project root (e.g. an org root or repo seeded into the
# workspace). The directory must exist when the service starts.
if [ -n "${OPENCODE_PROJECT_DIR:-}" ] && [ -d "$OPENCODE_PROJECT_DIR" ]; then
  cd "$OPENCODE_PROJECT_DIR"
fi

# Web server first, then the session, so the session server owns the panes
# from the start (web_sharing applies to new sessions).
"${ZJ[@]}" web --stop >/dev/null 2>&1 || true
"${ZJ[@]}" web --start -d --ip 127.0.0.1 --port "$ZELLIJ_PORT"
sleep 2
"${ZJ[@]}" web --status || true

# Zellij 0.46: a session created by the CLI is not registered with the web
# server's client registry (web clients log "Unknown web_client_id" and
# reconnect forever). Create sessions from the web client instead. Set
# ZELLIJ_PRELOAD_SESSION=1 to opt back into a CLI-created default session.
if [ "${ZELLIJ_PRELOAD_SESSION:-0}" = "1" ]; then
  "${ZJ[@]}" attach --create-background "$SESSION" >/dev/null 2>&1 || true
  sleep 1
fi

ZTOK_OUT="$("${ZJ[@]}" web --create-token 2>&1 || true)"
printf '%s\n' "$ZTOK_OUT" > /sandbox/zellij-web-token.txt
ZTOK="$(printf '%s\n' "$ZTOK_OUT" | awk '/^token_[0-9]+:/ {print $2}' | tail -1)"
printf 'ZELLIJ_WEB_TOKEN=%s\n' "$ZTOK" >>"$TOKENS"
printf 'ZELLIJ_WEB_URL=http://127.0.0.1:%s/\n' "$ZELLIJ_PORT" >>"$TOKENS"

# Dewey: single in-container knowledge server over the workspace vault.
# Semantic search needs the lab embedding endpoint AND a persistent store. When
# the egress policy blocks the endpoint, start in degraded keyword mode instead
# of exiting so the MCP tools remain available.
if command -v dewey >/dev/null 2>&1; then
  DEWEY_VAULT="${DEWEY_VAULT:-/sandbox}"
  DEWEY_ARGS=(serve --vault "$DEWEY_VAULT" --http 127.0.0.1:3333)
  DEWEY_MODE=embeddings
  DEWEY_MODEL="${DEWEY_EMBEDDING_MODEL:-granite-embedding:30m}"
  DEWEY_ENDPOINT="${DEWEY_EMBEDDING_ENDPOINT_SITE:-${DEWEY_EMBEDDING_ENDPOINT:-http://10.0.0.20:11434}}"
  export DEWEY_EMBEDDING_MODEL="$DEWEY_MODEL"
  export DEWEY_EMBEDDING_ENDPOINT="$DEWEY_ENDPOINT"
  # Probe with retries: the sandbox network brokered path is not ready in the
  # first second of the container, and a single failed probe would silently
  # downgrade the sandbox to keyword mode with no store or index.
  DEWEY_TAGS=""
  for _ in $(seq 1 10); do
    DEWEY_TAGS="$(curl -fsS -m 3 "$DEWEY_ENDPOINT/api/tags" 2>/dev/null || true)"
    [ -n "$DEWEY_TAGS" ] && break
    sleep 2
  done
  if ! printf '%s' "$DEWEY_TAGS" | grep -Fq "\"$DEWEY_MODEL\""; then
    DEWEY_ARGS+=(--no-embeddings)
    DEWEY_MODE=keyword
  fi

  # A vault without .dewey/ has no persistent store, and every semantic search
  # then fails with "no persistent store configured". Init once, then pin the
  # embedding block: `dewey init` writes localhost:11434 and granite-embedding:30m,
  # which this sandbox cannot reach.
  if [ "$DEWEY_MODE" = embeddings ]; then
    [ -d "$DEWEY_VAULT/.dewey" ] || dewey init --vault "$DEWEY_VAULT" >/dev/null 2>&1 || true
    if [ -d "$DEWEY_VAULT/.dewey" ]; then
      cat > "$DEWEY_VAULT/.dewey/config.yaml" <<CONF
# Generated by k8s-entrypoint.sh from DEWEY_EMBEDDING_*.
embedding:
  model: $DEWEY_MODEL
  endpoint: $DEWEY_ENDPOINT
CONF
    fi
  fi

  # Build the index before the server opens the store: one SQLite writer at a
  # time. Incremental, so a restart only indexes what changed. Set
  # DEWEY_INDEX_ON_START=0 for a very large vault.
  if [ "$DEWEY_MODE" = embeddings ] && [ "${DEWEY_INDEX_ON_START:-1}" = "1" ]; then
    timeout "${DEWEY_INDEX_TIMEOUT:-180}" dewey index --vault "$DEWEY_VAULT" \
      >>/sandbox/dewey.log 2>&1 || true
  fi

  dewey "${DEWEY_ARGS[@]}" > /sandbox/dewey.log 2>&1 &
  DEWEY_PID=$!

  printf 'DEWEY_URL=http://127.0.0.1:3333/mcp/\n' >>"$TOKENS"
  printf 'DEWEY_MODE=%s\n' "$DEWEY_MODE" >>"$TOKENS"
  printf 'DEWEY_MODEL=%s\n' "$DEWEY_MODEL" >>"$TOKENS"
else
  DEWEY_PID=""
fi

# OpenCode 2.3.2: the 4096 process is the web client; the service is the
# backend the browser pairs with. Run the service ourselves on a pinned port
# (the `service start` helper picks an ephemeral port and ignores service.json
# on restart), so the OpenShell forward and pairing links are deterministic.
opencode service set port "$OPENCODE_SERVICE_PORT" >/dev/null 2>&1 || true
opencode service stop >/dev/null 2>&1 || true
CORS_ARGS=()
if [ -n "${OPENCODE_WEB_ORIGIN:-}" ]; then
  CORS_ARGS=(--cors "$OPENCODE_WEB_ORIGIN")
fi
opencode serve --service --hostname 127.0.0.1 --port "$OPENCODE_SERVICE_PORT" \
  "${CORS_ARGS[@]}" > /sandbox/opencode-service.log 2>&1 &
SERVICE_PID=$!
for i in $(seq 1 30); do
  grep -q 'server listening' /sandbox/opencode-service.log 2>/dev/null && break
  sleep 1
done
printf 'OPENCODE_SERVICE_URL=http://127.0.0.1:%s/\n' "$OPENCODE_SERVICE_PORT" >>"$TOKENS"
printf 'OPENCODE_PAIR_URL=%s\n' "${OPENCODE_PAIR_URL:-}" >>"$TOKENS"

# OpenCode 2.3.2: honour a supplied OPENCODE_SERVER_PASSWORD (from a Secret via
# `sandbox create --env-from`); otherwise use the generated one from the log.
OCPASS="${OPENCODE_SERVER_PASSWORD:-}"
opencode serve --hostname 0.0.0.0 --port "$OPENCODE_PORT" --print-logs \
  > /sandbox/opencode.log 2>&1 &
OPID=$!
if [ -z "$OCPASS" ]; then
  for i in $(seq 1 30); do
    grep -q 'server password' /sandbox/opencode.log 2>/dev/null && break
    sleep 1
  done
  OCPASS="$(grep -oE 'server password [A-Za-z0-9_-]+' /sandbox/opencode.log | awk '{print $3}' | tail -1)"
fi
printf 'OPENCODE_SERVER_PASSWORD=%s\n' "$OCPASS" >>"$TOKENS"
grep -iE 'token|password|http|listening' /sandbox/opencode.log >>"$TOKENS" 2>/dev/null || true
printf 'OPENCODE_URL=http://127.0.0.1:%s/\n' "$OPENCODE_PORT" >>"$TOKENS"

# Org-scoped session bootstrap: wait for the seed's AGENTS.md, create the one
# OpenCode session at the org root, and rename/tab the web-created zellij
# session. The helper is independent of the entrypoint wait so a task sandbox
# still starts the runner even when no session is opened.
/usr/local/bin/k8s-session-init > /sandbox/session-init.log 2>&1 &
SESSION_INIT_PID=$!
printf 'SESSION_INIT=started pid=%s\n' "$SESSION_INIT_PID" >>"$TOKENS"

echo "== sandbox tokens =="
cat "$TOKENS"

# Task mode: the operator places a payload and an attempt token after the
# sandbox is up, so the runner starts unconditionally and waits for work. It
# runs beside the services because the operator never execs into the sandbox;
# a sandbox that is never given a payload simply sleeps.
#
# Export the resolved model variables: the runner is a child process, and its
# `--model` must match the provider/model block written above. Without the
# export it falls back to a generic lab name the local provider does not serve,
# which surfaces as ModelUnavailable before the agent reads the change.
export OPENCODE_LLM_BASE_URL OPENCODE_LLM_MODEL OPENCODE_LLM_API_KEY
export HOSTED_LLM_BASE_URL HOSTED_MODEL
mkdir -p /sandbox/task
/usr/local/bin/k8s-task-run > /sandbox/task.log 2>&1 &
TASK_PID=$!
printf 'TASK_RUNNER=started pid=%s\n' "$TASK_PID" >>"$TOKENS"

cleanup() { kill "$OPID" 2>/dev/null || true; [ -n "${TASK_PID:-}" ] && kill "$TASK_PID" 2>/dev/null || true; [ -n "${SESSION_INIT_PID:-}" ] && kill "$SESSION_INIT_PID" 2>/dev/null || true; [ -n "${SERVICE_PID:-}" ] && kill "$SERVICE_PID" 2>/dev/null || true; [ -n "${DEWEY_PID:-}" ] && kill "$DEWEY_PID" 2>/dev/null || true; "${ZJ[@]}" web --stop >/dev/null 2>&1 || true; }
trap cleanup EXIT INT TERM
wait "$OPID"

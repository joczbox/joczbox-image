#!/usr/bin/env bash
# Seed a workspace: materialise the declared repositories, the org layout and
# the task context into a running sandbox.
#
# Runs outside the sandbox. The forge credential is read-only here; the
# repository content is uploaded through the gateway, not cloned inside the
# sandbox.
#
# Environment:
#   ORG, SANDBOX, WORKSPACE   identity (required)
#   REPOS                     JSON [{name,revision,dest}] (required)
#   GATEWAY_ENDPOINT          gateway the Job calls (required by the CLI)
#   SRC_ROOT                  /sandbox/src
#   WORKTREE_ROOT             /sandbox/worktrees
#   CONTEXT_ROOT              /sandbox/context
#   CONTEXT_PATHS             JSON array of repository-relative paths
#   CONTEXT_REF               the work item the task is about
#   REPO_BASE                 source base (default https://github.com/<ORG>)
#   GATEWAY_NAME              CLI gateway name (default okd)
#   OIDC_*                    operator client credentials for the CLI token
#   RESULT_PATH               /workspace/seed-result.json
set -uo pipefail

# The gateway scope this installation owns. The CLI defaults to "default"; the
# operator sets this so a Job never targets the wrong environment.
OPENSHELL_WORKSPACE="${OPENSHELL_WORKSPACE:-default}"

: "${ORG:?ORG is required}"
: "${SANDBOX:?SANDBOX is required}"
: "${WORKSPACE:?WORKSPACE is required}"
: "${REPOS:?REPOS is required}"
: "${GATEWAY_ENDPOINT:?GATEWAY_ENDPOINT is required}"

SRC_ROOT=${SRC_ROOT:-/sandbox/src}
WORKTREE_ROOT=${WORKTREE_ROOT:-/sandbox/worktrees}
CONTEXT_ROOT=${CONTEXT_ROOT:-/sandbox/context}
CONTEXT_PATHS=${CONTEXT_PATHS:-[]}
CONTEXT_REF=${CONTEXT_REF:-}
REPO_BASE=${REPO_BASE:-https://github.com/$ORG}
RESULT_PATH=${RESULT_PATH:-/workspace/seed-result.json}
WORK=${WORK_DIR:-/workspace}
GATEWAY_NAME=${GATEWAY_NAME:-okd}
export HOME=${HOME_DIR:-/tmp/home}
export XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$HOME/.cache" \
  XDG_DATA_HOME="$HOME/.local/share" XDG_STATE_HOME="$HOME/.local/state"
export OPENSHELL_GATEWAY="$GATEWAY_NAME"

mkdir -p "$WORK" "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME"
results='[]'
first_repo=""

# upload LOCAL DEST copies a local tree into the sandbox through the gateway.
upload() {
  # --no-git-ignore is required: the default upload honours ignore rules and
  # would omit .git, leaving a checkout that cannot be published.
  openshell -g "$GATEWAY_NAME" --workspace "$OPENSHELL_WORKSPACE" sandbox upload --no-git-ignore "$SANDBOX" "$1" "$2"
}

# write_cli_identity gives the CLI the gateway record and a token minted from
# the operator client credentials, so a Job never needs an interactive login.
write_cli_identity() {
  local endpoint dir token_endpoint response access expires
  [ -n "${OIDC_CLIENT_ID:-}" ] || return 0
  endpoint=$(printf '%s' "$GATEWAY_ENDPOINT" | sed -e 's#^grpcs://#https://#' -e 's#^grpc://#http://#' -e 's#:443$##')
  dir="$HOME/.config/openshell/gateways/$GATEWAY_NAME"
  mkdir -p "$dir"
  chmod 700 "$HOME/.config" "$HOME/.config/openshell" "$HOME/.config/openshell/gateways" "$dir" 2>/dev/null || true
  jq -n --arg name "$GATEWAY_NAME" --arg ep "$endpoint" \
    --arg iss "${OIDC_ISSUER:-}" --arg cid "${OIDC_CLIENT_ID:-}" \
    '{name:$name, gateway_endpoint:$ep, is_remote:true, gateway_port:0,
      auth_mode:"oidc", oidc_issuer:$iss, oidc_client_id:$cid}' > "$dir/metadata.json"
  token_endpoint=${OIDC_TOKEN_ENDPOINT:-${OIDC_ISSUER%/}/protocol/openid-connect/token}
  response=$(curl -sS -X POST "$token_endpoint" \
    -d grant_type=client_credentials -d client_id="$OIDC_CLIENT_ID" \
    -d client_secret="$OIDC_CLIENT_SECRET" -d "audience=${OIDC_AUDIENCE:-}") || return 1
  access=$(jq -r '.access_token // empty' <<<"$response")
  expires=$(jq -r '.expires_in // 300' <<<"$response")
  [ -n "$access" ] || return 1
  jq -n --arg t "$access" --arg iss "${OIDC_ISSUER:-}" --arg cid "${OIDC_CLIENT_ID:-}" \
    --argjson exp "$(( $(date +%s) + expires ))" \
    '{access_token:$t, refresh_token:"", expires_at:$exp, issuer:$iss, client_id:$cid}' > "$dir/oidc_token.json"
  chmod 600 "$dir/metadata.json" "$dir/oidc_token.json"
}
write_cli_identity || echo "seed: warning: could not mint a gateway token; uploads may fail" >&2

record() { # name revision default result message
  results=$(jq -c --arg n "$1" --arg r "$2" --arg d "$3" --arg res "$4" --arg m "$5" \
    '. + [{name:$n, revision:$r, defaultBranch:$d, result:$res, message:$m}]' <<<"$results")
}

fail_all() { # message
  local message=$1
  while IFS= read -r repo; do
    record "$repo" "" "" "Failed" "$message"
  done < <(jq -r '.[].name' <<<"$REPOS")
  finish
}

finish() {
  jq -n --arg schema "joczbox.seed/v1" --argjson repos "$results" \
    '{schema:$schema, repos:$repos}' > "$RESULT_PATH"
  # The operator reads the result from the terminated container's message.
  if [ -w /dev/termination-log ]; then
    cp "$RESULT_PATH" /dev/termination-log 2>/dev/null || true
  fi
  cat "$RESULT_PATH"
}

echo "seed: org=$ORG sandbox=$SANDBOX repos=$(jq 'length' <<<"$REPOS")"
# The upload CLI copies a directory *into* its destination, so the parent must
# exist and the repository directory is created by the upload.
openshell -g "$GATEWAY_NAME" --workspace "$OPENSHELL_WORKSPACE" sandbox exec "$SANDBOX" -- mkdir -p "$SRC_ROOT/$ORG" >/dev/null 2>&1 || true

while IFS= read -r repo; do
  revision=$(jq -r --arg n "$repo" '.[]|select(.name==$n)|.revision // ""' <<<"$REPOS")
  dest=$(jq -r --arg n "$repo" '.[]|select(.name==$n)|.dest' <<<"$REPOS")
  url=$(jq -r --arg n "$repo" '.[]|select(.name==$n)|.url // ""' <<<"$REPOS")
  [ -z "$url" ] && url="$REPO_BASE/$repo.git"
  clone="$WORK/repos/$repo"
  rm -rf "$clone"
  # A private Forgejo repository needs the read-only token as an Authorization
  # header; Basic auth is not accepted for this token type. A public repository
  # clones without it.
  if [ -n "${FORGEJO_TOKEN:-}" ]; then
    # Pass the header through git's config environment, not argv, so the token
    # is not visible in the process command line.
    GIT_TERMINAL_PROMPT=0 GIT_CONFIG_COUNT=1 \
      GIT_CONFIG_KEY_0=http.extraheader \
      GIT_CONFIG_VALUE_0="Authorization: token $FORGEJO_TOKEN" \
      git clone --quiet "$url" "$clone" >/dev/null 2>&1
  else
    GIT_TERMINAL_PROMPT=0 git clone --quiet "$url" "$clone" >/dev/null 2>&1
  fi
  if [ ! -d "$clone/.git" ]; then
    record "$repo" "" "" "Failed" "clone $url failed"
    continue
  fi
  if [ -n "$revision" ]; then
    if ! git -C "$clone" checkout --quiet "$revision" >/dev/null 2>&1; then
      record "$repo" "" "" "Failed" "revision $revision not found"
      continue
    fi
  fi
  commit=$(git -C "$clone" rev-parse HEAD)
  default=$(git -C "$clone" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')
  [ -z "$default" ] && default=$(git -C "$clone" rev-parse --abbrev-ref HEAD)
  if ! upload "$clone" "$(dirname "$dest")"; then
    record "$repo" "$commit" "$default" "Failed" "upload to $dest failed"
    continue
  fi
  record "$repo" "$commit" "$default" "Seeded" ""
  [ -z "$first_repo" ] && first_repo="$clone"
done < <(jq -r '.[].name' <<<"$REPOS")

# Org layout: the project config points OpenCode at the org worktree directory.
layout="$WORK/layout"
mkdir -p "$layout"
cat > "$layout/opencode.json" <<EOF
{
  "worktree": {
    "directory": "$WORKTREE_ROOT/$ORG"
  }
}
EOF
upload "$layout/opencode.json" "$SRC_ROOT/$ORG/opencode.json" ||
  echo "seed: warning: could not upload opencode.json" >&2

# oczjflow init writes AGENTS.md and the session layout in the sandbox.
openshell -g "$GATEWAY_NAME" --workspace "$OPENSHELL_WORKSPACE" sandbox exec "$SANDBOX" -- sh -c "
  export HOME=/sandbox/home XDG_CONFIG_HOME=/sandbox/home/.config XDG_CACHE_HOME=/sandbox/home/.cache XDG_DATA_HOME=/sandbox/home/.local/share XDG_STATE_HOME=/sandbox/home/.local/state
  mkdir -p '$WORKTREE_ROOT/$ORG'
  cd '$SRC_ROOT/$ORG'
  OCZJFLOW_SRC_ROOT='$SRC_ROOT' OCZJFLOW_WORKTREE_ROOT='$WORKTREE_ROOT' oczjflow init '$ORG'
" >/dev/null 2>&1 || echo "seed: warning: oczjflow init failed" >&2

# Task context, staged where the agent reads it.
# Name the directory after the workspace: the upload copies it into
# CONTEXT_ROOT, producing CONTEXT_ROOT/<workspace>.
context="$WORK/$WORKSPACE"
mkdir -p "$context"
if [ -n "$first_repo" ]; then
  while IFS= read -r relative; do
    [ -z "$relative" ] && continue
    if [ -e "$first_repo/$relative" ]; then
      mkdir -p "$context/$(dirname "$relative")"
      cp -a "$first_repo/$relative" "$context/$relative"
    else
      echo "seed: warning: context path $relative is not in $first_repo" >&2
    fi
  done < <(jq -r '.[]' <<<"$CONTEXT_PATHS")
fi
jq -n --arg org "$ORG" --arg workspace "$WORKSPACE" --arg ref "$CONTEXT_REF" \
  --argjson paths "$CONTEXT_PATHS" \
  '{org:$org, workspace:$workspace, ref:$ref, paths:$paths, branch:"", allowedPaths:[], outputSchema:"joczbox.task/v1"}' \
  > "$context/task.json"
upload "$context" "$CONTEXT_ROOT" ||
  echo "seed: warning: could not upload context" >&2

finish

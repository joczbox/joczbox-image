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
#   RESULT_PATH               /workspace/seed-result.json
#   GH_TOKEN                  read-only forge credential (from the Job Secret)
set -uo pipefail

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

mkdir -p "$WORK"
results='[]'
first_repo=""

# upload LOCAL DEST copies a local tree into the sandbox through the gateway.
upload() {
  openshell --gateway-endpoint "$GATEWAY_ENDPOINT" sandbox upload "$SANDBOX" "$1" "$2"
}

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

while IFS= read -r repo; do
  revision=$(jq -r --arg n "$repo" '.[]|select(.name==$n)|.revision // ""' <<<"$REPOS")
  dest=$(jq -r --arg n "$repo" '.[]|select(.name==$n)|.dest' <<<"$REPOS")
  clone="$WORK/repos/$repo"
  rm -rf "$clone"
  if ! git clone --quiet "$REPO_BASE/$repo.git" "$clone" >/dev/null 2>&1; then
    record "$repo" "" "" "Failed" "clone $REPO_BASE/$repo.git failed"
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
  if ! upload "$clone" "$dest"; then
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
openshell --gateway-endpoint "$GATEWAY_ENDPOINT" sandbox exec "$SANDBOX" -- sh -c "
  export HOME=/sandbox/home XDG_CONFIG_HOME=/sandbox/home/.config XDG_CACHE_HOME=/sandbox/home/.cache XDG_DATA_HOME=/sandbox/home/.local/share XDG_STATE_HOME=/sandbox/home/.local/state
  mkdir -p '$WORKTREE_ROOT/$ORG'
  cd '$SRC_ROOT/$ORG'
  OCZJFLOW_SRC_ROOT='$SRC_ROOT' OCZJFLOW_WORKTREE_ROOT='$WORKTREE_ROOT' oczjflow init '$ORG'
" >/dev/null 2>&1 || echo "seed: warning: oczjflow init failed" >&2

# Task context, staged where the agent reads it.
context="$WORK/context"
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
upload "$context" "$CONTEXT_ROOT/$WORKSPACE" ||
  echo "seed: warning: could not upload context" >&2

finish

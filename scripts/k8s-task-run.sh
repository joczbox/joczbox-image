#!/usr/bin/env bash
# Run the task payload's OpenSpec change in this sandbox and report the result.
#
# Contract (see the operator's specs/004-task-mode-workspaces/contracts/):
#   $TASK_DIR/attempt      decimal attempt number, written before the payload
#   $TASK_DIR/payload.json joczbox.task/v1
#   $TASK_DIR/result.json  joczbox.task-result/v1, written atomically
#
# One sandbox spans every attempt: a changed attempt token resets the checkout
# and runs the agent again. The operator never execs into the sandbox.
set -uo pipefail

TASK_DIR="${TASK_DIR:-/sandbox/task}"
SRC_ROOT="${SRC_ROOT:-/sandbox/src}"
PAYLOAD="$TASK_DIR/payload.json"
RESULT="$TASK_DIR/result.json"
ATTEMPT_FILE="$TASK_DIR/attempt"
# TASK_ONCE=1 runs a single attempt and exits (used by the contract test).
TASK_ONCE="${TASK_ONCE:-0}"
TASK_POLL_SECONDS="${TASK_POLL_SECONDS:-5}"
TASK_AGENT="${TASK_AGENT:-opencode}"
# The model follows the inference class the operator declares in the sandbox
# environment: local keeps every request on the installation's lab host, remote
# uses the hosted provider. TASK_MODEL still overrides both for a one-off.
case "${JOCZBOX_INFERENCE:-local}" in
  remote) default_model="hosted/${HOSTED_MODEL:-rits/deepseek-ai/DeepSeek-V4.1-Flash-1017}" ;;
  *)      default_model="lab/${OPENCODE_LLM_MODEL:-${TASK_LOCAL_MODEL:-qwen3-coder}}" ;;
esac
TASK_MODEL="${TASK_MODEL:-$default_model}"

# write_result attempt exit timedout kind commit tail
write_result() {
  local attempt=$1 exit_code=$2 timed_out=$3 kind=$4 commit=$5 tail=$6
  jq -n --arg schema "joczbox.task-result/v1" \
    --argjson attempt "$attempt" --argjson exitCode "$exit_code" \
    --argjson timedOut "$timed_out" --arg failureKind "$kind" \
    --arg commit "$commit" --arg outputTail "$tail" \
    '{schema:$schema, attempt:$attempt, exitCode:$exitCode, timedOut:$timedOut,
      failureKind:$failureKind, commit:$commit, outputTail:$outputTail,
      finishedAt:(now | strftime("%Y-%m-%dT%H:%M:%SZ"))}' \
    > "$RESULT.tmp" && mv "$RESULT.tmp" "$RESULT"
}

# redact removes credential values before anything is written to the result. The
# sandbox holds read-only placeholders, but a run can still echo one, and the
# tail ends up in status.
redact() {
  local text=$1 name value
  while IFS='=' read -r name value; do
    case "$name" in
      *TOKEN*|*SECRET*|*PASSWORD*|*API_KEY*|*APIKEY*)
        if [ -n "$value" ] && [ "${#value}" -ge 8 ]; then
          text=${text//"$value"/[redacted]}
        fi
        ;;
    esac
  done < <(env)
  printf '%s' "$text" | sed -E \
    -e 's/(ghp_|github_pat_|glpat-|xox[baprs]-)[A-Za-z0-9_-]{8,}/\1[redacted]/g' \
    -e 's/(sk-)[A-Za-z0-9]{16,}/\1[redacted]/g'
}

# find_checkout locates the seeded repository by name.
find_checkout() {
  local repo=$1
  find "$SRC_ROOT" -maxdepth 5 -type d -name "$repo" 2>/dev/null | head -n1
}

# run_attempt applies one attempt.
run_attempt() {
  local attempt=$1 repo change branch budget project rc out tail kind commit timed_out=false

  repo=$(jq -r '.repo // empty' "$PAYLOAD" 2>/dev/null)
  change=$(jq -r '.change // empty' "$PAYLOAD" 2>/dev/null)
  branch=$(jq -r '.branch // empty' "$PAYLOAD" 2>/dev/null)
  budget=$(jq -r '.timeoutSeconds // 1800' "$PAYLOAD" 2>/dev/null)

  project=$(find_checkout "$repo")
  if [ -z "$project" ]; then
    write_result "$attempt" 1 false agent "" "no checkout for repository $repo"
    return
  fi
  if [ ! -d "$project/openspec/changes/$change" ]; then
    write_result "$attempt" 1 false missing-change "" \
      "openspec/changes/$change is not present in the checkout"
    return
  fi

  # Every attempt starts from the branch head: a retry must not inherit a
  # half-finished tree.
  git -C "$project" checkout -q -B "$branch" >/dev/null 2>&1 || true
  git -C "$project" reset -q --hard >/dev/null 2>&1 || true
  git -C "$project" clean -qfd >/dev/null 2>&1 || true

  # The sandbox's agent tooling writes its own state into the work tree (.uf/).
  # That is never part of a task's change, and the publish gate rightly refuses
  # a protected path, so keep it out of the index with a local exclude. The file
  # lives in .git and is not committed; anything else the agent touches still
  # surfaces at the gate instead of being dropped silently.
  exclude="$(git -C "$project" rev-parse --absolute-git-dir)/info/exclude"
  mkdir -p "$(dirname "$exclude")"
  grep -qxF '.uf/' "$exclude" 2>/dev/null || printf '%s\n' '.uf/' >>"$exclude"

  out=$(cd "$project" && timeout "$budget" "$TASK_AGENT" run \
    --model "$TASK_MODEL" \
    "Apply the OpenSpec change '$change'. Read openspec/changes/$change/ and implement it. Do not create branches, commits or pushes." 2>&1)
  rc=$?

  tail=$(redact "$(printf '%s' "$out" | tail -c 1024 | tr -d '\000')")

  if [ "$rc" -eq 124 ]; then
    timed_out=true
    kind=agent
  elif [ "$rc" -ne 0 ]; then
    case "$out" in
      *"Model unavailable"*) kind=model-unavailable ;;
      *) kind=agent ;;
    esac
  else
    kind=none
  fi

  commit=""
  if [ "$rc" -eq 0 ] && [ -n "$(git -C "$project" status --porcelain 2>/dev/null)" ]; then
    git -C "$project" add -A >/dev/null 2>&1 || true
    git -C "$project" -c user.name="joczbox task" -c user.email="task.runner@joczbox.kieley.io" \
      commit -qm "task($change): apply $change" >/dev/null 2>&1 || true
    commit=$(git -C "$project" rev-parse HEAD 2>/dev/null || echo "")
  fi

  write_result "$attempt" "$rc" "$timed_out" "$kind" "$commit" "$tail"
}

main() {
  local last="" current
  while true; do
    # No payload yet: nothing to do. A task sandbox waits for the operator.
    if [ ! -f "$PAYLOAD" ]; then
      [ "$TASK_ONCE" = "1" ] && return 0
      sleep "$TASK_POLL_SECONDS"
      continue
    fi
    current=$(tr -d '[:space:]' < "$ATTEMPT_FILE" 2>/dev/null || true)
    if [ -n "$current" ] && [ "$current" != "$last" ]; then
      last=$current
      # A supervisor restart must not repeat an attempt whose result is already
      # on disk; the operator counts attempts, not runs.
      if [ -f "$RESULT" ] && [ "$(jq -r '.attempt // 0' "$RESULT" 2>/dev/null)" = "$current" ]; then
        continue
      fi
      # The operator writes the token before the payload; give it a beat.
      sleep 1
      run_attempt "$current"
      [ "$TASK_ONCE" = "1" ] && return 0
    fi
    [ "$TASK_ONCE" = "1" ] && return 0
    sleep "$TASK_POLL_SECONDS"
  done
}

main

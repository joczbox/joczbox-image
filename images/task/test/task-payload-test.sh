#!/usr/bin/env bash
# Contract test for scripts/k8s-task-run.sh: payload intake, argv, reset, commit
# and result reporting, with a stub agent on PATH.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
runner="$here/scripts/k8s-task-run.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# setup_project creates a repository with the change directory on its branch.
setup_project() {
  local change=${1:-add-x}
  rm -rf "$work/src" "$work/task"
  mkdir -p "$work/src/forge.example.com/org/repo/openspec/changes/$change"
  git -C "$work/src/forge.example.com/org/repo" init -q -b main
  git -C "$work/src/forge.example.com/org/repo" config user.email test@example.com
  git -C "$work/src/forge.example.com/org/repo" config user.name test
  printf 'package main\n' > "$work/src/forge.example.com/org/repo/main.go"
  printf '## proposal\n' > "$work/src/forge.example.com/org/repo/openspec/changes/$change/proposal.md"
  git -C "$work/src/forge.example.com/org/repo" add .
  git -C "$work/src/forge.example.com/org/repo" commit -qm init
  git -C "$work/src/forge.example.com/org/repo" checkout -q -b "opsx/$change"
  mkdir -p "$work/task"
  jq -n --arg change "$change" '{schema:"joczbox.task/v1", repo:"repo", change:$change,
    branch:("opsx/"+$change), attempt:1, timeoutSeconds:600,
    payloadHash:"sha256:0000000000000000000000000000000000000000000000000000000000000000"}' \
    > "$work/task/payload.json"
  printf '1\n' > "$work/task/attempt"
}

# stub_agent installs an agent that records its argv and behaves per STUB_MODE.
mkdir -p "$work/bin"
cat > "$work/bin/opencode" <<'STUB'
#!/usr/bin/env bash
printf '%s' "$*" > "$STUB_ARGV"
printf 'x\n' >> "$STUB_COUNT"
case "${STUB_MODE:-ok}" in
  ok)      mkdir -p .uf/replicator
           printf 'noise\n' > .uf/replicator/replicator.log
           printf 'applied\n' >> main.go; exit 0 ;;
  model)   echo "Error: Model unavailable: bogus/model" >&2; exit 1 ;;
  leak)    printf 'using token ghp_%s\n' "abcdefghijklmnopqrstuvwxyz0123456789" >&2; exit 1 ;;
  timeout) exit 124 ;;
  *)       echo "boom" >&2; exit 1 ;;
esac
STUB
chmod +x "$work/bin/opencode"

run_task() { # mode
  STUB_MODE="$1" STUB_ARGV="$work/argv" STUB_COUNT="$work/count" TASK_ONCE=1 \
    JOCZBOX_INFERENCE="${JOCZBOX_INFERENCE-remote}" OPENCODE_LLM_MODEL=lab-model-x \
    TASK_DIR="$work/task" SRC_ROOT="$work/src" TASK_AGENT="$work/bin/opencode" \
    PATH="$work/bin:$PATH" bash "$runner"
}

# 1. Happy path: the agent runs, the tree is committed, the result reports it.
setup_project
printf 'stale\n' > "$work/src/forge.example.com/org/repo/untracked.txt"
run_task ok
[ -f "$work/task/result.json" ] || fail "no result written"
jq -e '.schema=="joczbox.task-result/v1" and .attempt==1 and .exitCode==0 and .timedOut==false and .failureKind=="none"' \
  "$work/task/result.json" >/dev/null || fail "unexpected result: $(cat "$work/task/result.json")"
commit=$(jq -r '.commit' "$work/task/result.json")
[ -n "$commit" ] || fail "no commit recorded"
git -C "$work/src/forge.example.com/org/repo" cat-file -e "$commit" 2>/dev/null || fail "recorded commit does not exist"
[ ! -f "$work/src/forge.example.com/org/repo/untracked.txt" ] || fail "the attempt did not reset the work tree"
author=$(git -C "$work/src/forge.example.com/org/repo" log -1 --format='%an <%ae>' "$commit")
[ "$author" = "joczbox task <task.runner@joczbox.kieley.io>" ] \
  || fail "commit identity is %s" "$author"
case "$(cat "$work/argv")" in
  run\ *) : ;;
  *) fail "argv did not start with run: $(cat "$work/argv")" ;;
esac
grep -q -- '--format' "$work/argv" && fail "argv must not request the JSON stream"
# The task agent must run on the hosted (remote-rh-enmaas) provider, never the lab model.
grep -q -- '--model hosted/' "$work/argv" || fail "argv did not select a hosted model: $(cat "$work/argv")"
grep -q -- '--model lab/' "$work/argv" && fail "argv selected the lab model: $(cat "$work/argv")"

# 1a. A local-class sandbox must select the lab model, never the hosted one.
setup_project
JOCZBOX_INFERENCE=local run_task ok
grep -q -- '--model lab/lab-model-x' "$work/argv" \
  || fail "a local sandbox did not select the lab model: $(cat "$work/argv")"
grep -q -- '--model hosted/' "$work/argv" && fail "a local sandbox selected a hosted model"

# 1b. An unclassified sandbox is local.
setup_project
JOCZBOX_INFERENCE= run_task ok
grep -q -- '--model lab/' "$work/argv" || fail "an unclassified sandbox must be local: $(cat "$work/argv")"

# 1c. TASK_MODEL still overrides the class.
setup_project
JOCZBOX_INFERENCE=local TASK_MODEL=hosted/override-model run_task ok
grep -q -- '--model hosted/override-model' "$work/argv" || fail "TASK_MODEL did not override: $(cat "$work/argv")"

# 1a. Tool state under .uf/ is never committed: the publish gate protects it.
setup_project
run_task ok
commit=$(jq -r '.commit' "$work/task/result.json")
[ -n "$commit" ] || fail "a run with tool state did not commit"
git -C "$work/src/forge.example.com/org/repo" ls-tree -r --name-only "$commit" | grep -q '^\.uf/' \
  && fail "the commit carried .uf/ tool state"
[ -f "$work/src/forge.example.com/org/repo/.uf/replicator/replicator.log" ] \
  || fail "the exclude must not delete the agent's tool state"
git -C "$work/src/forge.example.com/org/repo" ls-tree -r --name-only "$commit" | grep -q '^main.go$' \
  || fail "the commit dropped the agent's work"

# 1b. A restart must not repeat an attempt that already has a result.
runs=$(wc -l < "$work/count")
run_task ok
[ "$(wc -l < "$work/count")" = "$runs" ] || fail "the runner re-ran a completed attempt"

# 1c. A new attempt token does re-run, and the result is replaced.
printf '2\n' > "$work/task/attempt"
run_task ok
jq -e '.attempt==2' "$work/task/result.json" >/dev/null || fail "attempt 2 did not replace the result"
[ "$(wc -l < "$work/count")" -gt "$runs" ] || fail "a new attempt did not run the agent"

# 2. Missing change: refused before the agent runs.
setup_project add-x
rm -rf "$work/src/forge.example.com/org/repo/openspec/changes/add-x"
run_task ok
jq -e '.failureKind=="missing-change"' "$work/task/result.json" >/dev/null \
  || fail "expected missing-change: $(cat "$work/task/result.json")"

# 3. Unavailable model is classified.
setup_project
run_task model
jq -e '.failureKind=="model-unavailable" and .exitCode==1' "$work/task/result.json" >/dev/null \
  || fail "expected model-unavailable: $(cat "$work/task/result.json")"

# 3b. A token-shaped string is redacted before it reaches the result.
setup_project
run_task leak
jq -e '.outputTail|contains("[redacted]")' "$work/task/result.json" >/dev/null \
  || fail "expected a redacted tail: $(cat "$work/task/result.json")"
leaked="ghp_$(printf '%s' abcdefghijklmnopqrstuvwxyz0123456789)"
grep -q "$leaked" "$work/task/result.json" && fail "the token leaked into the result"

# 4. A timeout is reported as timedOut with no commit.
setup_project
run_task timeout
jq -e '.timedOut==true and .exitCode==124 and (.commit|length)==0' "$work/task/result.json" >/dev/null \
  || fail "expected a timeout result: $(cat "$work/task/result.json")"

# 5. No result when there is no payload at all.
rm -f "$work/task/payload.json" "$work/task/result.json"
run_task ok
[ ! -f "$work/task/result.json" ] || fail "a run without a payload must not write a result"

echo "k8s-task-run test: PASS (ok, restart-noop, new-attempt, missing-change, model-unavailable, redaction, timeout, no-payload)"

#!/usr/bin/env bash
# Test push.sh without a cluster: a bundle is pushed to a local bare repository
# and a stub curl answers the Forgejo API.
#
# Covers:
#   1. success: the branch is pushed and a PR URL is recorded
#   2. pull requests disabled: refused before any push, naming the setting
#   3. PR creation failure: the result carries the forge's status and message
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

src="$work/src"
mkdir -p "$src"
git -C "$src" init -q -b main
git -C "$src" config user.email test@example.com
git -C "$src" config user.name test
printf 'initial\n' > "$src/README.md"
git -C "$src" add .
git -C "$src" commit -qm initial
git -C "$src" checkout -q -b task/x
printf 'change\n' >> "$src/README.md"
git -C "$src" add .
git -C "$src" commit -qm change
git -C "$src" checkout -q main
git -C "$src" bundle create "$work/publish.bundle" task/x >/dev/null 2>&1

cat > "$work/publish.env" <<EOF
REPO=repo
BRANCH=task/x
BASE=main
OWNER=owner
ORG=org
FORGE_URL=$work/forge
FORGE_API_URL=https://forgejo.example/api/v1
WORKSPACE=test
FILES=1
EOF

mkdir -p "$work/bin"
cat > "$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
# Emit a body followed by the status code: push.sh calls curl with
# -w '\n%{http_code}' and splits the last line off as the status.
mode=${STUB_MODE:-ok}
args="$*"
is_post=0; case "$args" in *" -X POST"*) is_post=1;; esac
is_pulls=0; case "$args" in *"/pulls"*) is_pulls=1;; esac

# Repository preflight: no /pulls in the URL.
if [ "$is_pulls" -eq 0 ]; then
  if [ "$mode" = "no-pulls" ]; then
    printf '%s\n%s\n' '{"full_name":"owner/repo","has_pull_requests":false}' 200
  else
    printf '%s\n%s\n' '{"full_name":"owner/repo","has_pull_requests":true}' 200
  fi
  exit 0
fi

case "$mode" in
  existing-open)
    if [ "$is_post" -eq 1 ]; then
      printf '%s\n%s\n' '{"message":"must not create a second PR"}' 500
    else
      printf '%s\n%s\n' "[{\"number\":1,\"state\":\"open\",\"head\":{\"ref\":\"task/x\",\"sha\":\"${STUB_HEAD_SHA:-}\"},\"html_url\":\"https://forgejo.example/owner/repo/pulls/1\"}]" 200
    fi ;;
  pr-404)
    if [ "$is_post" -eq 1 ]; then
      printf '%s\n%s\n' '{"message":"The target couldn'"'"'t be found."}' 404
    else
      printf '%s\n%s\n' '[]' 200
    fi ;;
  closed-only)
    if [ "$is_post" -eq 1 ]; then
      printf '%s\n%s\n' '{"html_url":"https://forgejo.example/owner/repo/pulls/2"}' 201
    else
      printf '%s\n%s\n' '[]' 200
    fi ;;
  *)
    if [ "$is_post" -eq 1 ]; then
      printf '%s\n%s\n' '{"html_url":"https://forgejo.example/owner/repo/pulls/1"}' 201
    else
      printf '%s\n%s\n' '[]' 200
    fi ;;
esac
STUB
chmod +x "$work/bin/curl"

run_case() { # mode outfile
  local mode=$1 out=$2
  rm -rf "$work/forge"
  mkdir -p "$work/forge/owner"
  git clone -q --bare "$src" "$work/forge/owner/repo.git"
  # The fixture is cloned from $src, which already carries task/x. Remove it so
  # "was the branch pushed?" actually tests push.sh.
  git --git-dir "$work/forge/owner/repo.git" update-ref -d refs/heads/task/x
  STUB_MODE="$mode" STUB_HEAD_SHA="${STUB_HEAD_SHA:-}" env PATH="$work/bin:$PATH" \
    ENV_FILE="$work/publish.env" WORK_DIR="$work" \
    FORGEJO_TOKEN=placeholder-token \
    bash "$here/push.sh" >"$out" 2>"$work/err-$mode.log"
}

fail() { echo "FAIL: $*" >&2; exit 1; }
pushed() { git --git-dir "$work/forge/owner/repo.git" rev-parse --verify -q refs/heads/task/x >/dev/null; }

# 1. success
run_case ok "$work/ok.json"
jq -e '.schema=="joczbox.publish/v1" and .outcome=="succeeded" and .reason=="none" and (.prURL|length>0)' \
  "$work/ok.json" >/dev/null || fail "success case: $(cat "$work/ok.json")"
pushed || fail 'success case: the branch was not pushed'
if grep -q 'placeholder-token' "$work/ok.json"; then
  fail 'success case: the credential leaked into the result'
fi

# 2. pull requests disabled: refused, and nothing may be pushed
run_case no-pulls "$work/nopulls.json"
jq -e '.outcome=="refused" and .reason=="pull-requests-disabled" and (.message|contains("has_pull_requests"))' \
  "$work/nopulls.json" >/dev/null || fail "no-pulls case: $(cat "$work/nopulls.json")"
if pushed; then
  fail 'no-pulls case: the branch was pushed before the refusal'
fi

# 3. PR creation fails: the result must carry the forge status and message
run_case pr-404 "$work/pr404.json"
jq -e '.outcome=="failed" and .reason=="pr-create-failed"
       and (.message|contains("404")) and (.message|contains("target"))' \
  "$work/pr404.json" >/dev/null || fail "pr-404 case: $(cat "$work/pr404.json")"
pushed || fail 'pr-404 case: the branch should have been pushed before the PR attempt'

# 4. an open PR for this head tracks the same commit: succeed with it, push
#    nothing (a republish must not need a push)
task_sha=$(git -C "$src" rev-parse task/x)
STUB_HEAD_SHA=$task_sha run_case existing-open "$work/open.json"
jq -e '.outcome=="succeeded" and (.prURL|endswith("/pulls/1"))' \
  "$work/open.json" >/dev/null || fail "existing-open case: $(cat "$work/open.json")"
if pushed; then
  fail 'existing-open case: identical content must not be pushed again'
fi

# 6. an open PR tracks a different commit: refused before the push, naming the PR
STUB_HEAD_SHA=0123456789abcdef0123456789abcdef01234567 run_case existing-open "$work/diverged.json"
jq -e '.outcome=="refused" and .reason=="existing-pull-request"
       and (.message|contains("/pulls/1")) and (.message|contains("close it"))' \
  "$work/diverged.json" >/dev/null || fail "diverged case: $(cat "$work/diverged.json")"
if pushed; then
  fail 'diverged case: the branch must not be pushed over an open PR'
fi

# 5. a closed PR is not reused: a new one is created
run_case closed-only "$work/closed.json"
jq -e '.outcome=="succeeded" and (.prURL|endswith("/pulls/2"))' \
  "$work/closed.json" >/dev/null || fail "closed-only case: $(cat "$work/closed.json")"

echo 'push.sh test: PASS (ok, pull-requests-disabled, pr-create-failed, republish, closed-only, existing-pull-request)'

#!/usr/bin/env bash
# Push a pre-validated branch from inside the short-lived publish sandbox.
#
# The gate Job has already downloaded, sanitised and gated the repository and
# uploaded /sandbox/publish/publish.bundle plus publish.env. The sandbox has the
# joczbox-forgejo-push provider, so FORGEJO_TOKEN is a placeholder that the
# gateway substitutes at egress. This script never sees the real token.
#
# It always exits 0 and writes one joczbox.publish/v1 JSON object to stdout; the
# operator decides the outcome. A non-zero exit is reserved for a script bug or
# a missing bundle/environment.
set -uo pipefail

ENV_FILE=${ENV_FILE:-/sandbox/publish/publish.env}
WORK=${WORK_DIR:-/sandbox/publish}
: "${FORGEJO_TOKEN:?the provider did not inject FORGEJO_TOKEN}"

if [ ! -f "$ENV_FILE" ]; then
  jq -n --arg schema "joczbox.publish/v1" --arg reason "download-failed" \
    --arg message "publish environment is missing" --arg finishedAt "$(date -u +%FT%TZ)" \
    '{schema:$schema, repo:"", branch:"", base:"", outcome:"failed", reason:$reason,
      message:$message, prURL:"", commit:"", filesChanged:0, finishedAt:$finishedAt}'
  exit 0
fi
# shellcheck disable=SC1090
. "$ENV_FILE"

redact() {
  local text=$1
  text=${text//"$FORGEJO_TOKEN"/[redacted]}
  printf '%s' "$text"
}

res() { # outcome reason message prurl commit files
  local outcome=$1 reason=$2 message prurl=${4:-} commit=${5:-} files=${6:-0}
  message=$(redact "$3")
  jq -n --arg schema "joczbox.publish/v1" --arg repo "$REPO" --arg branch "$BRANCH" \
    --arg base "$BASE" --arg outcome "$outcome" --arg reason "$reason" \
    --arg message "$message" --arg prURL "$prurl" --arg commit "$commit" \
    --argjson filesChanged "${files:-0}" --arg finishedAt "$(date -u +%FT%TZ)" \
    '{schema:$schema, repo:$repo, branch:$branch, base:$base, outcome:$outcome,
      reason:$reason, message:$message, prURL:$prURL, commit:$commit,
      filesChanged:$filesChanged, finishedAt:$finishedAt}'
  exit 0
}

repo="$WORK/repo"
rm -rf "$repo"
if ! git clone -q "$WORK/publish.bundle" "$repo" 2>"$WORK/clone.log"; then
  res failed download-failed "could not clone the validated bundle"
fi
cd "$repo" || res failed download-failed "could not enter the validated checkout"
# A bundle clone exposes the branch as refs/remotes/origin/<branch>; the
# bundle HEAD may point at a branch that is not included, so check out the
# explicit ref rather than the unborn default.
if ! git checkout -q -B "$BRANCH" "refs/remotes/origin/$BRANCH" 2>"$WORK/checkout.log"; then
  if ! git checkout -q -B "$BRANCH" "refs/heads/$BRANCH" 2>>"$WORK/checkout.log"; then
    res failed not-ahead "the bundle does not contain branch $BRANCH"
  fi
fi
commit=$(git rev-parse HEAD 2>/dev/null || echo "")

remote="$FORGE_URL/$OWNER/$REPO.git"
helper='!f() { echo username=forgejo; echo "password=$FORGEJO_TOKEN"; }; f'
if ! git -c credential.helper="$helper" push "$remote" "$BRANCH:$BRANCH" >"$WORK/push.log" 2>&1; then
  res failed push-rejected "the forge rejected the branch"
fi

api_config="$WORK/curl.conf"
umask 077
printf 'header = "Authorization: token %s"\n' "$FORGEJO_TOKEN" > "$api_config"
umask 022
body=$(jq -n --arg title "Publish $REPO:$BRANCH" --arg head "$BRANCH" --arg base "$BASE" \
  --arg body "Published from workspace ${WORKSPACE:-unknown} at $commit" \
  '{title:$title, head:$head, base:$base, body:$body}')
response=$(curl -sS -K "$api_config" -H 'Content-Type: application/json' \
  -X POST "$FORGE_API_URL/repos/$OWNER/$REPO/pulls" -d "$body" 2>/dev/null || true)
pr_url=$(jq -r '.html_url // empty' <<<"$response" 2>/dev/null || true)
if [ -z "$pr_url" ]; then
  response=$(curl -sS -K "$api_config" \
    "$FORGE_API_URL/repos/$OWNER/$REPO/pulls?state=all&limit=50" 2>/dev/null || true)
  pr_url=$(jq -r --arg head "$BRANCH" \
    '.[]? | select(.head.ref == $head) | .html_url' <<<"$response" 2>/dev/null | head -n1)
fi
rm -f "$api_config"
if [ -z "$pr_url" ]; then
  res failed pr-create-failed "the branch was pushed but no pull request could be created"
fi

res succeeded none "" "$pr_url" "$commit" "${FILES:-0}"

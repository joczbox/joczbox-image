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

api_config="$WORK/curl.conf"
umask 077
printf 'header = "Authorization: token %s"\n' "$FORGEJO_TOKEN" > "$api_config"
umask 022
trap 'rm -f "$api_config"' EXIT

# api calls the forge API and captures both the status and the body, so a
# refusal is reported with the forge's own explanation instead of a generic
# message. A discarded response turned a 404 into "no pull request could be
# created" during the first live run.
api() { # method url [json-body]
  local method=$1 url=$2 data=${3:-} out
  if [ -n "$data" ]; then
    out=$(curl -sS -K "$api_config" -H 'Content-Type: application/json' \
      -X "$method" "$url" -d "$data" -w $'\n%{http_code}' 2>"$WORK/api.err" || true)
  else
    out=$(curl -sS -K "$api_config" -X "$method" "$url" \
      -w $'\n%{http_code}' 2>"$WORK/api.err" || true)
  fi
  API_STATUS=$(printf '%s' "$out" | tail -n1)
  API_BODY=$(printf '%s' "$out" | sed '$d')
}

excerpt() { printf '%s' "${1:-}" | tr '\n' ' ' | cut -c1-200; }

# Refuse before pushing when the repository cannot accept pull requests at all.
# A repository converted from a mirror keeps has_pull_requests=false and the
# pulls endpoint answers 404: that is a repository setting, not a permission
# problem, and it must not cost a push to discover.
api GET "$FORGE_API_URL/repos/$OWNER/$REPO"
if [ "$API_STATUS" != "200" ]; then
  res failed preflight-failed \
    "could not read $OWNER/$REPO from the forge: HTTP ${API_STATUS:-no response} $(excerpt "$API_BODY")"
fi
# Note: jq's // operator treats false as empty, so `.has_pull_requests // true`
# would return true for a disabled repository. Read the field directly; a
# missing field yields "null" and does not refuse.
if [ "$(jq -r '.has_pull_requests' <<<"$API_BODY" 2>/dev/null)" = "false" ]; then
  res refused pull-requests-disabled \
    "$OWNER/$REPO has pull requests disabled (has_pull_requests=false); enable pull requests in the repository settings, then retry"
fi

# A branch that an open pull request already tracks is not pushed again. A new
# run of the same change produces a different commit, so the push would be
# rejected as non-fast-forward (this script never force-pushes) or, worse, the
# PR would silently show unrelated history. Identical content is a republish and
# succeeds with the existing PR; anything else is refused before the push and
# names the PR, so a human decides whether to close it.
api GET "$FORGE_API_URL/repos/$OWNER/$REPO/pulls?state=open&limit=50"
open_status=$API_STATUS
open_body=$API_BODY
if [ "$open_status" != "200" ]; then
  res failed preflight-failed \
    "could not list open pull requests: HTTP ${open_status:-no response} $(excerpt "$open_body")"
fi
open_url=$(jq -r --arg head "$BRANCH" \
  '.[]? | select(.head.ref == $head) | .html_url' <<<"$open_body" 2>/dev/null | head -n1)
open_sha=$(jq -r --arg head "$BRANCH" \
  '.[]? | select(.head.ref == $head) | .head.sha' <<<"$open_body" 2>/dev/null | head -n1)
if [ -n "$open_url" ]; then
  if [ -n "$commit" ] && [ "$open_sha" = "$commit" ]; then
    # The same commit is already published: report the PR, push nothing.
    res succeeded none "" "$open_url" "$commit" "${FILES:-0}"
  fi
  res refused existing-pull-request \
    "$BRANCH already has an open pull request at $open_url (head ${open_sha:-unknown}); close it before publishing this change again"
fi

remote="$FORGE_URL/$OWNER/$REPO.git"
helper='!f() { echo username=forgejo; echo "password=$FORGEJO_TOKEN"; }; f'
if ! git -c credential.helper="$helper" push "$remote" "$BRANCH:$BRANCH" >"$WORK/push.log" 2>&1; then
  res failed push-rejected \
    "the forge rejected the branch: $(excerpt "$(tail -n 3 "$WORK/push.log" 2>/dev/null)")"
fi

# Reuse an open pull request for this head: a retry must not create a second
# one. A closed PR is deliberately not reused — closing it was a decision.
api GET "$FORGE_API_URL/repos/$OWNER/$REPO/pulls?state=open&limit=50"
pr_status=$API_STATUS
pr_body=$API_BODY
pr_url=$(jq -r --arg head "$BRANCH" \
  '.[]? | select(.head.ref == $head) | .html_url' <<<"$API_BODY" 2>/dev/null | head -n1)

if [ -z "$pr_url" ]; then
  body=$(jq -n --arg title "Publish $REPO:$BRANCH" --arg head "$BRANCH" --arg base "$BASE" \
    --arg body "Published from workspace ${WORKSPACE:-unknown} at $commit" \
    '{title:$title, head:$head, base:$base, body:$body}')
  api POST "$FORGE_API_URL/repos/$OWNER/$REPO/pulls" "$body"
  pr_status=$API_STATUS
  pr_body=$API_BODY
  pr_url=$(jq -r '.html_url // empty' <<<"$API_BODY" 2>/dev/null || true)
fi
if [ -z "$pr_url" ]; then
  # Last resort: the forge may have created it in a race.
  api GET "$FORGE_API_URL/repos/$OWNER/$REPO/pulls?state=all&limit=50"
  pr_url=$(jq -r --arg head "$BRANCH" \
    '.[]? | select(.head.ref == $head) | .html_url' <<<"$API_BODY" 2>/dev/null | head -n1)
fi
if [ -z "$pr_url" ]; then
  res failed pr-create-failed \
    "the branch was pushed but no pull request could be created: HTTP ${pr_status:-no response} $(excerpt "$pr_body")"
fi

res succeeded none "" "$pr_url" "$commit" "${FILES:-0}"

#!/usr/bin/env bash
# Publish one validated task branch from a workspace to the in-cluster Forgejo.
#
# Runs in the host-side publish Job, never inside the workspace. It downloads
# the repository through the gateway, makes it safe to read, runs the gates,
# pushes the branch and opens a pull request through the Forgejo API.
#
# Environment:
#   REPO, BRANCH, BASE, ORG, OWNER, SANDBOX, WORKSPACE   identity (required)
#   GATEWAY_NAME, GATEWAY_ENDPOINT                      gateway (required)
#   FORGE_URL, FORGE_API_URL                            Forgejo bases
#   PUSH_TOKEN                                          write credential (Secret)
#   OIDC_*                                              operator client credentials
#   RESULT_PATH                                         /workspace/publish-result.json
#   SRC_ROOT                                            /sandbox/src
#   ALLOWED_PATHS                                       optional space-separated allow list
#
# The token and the OIDC secret are never printed and are redacted from every
# sink the Job writes (logs, result file, termination message).
set -uo pipefail

: "${REPO:?REPO is required}"
: "${BRANCH:?BRANCH is required}"
: "${BASE:?BASE is required}"
: "${ORG:?ORG is required}"
: "${SANDBOX:?SANDBOX is required}"
: "${WORKSPACE:?WORKSPACE is required}"
: "${GATEWAY_NAME:?GATEWAY_NAME is required}"
: "${GATEWAY_ENDPOINT:?GATEWAY_ENDPOINT is required}"
: "${RESULT_PATH:?RESULT_PATH is required}"
PUSH_SANDBOX=${PUSH_SANDBOX:-}
if [ -z "$PUSH_SANDBOX" ]; then
  : "${PUSH_TOKEN:?PUSH_TOKEN is required when PUSH_SANDBOX is not set}"
fi

SRC_ROOT=${SRC_ROOT:-/sandbox/src}
FORGE_URL=${FORGE_URL:-https://forgejo.example.com}
FORGE_API_URL=${FORGE_API_URL:-https://forgejo.example.com/api/v1}
OWNER=${OWNER:-$(basename "$ORG")}
ALLOWED_PATHS=${ALLOWED_PATHS:-}
WORK=${WORK_DIR:-/workspace}
# The workspace image sets HOME/XDG_CONFIG_HOME to /sandbox/home, which is not
# writable in the Job pod and would hide the CLI identity we write below.
export HOME=${HOME_DIR:-/tmp/home}
export XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$HOME/.cache" \
  XDG_DATA_HOME="$HOME/.local/share" XDG_STATE_HOME="$HOME/.local/state"
export OPENSHELL_GATEWAY="$GATEWAY_NAME"
mkdir -p "$HOME" "$WORK" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME"
export GIT_TERMINAL_PROMPT=0 GIT_NO_REPLACE_OBJECTS=1

# redact removes the credentials from any string before it is written anywhere.
redact() {
  local text=$1
  if [ -n "${PUSH_TOKEN:-}" ]; then
    text=${text//"$PUSH_TOKEN"/[redacted]}
  fi
  if [ -n "${OIDC_CLIENT_SECRET:-}" ]; then
    text=${text//"$OIDC_CLIENT_SECRET"/[redacted]}
  fi
  printf '%s' "$text"
}

finish() { # outcome reason message prurl commit files
  local outcome=$1 reason=$2 message prurl=$4 commit=$5 files=${6:-0}
  message=$(redact "$3")
  jq -n --arg schema "joczbox.publish/v1" --arg repo "$REPO" --arg branch "$BRANCH" \
    --arg base "$BASE" --arg outcome "$outcome" --arg reason "$reason" \
    --arg message "$message" --arg prURL "$prurl" --arg commit "$commit" \
    --argjson filesChanged "${files:-0}" --arg finishedAt "$(date -u +%FT%TZ)" \
    '{schema:$schema, repo:$repo, branch:$branch, base:$base, outcome:$outcome,
      reason:$reason, message:$message, prURL:$prURL, commit:$commit,
      filesChanged:$filesChanged, finishedAt:$finishedAt}' > "$RESULT_PATH"
  # The operator reads the terminated container's message; the file is for
  # debugging. Never fall back to logs for a result carrying a secret.
  cp "$RESULT_PATH" /dev/termination-log 2>/dev/null || true
  cat "$RESULT_PATH"
  case "$outcome" in
    succeeded|prepared) exit 0 ;;
    *) exit 1 ;;
  esac
}

refuse() { finish refused "$1" "$2" "" "" 0; }

echo "publish: repo=$REPO branch=$BRANCH base=$BASE owner=$OWNER sandbox=$SANDBOX"

# --- gateway CLI identity -----------------------------------------------------
# The CLI needs a gateway metadata record and a token bundle. Both are derived
# from the operator OIDC Secret; nothing is written to the workspace.
write_cli_identity() {
  local endpoint dir token_response access expires token_endpoint
  [ -n "${OIDC_CLIENT_ID:-}" ] || return 0
  endpoint=$(printf '%s' "$GATEWAY_ENDPOINT" | sed -e 's#^grpcs://#https://#' -e 's#^grpc://#http://#' -e 's#:443$##')
  dir="$HOME/.config/openshell/gateways/$GATEWAY_NAME"
  mkdir -p "$dir"
  chmod 700 "$HOME/.config" "$HOME/.config/openshell" "$HOME/.config/openshell/gateways" "$dir" 2>/dev/null || true

  jq -n --arg name "$GATEWAY_NAME" --arg ep "$endpoint" \
    --arg iss "${OIDC_ISSUER:-}" --arg cid "${OIDC_CLIENT_ID:-}" \
    '{name:$name, gateway_endpoint:$ep, is_remote:true, gateway_port:0,
      auth_mode:"oidc", oidc_issuer:$iss, oidc_client_id:$cid}' > "$dir/metadata.json"

  token_endpoint=${OIDC_TOKEN_ENDPOINT:-}
  if [ -z "$token_endpoint" ]; then
    token_endpoint="${OIDC_ISSUER%/}/protocol/openid-connect/token"
  fi
  token_response=$(curl -sS -X POST "$token_endpoint" \
    -d grant_type=client_credentials -d client_id="$OIDC_CLIENT_ID" \
    -d client_secret="$OIDC_CLIENT_SECRET" -d "audience=${OIDC_AUDIENCE:-}") || return 1
  access=$(jq -r '.access_token // empty' <<<"$token_response")
  expires=$(jq -r '.expires_in // 300' <<<"$token_response")
  [ -n "$access" ] || return 1
  jq -n --arg t "$access" --arg iss "${OIDC_ISSUER:-}" --arg cid "${OIDC_CLIENT_ID:-}" \
    --argjson exp "$(( $(date +%s) + expires ))" \
    '{access_token:$t, refresh_token:"", expires_at:$exp, issuer:$iss, client_id:$cid}' \
    > "$dir/oidc_token.json"
  chmod 600 "$dir/metadata.json" "$dir/oidc_token.json"
}
if ! write_cli_identity; then
  refuse download-failed "could not mint a gateway token from the operator credential"
fi

# --- download ----------------------------------------------------------------
src="$SRC_ROOT/$ORG/$REPO"
download="$WORK/download"
rm -rf "$download"
mkdir -p "$download"
if ! openshell -g "$GATEWAY_NAME" sandbox download "$SANDBOX" "$src" "$download" >/dev/null 2>&1; then
  refuse download-failed "could not download $src from sandbox $SANDBOX"
fi
repo="$download/$(basename "$src")"
if [ ! -d "$repo/.git" ]; then
  repo="$download"
fi
if [ ! -d "$repo/.git" ]; then
  refuse download-failed "the download did not contain a git repository"
fi

# --- sanitise ----------------------------------------------------------------
git -C "$repo" config core.commitGraph false || true
git -C "$repo" config core.useReplaceRefs false || true
git -C "$repo" config gc.auto 0 || true
rm -rf "$repo/.git/hooks"
mkdir -p "$repo/.git/hooks"
rm -f "$repo/.git/info/grafts" "$repo/.git/objects/info/alternates"
while IFS= read -r ref; do
  [ -n "$ref" ] && git -C "$repo" update-ref -d "$ref" || true
done < <(git -C "$repo" for-each-ref --format='%(refname)' refs/replace 2>/dev/null)

while IFS= read -r link; do
  [ -z "$link" ] && continue
  target=$(readlink "$link")
  case "$target" in
    /*) refuse sanitise-failed "absolute symlink in the download" ;;
  esac
  resolved=$(realpath -m "$(dirname "$link")/$target")
  case "$resolved" in
    "$repo"|"$repo"/*) ;;
    *) refuse sanitise-failed "symlink escapes the repository" ;;
  esac
done < <(find "$repo" -path "$repo/.git" -prune -o -type l -print)

# --- gates -------------------------------------------------------------------
if [ "$BASE" = "$BRANCH" ]; then
  refuse default-branch "branch $BRANCH is the repository default"
fi
ahead=$(git -C "$repo" rev-list --count "$BASE..$BRANCH" 2>/dev/null || echo 0)
if [ "${ahead:-0}" -le 0 ]; then
  refuse not-ahead "branch $BRANCH has no commits ahead of $BASE"
fi
commit=$(git -C "$repo" rev-parse "$BRANCH")
changed=$(git -C "$repo" diff --name-only "$BASE...$BRANCH" 2>/dev/null || true)
files=$(printf '%s\n' "$changed" | sed '/^$/d' | wc -l | tr -d ' ')

denied='^(\.github/|CODEOWNERS$|\.opencode/|\.uf/)'
while IFS= read -r file; do
  [ -z "$file" ] && continue
  if printf '%s' "$file" | grep -Eq "$denied"; then
    refuse path-denied "changed path $file is protected"
  fi
  if [ -n "$ALLOWED_PATHS" ]; then
    permitted=0
    for prefix in $ALLOWED_PATHS; do
      case "$file" in
        "$prefix"|"$prefix"/*) permitted=1 ;;
      esac
    done
    [ "$permitted" -eq 1 ] || refuse path-denied "changed path $file is outside the allow list"
  fi
done <<<"$changed"

# A distinctive credential shape in the added history or the final tree.
patterns='BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY|AKIA[0-9A-Z]{16}|ghp_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{20,}|(forgejo|gitea)_token[[:space:]]*[:=]|(api[_-]?key|secret|token|password)[[:space:]]*[:=][[:space:]]*["'"'"'][A-Za-z0-9/+_-]{16,}["'"'"']'
if git -C "$repo" grep -q -I -E "$patterns" "$BRANCH" -- . 2>/dev/null; then
  refuse secret-detected "a credential shape was found in the final tree"
fi
if git -C "$repo" log -p --no-color "$BASE..$BRANCH" 2>/dev/null |
  grep -E '^\+' | grep -q -E "$patterns"; then
  refuse secret-in-history "a credential shape was found in the branch history"
fi

if [ -f "$repo/.pre-commit-config.yaml" ] && command -v pre-commit >/dev/null 2>&1; then
  # shellcheck disable=SC2086
  if ! (cd "$repo" && pre-commit run --files $changed) >"$WORK/pre-commit.log" 2>&1; then
    tail -c 300 "$WORK/pre-commit.log" >&2 || true
    refuse pre-commit-failed "pre-commit failed"
  fi
fi

# --- provider sandbox: prepare a validated bundle ----------------------------
if [ -n "$PUSH_SANDBOX" ]; then
  bundle="$WORK/publish.bundle"
  envfile="$WORK/publish.env"
  if ! git -C "$repo" bundle create "$bundle" "$BRANCH" >/dev/null 2>&1; then
    refuse sanitise-failed "could not create a git bundle for $BRANCH"
  fi
  cat > "$envfile" <<EOF
REPO=$REPO
BRANCH=$BRANCH
BASE=$BASE
OWNER=$OWNER
ORG=$ORG
FORGE_URL=$FORGE_URL
FORGE_API_URL=$FORGE_API_URL
WORKSPACE=$WORKSPACE
FILES=$files
EOF
  if ! openshell -g "$GATEWAY_NAME" sandbox exec "$PUSH_SANDBOX" -- mkdir -p /sandbox/publish >/dev/null 2>&1; then
    refuse download-failed "could not prepare /sandbox/publish in $PUSH_SANDBOX"
  fi
  if ! openshell -g "$GATEWAY_NAME" sandbox upload "$PUSH_SANDBOX" "$bundle" /sandbox/publish/publish.bundle >/dev/null 2>&1; then
    refuse download-failed "could not upload the bundle to $PUSH_SANDBOX"
  fi
  if ! openshell -g "$GATEWAY_NAME" sandbox upload "$PUSH_SANDBOX" "$envfile" /sandbox/publish/publish.env >/dev/null 2>&1; then
    refuse download-failed "could not upload the publish environment to $PUSH_SANDBOX"
  fi
  echo "publish: uploaded the validated bundle to $PUSH_SANDBOX"
  finish prepared prepared "validated bundle uploaded to $PUSH_SANDBOX" "" "$commit" "$files"
fi

# --- push --------------------------------------------------------------------
remote="$FORGE_URL/$OWNER/$REPO.git"
helper='!f() { echo username=forgejo; echo "password=$PUSH_TOKEN"; }; f'
if ! git -C "$repo" -c credential.helper="$helper" push "$remote" "$BRANCH:$BRANCH" >"$WORK/push.log" 2>&1; then
  tail -c 300 "$WORK/push.log" >&2 || true
  refuse push-rejected "the forge rejected the branch"
fi

# --- pull request ------------------------------------------------------------
# The header lives in a mode-600 curl config, never in argv.
api_config="$WORK/curl.conf"
umask 077
printf 'header = "Authorization: token %s"\n' "$PUSH_TOKEN" > "$api_config"
umask 022

body=$(jq -n --arg title "Publish $REPO:$BRANCH" \
  --arg head "$BRANCH" --arg base "$BASE" \
  --arg body "Published from workspace $WORKSPACE at $commit" \
  '{title:$title, head:$head, base:$base, body:$body}')
response=$(curl -sS -K "$api_config" -H 'Content-Type: application/json' \
  -X POST "$FORGE_API_URL/repos/$OWNER/$REPO/pulls" -d "$body" 2>/dev/null || true)
pr_url=$(jq -r '.html_url // empty' <<<"$response" 2>/dev/null || true)

if [ -z "$pr_url" ]; then
  # An existing PR is success: find it by head ref.
  response=$(curl -sS -K "$api_config" \
    "$FORGE_API_URL/repos/$OWNER/$REPO/pulls?state=all&limit=50" 2>/dev/null || true)
  pr_url=$(jq -r --arg head "$BRANCH" \
    '.[]? | select(.head.ref == $head) | .html_url' <<<"$response" 2>/dev/null | head -n1)
fi
rm -f "$api_config"

if [ -z "$pr_url" ]; then
  refuse pr-create-failed "the branch was pushed but no pull request could be created"
fi

echo "publish: pushed $(printf '%s' "$commit" | cut -c1-8) and opened $pr_url"
finish succeeded none "" "$pr_url" "$commit" "$files"

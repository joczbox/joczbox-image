#!/usr/bin/env bash
# Test publish.sh without a cluster: a stub `openshell` copies a prepared
# repository into the Job workspace, a local bare repository is the forge, and a
# stub `curl` answers the PR API. The test asserts every refusal reason, the
# successful push and that the token never reaches a sink.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# A source repository with main and a task branch that changes internal/foo.go.
src="$work/source"
mkdir -p "$src/internal"
git -C "$src" init -q -b main
git -C "$src" config user.email test@example.com
git -C "$src" config user.name test
printf 'package foo\n' > "$src/internal/foo.go"
git -C "$src" add .
git -C "$src" commit -qm initial
git -C "$src" checkout -q -b task/x
printf 'package foo\n\n// change\n' > "$src/internal/foo.go"
git -C "$src" add .
git -C "$src" commit -qm change
git -C "$src" checkout -q main

# The forge is a local bare repository named after the owner/repo path.
forge="$work/forge"
mkdir -p "$forge/acme"
git clone -q --bare "$src" "$forge/acme/repo-a.git"

# Stub gateway: `sandbox download` copies TEST_SOURCE_REPO into the destination.
mkdir -p "$work/bin"
cat > "$work/bin/openshell" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
while [ "${1:-}" != "sandbox" ]; do shift; done
shift
case "${1:-}" in
  download)
    src=$3
    dest=$4
    mkdir -p "$dest/$(basename "$src")"
    cp -a "$TEST_SOURCE_REPO/." "$dest/$(basename "$src")/"
    ;;
  upload)
    local_path=$3
    dest=$4
    mkdir -p "$(dirname "$TEST_UPLOAD_ROOT$dest")"
    cp -a "$local_path" "$TEST_UPLOAD_ROOT$dest"
    ;;
  exec) : ;;
  *) echo "unexpected openshell command: $*" >&2; exit 9 ;;
esac
STUB
chmod +x "$work/bin/openshell"

# Stub PR API.
cat > "$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' '{"html_url":"https://forgejo.example/acme/repo-a/pulls/1"}'
STUB
chmod +x "$work/bin/curl"

run_publish() { # name base branch source token [extra env assignments...]
  local name=$1 base=$2 branch=$3 source=$4 token=$5
  shift 5
  local dir="$work/$name"
  mkdir -p "$dir"
  set +e
  env PATH="$work/bin:$PATH" \
    TEST_SOURCE_REPO="$source" \
    REPO=repo-a BRANCH="$branch" BASE="$base" ORG=github.com/acme OWNER=acme \
    SANDBOX=acme WORKSPACE=acme GATEWAY_NAME=okd \
    GATEWAY_ENDPOINT=grpcs://gateway.example:443 \
    FORGE_URL="$forge" FORGE_API_URL=https://forgejo.example/api/v1 \
    PUSH_TOKEN="$token" RESULT_PATH="$dir/result.json" WORK_DIR="$dir/job" \
    HOME_DIR="$dir/home" "$@" \
    bash "$here/publish.sh" >"$dir/out.log" 2>&1
  echo $? > "$dir/exit"
  set -e
}

# 1. A valid branch pushes and opens a PR.
run_publish success main task/x "$src" sentinel-token-value
if [ "$(cat "$work/success/exit")" -ne 0 ]; then
  echo "valid publish failed:" >&2; cat "$work/success/out.log" >&2; exit 1
fi
jq -e '.outcome == "succeeded" and .reason == "none" and (.prURL|length > 0)' \
  "$work/success/result.json" >/dev/null
if ! git --git-dir "$forge/acme/repo-a.git" rev-parse --verify -q refs/heads/task/x >/dev/null; then
  echo "the branch was not pushed" >&2; exit 1
fi
if grep -R -q 'sentinel-token-value' "$work/success"; then
  echo "the token leaked into a sink" >&2; exit 1
fi

# 2. The default branch is refused before any push.
run_publish default main main "$src" token
[ "$(cat "$work/default/exit")" -ne 0 ]
jq -e '.outcome == "refused" and .reason == "default-branch"' "$work/default/result.json" >/dev/null

# 3. A protected path is refused.
protected="$work/protected"
cp -a "$src" "$protected"
git -C "$protected" checkout -q -b task/protected
mkdir -p "$protected/.github/workflows"
printf 'name: ci\n' > "$protected/.github/workflows/ci.yml"
git -C "$protected" add .
git -C "$protected" commit -qm workflow
run_publish path main task/protected "$protected" token
[ "$(cat "$work/path/exit")" -ne 0 ]
jq -e '.outcome == "refused" and .reason == "path-denied"' "$work/path/result.json" >/dev/null

# 4. A secret committed and then removed is refused as secret-in-history.
secret="$work/secret"
cp -a "$src" "$secret"
git -C "$secret" checkout -q -b task/secret
printf 'token = "ghp_%s"\n' "$(printf 'a%.0s' $(seq 1 36))" > "$secret/config.txt"
git -C "$secret" add .
git -C "$secret" commit -qm add-secret
printf 'clean\n' > "$secret/config.txt"
git -C "$secret" add .
git -C "$secret" commit -qm remove-secret
run_publish history main task/secret "$secret" token
[ "$(cat "$work/history/exit")" -ne 0 ]
jq -e '.outcome == "refused" and .reason == "secret-in-history"' "$work/history/result.json" >/dev/null

# 5. Provider mode prepares a bundle for the push sandbox and exits 0.
run_publish prepared main task/x "$src" token \
  PUSH_SANDBOX=pub-test TEST_UPLOAD_ROOT="$work/prepared/upload"
[ "$(cat "$work/prepared/exit")" -eq 0 ]
jq -e '.outcome == "prepared" and .reason == "prepared" and .prURL == "" and (.commit|length > 0)' \
  "$work/prepared/result.json" >/dev/null
[ -f "$work/prepared/upload/sandbox/publish/publish.bundle" ]
[ -f "$work/prepared/upload/sandbox/publish/publish.env" ]

echo "publish.sh test: PASS"

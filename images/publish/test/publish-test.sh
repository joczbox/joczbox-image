#!/usr/bin/env bash
# Test publish.sh without a cluster: a stub `openshell` copies a prepared
# repository into the Job workspace and captures the bundle upload. The script
# must refuse unsafe branches and prepare a validated bundle for the provider
# sandbox. push.sh has its own test.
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

# Stub gateway: download copies TEST_SOURCE_REPO into the destination; upload
# records the file; exec is a no-op.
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
    shift
    [ "${1:-}" = "--no-git-ignore" ] && shift
    local_path=$2
    dest=$3
    mkdir -p "$(dirname "$TEST_UPLOAD_ROOT$dest")"
    cp -a "$local_path" "$TEST_UPLOAD_ROOT$dest"
    ;;
  exec) : ;;
  *) echo "unexpected openshell command: $*" >&2; exit 9 ;;
esac
STUB
chmod +x "$work/bin/openshell"

run_publish() { # name base branch source [extra env assignments...]
  local name=$1 base=$2 branch=$3 source=$4
  shift 4
  local dir="$work/$name"
  mkdir -p "$dir"
  set +e
  env PATH="$work/bin:$PATH" \
    TEST_SOURCE_REPO="$source" TEST_UPLOAD_ROOT="$dir/upload" \
    REPO=repo-a BRANCH="$branch" BASE="$base" ORG=github.com/acme OWNER=acme \
    SANDBOX=acme WORKSPACE=acme GATEWAY_NAME=okd \
    GATEWAY_ENDPOINT=grpcs://gateway.example:443 \
    PUSH_SANDBOX=pub-test \
    FORGE_URL=https://forgejo.example FORGE_API_URL=https://forgejo.example/api/v1 \
    RESULT_PATH="$dir/result.json" WORK_DIR="$dir/job" \
    HOME_DIR="$dir/home" "$@" \
    bash "$here/publish.sh" >"$dir/out.log" 2>&1
  echo $? > "$dir/exit"
  set -e
}

# 1. A valid branch prepares a validated bundle and exits 0.
run_publish prepared main task/x "$src"
[ "$(cat "$work/prepared/exit")" -eq 0 ]
jq -e '.outcome == "prepared" and .reason == "prepared" and .prURL == "" and (.commit|length > 0)' \
  "$work/prepared/result.json" >/dev/null
[ -f "$work/prepared/upload/sandbox/publish/publish.bundle" ]
[ -f "$work/prepared/upload/sandbox/publish/publish.env" ]

# 2. The default branch is refused before any upload.
run_publish default main main "$src"
[ "$(cat "$work/default/exit")" -ne 0 ]
jq -e '.outcome == "refused" and .reason == "default-branch"' "$work/default/result.json" >/dev/null
[ ! -e "$work/default/upload/sandbox/publish/publish.bundle" ]

# 3. A protected path is refused.
protected="$work/protected"
cp -a "$src" "$protected"
git -C "$protected" checkout -q -b task/protected
mkdir -p "$protected/.github/workflows"
printf 'name: ci\n' > "$protected/.github/workflows/ci.yml"
git -C "$protected" add .
git -C "$protected" commit -qm workflow
run_publish path main task/protected "$protected"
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
run_publish history main task/secret "$secret"
[ "$(cat "$work/history/exit")" -ne 0 ]
jq -e '.outcome == "refused" and .reason == "secret-in-history"' "$work/history/result.json" >/dev/null

echo "publish.sh test: PASS"

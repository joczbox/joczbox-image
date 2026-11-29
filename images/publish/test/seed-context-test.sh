#!/usr/bin/env bash
# Test seed.sh without a cluster: a stub `openshell` materialises uploads into a
# temporary directory, so the test asserts the repository tree, the org layout,
# the staged context and the result JSON.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# A source repository with a docs/spec.md for the context staging.
mkdir -p "$work/src/repo-a/docs"
git -C "$work/src/repo-a" init -q -b main
printf 'the spec\n' > "$work/src/repo-a/docs/spec.md"
git -C "$work/src/repo-a" add .
git -C "$work/src/repo-a" -c user.email=test@example.com -c user.name=test commit -qm init
mkdir -p "$work/remotes"
git clone -q --bare "$work/src/repo-a" "$work/remotes/repo-a.git"

# Stub the gateway CLI: upload copies into TEST_UPLOAD_ROOT + dest, exec is a
# no-op (oczjflow runs in the sandbox, not in this test).
mkdir -p "$work/bin" "$work/upload"
cat > "$work/bin/openshell" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
while [ "${1:-}" != "sandbox" ]; do shift; done
shift
case "${1:-}" in
  upload)
    shift
    [ "${1:-}" = "--no-git-ignore" ] && shift
    local_path=$2
    dest=$3
    if [ -d "$local_path" ]; then
      # The real CLI copies a directory into the destination, keeping its
      # basename (dest/<basename>).
      mkdir -p "$TEST_UPLOAD_ROOT$dest/$(basename "$local_path")"
      cp -a "$local_path/." "$TEST_UPLOAD_ROOT$dest/$(basename "$local_path")/"
    else
      mkdir -p "$(dirname "$TEST_UPLOAD_ROOT$dest")"
      cp -a "$local_path" "$TEST_UPLOAD_ROOT$dest"
    fi
    ;;
  exec) : ;;
  *) echo "unexpected openshell command: $*" >&2; exit 9 ;;
esac
STUB
chmod +x "$work/bin/openshell"

PATH="$work/bin:$PATH" \
TEST_UPLOAD_ROOT="$work/upload" \
ORG="github.com/acme" SANDBOX="acme" WORKSPACE="acme" \
GATEWAY_ENDPOINT="grpcs://gateway:443" \
REPO_BASE="file://$work/remotes" \
REPOS='[{"name":"repo-a","revision":"main","dest":"/sandbox/src/github.com/acme/repo-a"}]' \
CONTEXT_PATHS='["docs/spec.md"]' CONTEXT_REF='issue:42' \
RESULT_PATH="$work/result.json" WORK_DIR="$work/job" \
bash "$here/seed.sh" > "$work/seed.out" 2>&1 || {
  echo "seed.sh failed:" >&2
  cat "$work/seed.out" >&2
  exit 1
}

set -e
repo="$work/upload/sandbox/src/github.com/acme/repo-a"
[ -f "$repo/docs/spec.md" ] || { echo "repository tree not uploaded" >&2; exit 1; }
[ -f "$work/upload/sandbox/src/github.com/acme/opencode.json" ] || { echo "org opencode.json not uploaded" >&2; exit 1; }
grep -q '"directory": "/sandbox/worktrees/github.com/acme"' "$work/upload/sandbox/src/github.com/acme/opencode.json" ||
  { echo "worktree.directory missing" >&2; exit 1; }
context="$work/upload/sandbox/context/acme"
[ -f "$context/docs/spec.md" ] || { echo "context file not staged" >&2; exit 1; }
jq -e '.ref == "issue:42" and (.paths | index("docs/spec.md")) != null' "$context/task.json" >/dev/null ||
  { echo "task.json is not valid" >&2; cat "$context/task.json" >&2; exit 1; }
jq -e '.schema == "joczbox.seed/v1"' "$work/result.json" >/dev/null ||
  { echo "result schema is wrong" >&2; exit 1; }
jq -e '.repos[0].result == "Seeded" and .repos[0].defaultBranch == "main"' "$work/result.json" >/dev/null ||
  { echo "repo result is wrong" >&2; cat "$work/result.json" >&2; exit 1; }

echo "seed.sh test: PASS"

#!/usr/bin/env bash
# Test push.sh without a cluster: a bundle is pushed to a local bare repository
# and a stub curl answers the Forgejo PR API. It pins the bundle checkout (the
# clone exposes the branch as refs/remotes/origin/<branch>, not HEAD) and the
# result JSON.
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
mkdir -p "$work/forge/owner"
git clone -q --bare "$src" "$work/forge/owner/repo.git"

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
printf '%s\n' '{"html_url":"https://forgejo.example/owner/repo/pulls/1"}'
STUB
chmod +x "$work/bin/curl"

set +e
env PATH="$work/bin:$PATH" \
  ENV_FILE="$work/publish.env" WORK_DIR="$work" \
  FORGEJO_TOKEN=placeholder-token \
  bash "$here/push.sh" > "$work/result.json" 2>"$work/err.log"
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
  echo "push.sh exited $rc:" >&2; cat "$work/err.log" >&2; exit 1
fi
if ! jq -e '.schema == "joczbox.publish/v1" and .outcome == "succeeded" and .reason == "none" and (.prURL|length > 0)' \
  "$work/result.json" >/dev/null; then
  echo "unexpected result:" >&2; cat "$work/result.json" >&2; cat "$work/push.log" >&2 || true; exit 1
fi
if ! git --git-dir "$work/forge/owner/repo.git" rev-parse --verify -q refs/heads/task/x >/dev/null; then
  echo "the branch was not pushed" >&2; exit 1
fi
if grep -q 'placeholder-token' "$work/result.json"; then
  echo "the credential leaked into the result" >&2; exit 1
fi

echo "push.sh test: PASS"

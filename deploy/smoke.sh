#!/usr/bin/env bash
# Smoke-check a running OpenShell workspace and its org/OpenCode state.
#
# Usage: bash deploy/smoke.sh [sandbox] [host/org]
#   default sandbox: sandbox-1
#   default org:     github.com/joczbox
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SANDBOX="${1:-sandbox-1}"
ORG_REF="${2:-github.com/joczbox}"
SESSION="${ORG_REF/\//:}"
GATEWAY="$ROOT/deploy/phase2/gateway.sh"
FAIL=0

pass() { printf '  PASS  %s\n' "$*"; }
fail() { printf '  FAIL  %s\n' "$*"; FAIL=1; }
check_eq() { # label expected actual
  if [ "$2" = "$3" ]; then pass "$1 ($3)"; else fail "$1 (expected $2, got ${3:-<empty>})"; fi
}
check_contains() { # label needle haystack
  if printf '%s' "$3" | grep -Fq -- "$2"; then pass "$1"; else fail "$1 (missing '$2')"; fi
}

echo "== sandbox: $SANDBOX  org: $ORG_REF =="

phase="$(bash "$GATEWAY" sandbox get "$SANDBOX" 2>/dev/null | awk -F': ' '/Phase:/{print $2; exit}')"
check_eq "sandbox Ready" Ready "$phase"

services="$(bash "$GATEWAY" service list 2>/dev/null)"
web="$(awk -v s="$SANDBOX" '$1==s && $2=="web"{print $NF}' <<<"$services" | head -1)"
svc="$(awk -v s="$SANDBOX" '$1==s && $2=="svc"{print $NF}' <<<"$services" | head -1)"
if [ -n "$web" ]; then
  pass "web service exposed ($web)"
else
  pass "web service not exposed (service-only exposure is the default)"
fi
if [ -n "$svc" ]; then pass "svc service exposed ($svc)"; else fail "svc service exposed"; fi

if [ -n "$web" ]; then
  check_eq "web surface 200" 200 "$(curl -sk -o /dev/null -m 10 -w '%{http_code}' "$web" 2>/dev/null)"
fi
if [ -n "$svc" ]; then
  check_eq "svc anonymous 401" 401 "$(curl -sk -o /dev/null -m 10 -w '%{http_code}' "${svc%/}/api/info" 2>/dev/null)"
fi

inside() { bash "$GATEWAY" sandbox exec "$SANDBOX" -- sh -c "export HOME=/sandbox/home XDG_CONFIG_HOME=/sandbox/home/.config XDG_CACHE_HOME=/sandbox/home/.cache XDG_DATA_HOME=/sandbox/home/.local/share XDG_STATE_HOME=/sandbox/home/.local/state; export PATH=/sandbox/bin:\$PATH; $1" 2>/dev/null; }

mcp=""
for _ in $(seq 1 15); do
  mcp="$(inside 'opencode --print-logs mcp list 2>&1')"
  if printf '%s' "$mcp" | grep -Fq dewey && printf '%s' "$mcp" | grep -Fq replicator; then break; fi
  sleep 2
done
check_contains "MCP dewey connected" "dewey" "$mcp"
check_contains "MCP replicator connected" "replicator" "$mcp"

ncmd="$(inside 'ls $XDG_CONFIG_HOME/opencode/commands 2>/dev/null | wc -l')"
if [ "${ncmd:-0}" -ge 40 ] 2>/dev/null; then pass "commands installed ($ncmd)"; else fail "commands installed (got ${ncmd:-0})"; fi

orgdir="$(inside "[ -d /sandbox/src/$ORG_REF ] && echo yes")"
if [ "$orgdir" = "yes" ]; then
  projects="$(inside 'opencode api get /api/project 2>&1')"
  check_contains "org project registered" "/sandbox/src/$ORG_REF" "$projects"
  wtdirs="$(inside "ls /sandbox/worktrees/$ORG_REF 2>/dev/null")"
  check_contains "worktree present" "test" "$wtdirs"
else
  pass "org $ORG_REF not present (project/worktree skipped)"
fi

tags="$(inside 'curl -s -m 8 -o /dev/null -w "%{http_code}" http://10.0.0.20:11434/api/tags')"
check_eq "lab embeddings egress" 200 "$tags"

sessions="$(inside 'zellij list-sessions 2>&1')"
if printf '%s' "$sessions" | grep -Fq "$SESSION"; then
  check_contains "zellij session" "$SESSION" "$sessions"
  tabs="$(inside "zellij --session '$SESSION' action query-tab-names 2>&1")"
  check_contains "zellij organization tab" "organization" "$tabs"
else
  pass "zellij session $SESSION not present (skipped)"
fi

tools="$(inside 'command -v jq; command -v oczjflow; command -v rg')"
check_contains "jq present" "jq" "$tools"
check_contains "oczjflow present" "oczjflow" "$tools"
check_contains "ripgrep present" "rg" "$tools"

rgv="$(inside 'rg --version 2>&1 | head -n1')"
check_contains "ripgrep runs" "ripgrep" "$rgv"

df="$(inside 'df -h /sandbox | tail -1')"
echo "  INFO  workspace: $df"

if [ "$FAIL" -eq 0 ]; then echo "== RESULT: PASS =="; else echo "== RESULT: FAIL =="; fi
exit "$FAIL"

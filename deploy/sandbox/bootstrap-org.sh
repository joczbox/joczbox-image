#!/usr/bin/env bash
# Bootstrap the oczjflow workspace inside the sandbox.
#
# Creates /sandbox/src/<host>/<org> and /sandbox/worktrees/<host>/<org>, installs
# AGENTS.md, session-env.sh, and the org opencode.json (worktree.directory), and
# ensures the organization + per-repo tabs in the existing Zellij web session.
#
# Usage:
#   bash deploy/sandbox/bootstrap-org.sh github.com/joczbox [sandbox] [session]
#
# The Zellij session must already exist in the web UI (CLI-created sessions are
# not web-shareable in zellij 0.46). Rename the web session once if needed:
#   zellij --session <current> action rename-session github.com:joczbox
#
# Env: OCZJFLOW_SESSION selects the session name (default github.com:joczbox).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ORG_REF="${1:?usage: bootstrap-org.sh <host/org> [sandbox] [session]}"
SANDBOX="${2:-sandbox-1}"
SESSION="${3:-${OCZJFLOW_SESSION:-github.com:joczbox}}"
GATEWAY="$ROOT/deploy/phase2/gateway.sh"

bash "$GATEWAY" sandbox exec "$SANDBOX" -- sh -c "
  set -e
  export HOME=/sandbox/home
  export XDG_CONFIG_HOME=/sandbox/home/.config
  export XDG_CACHE_HOME=/sandbox/home/.cache
  export XDG_DATA_HOME=/sandbox/home/.local/share
  export XDG_STATE_HOME=/sandbox/home/.local/state
  export PATH=/sandbox/bin:\$PATH
  export OCZJFLOW_SRC_ROOT=/sandbox/src
  export OCZJFLOW_WORKTREE_ROOT=/sandbox/worktrees
  export OCZJFLOW_SESSION='$SESSION'
  mkdir -p /sandbox/src/$ORG_REF /sandbox/worktrees/$ORG_REF
  oczjflow init $ORG_REF
  oczjflow tabs $ORG_REF
  oczjflow status $ORG_REF
"

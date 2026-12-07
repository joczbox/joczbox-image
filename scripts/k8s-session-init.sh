#!/usr/bin/env bash
# Bootstrap the org-scoped OpenCode and zellij sessions after the seed.
#
# The seed uploads /sandbox/src/<host>/<org> and runs `oczjflow init`, which
# writes AGENTS.md last. This helper waits for that marker, creates the single
# OpenCode session at the org root (title = org basename), and starts a watcher
# that renames the web-created zellij session to <host>:<org> and applies the
# oczjflow tab layout.
set -uo pipefail

export HOME=/sandbox/home
export XDG_CONFIG_HOME=/sandbox/home/.config
export XDG_CACHE_HOME=/sandbox/home/.cache
export XDG_DATA_HOME=/sandbox/home/.local/share
export XDG_STATE_HOME=/sandbox/home/.local/state
export ZELLIJ_CONFIG_FILE=/sandbox/home/.config/zellij/config.kdl

LOG=/sandbox/session-init.log
log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" >>"$LOG"; }

# Two-sandbox mode: the work tree is in the linked devcontainer, not in the
# agent's /sandbox/src. Give a real seed a short head start, then write the
# zellij marker and skip the agent org session.
if [ -n "${JOCZBOX_DEVCONTAINER:-}" ]; then
  for _ in $(seq 1 10); do
    for candidate in /sandbox/src/*/*/AGENTS.md; do
      [ -f "$candidate" ] && break 2
    done
    sleep 1
  done
  if ! ls /sandbox/src/*/*/AGENTS.md >/dev/null 2>&1; then
    session="$JOCZBOX_DEVCONTAINER"
    mkdir -p "$HOME/.config"
    printf '%s\n' "$session" > "$HOME/.config/oczjflow-session"
    chmod 0644 "$HOME/.config/oczjflow-session"
    log "two-sandbox mode: linked devcontainer=$session; no agent org root, wrote zellij session name=$session"
    exit 0
  fi
  log "two-sandbox mode: seeded org root present; continuing normal session init"
fi

# AGENTS.md is written by oczjflow init at the end of the seed. Wait for it so
# the OpenCode session loads the org workflow and the repo tree is present.
org_root=""
for _ in $(seq 1 900); do
  for candidate in /sandbox/src/*/*/AGENTS.md; do
    [ -f "$candidate" ] || continue
    org_root=$(dirname "$candidate")
    break 2
  done
  sleep 1
done
if [ -z "$org_root" ]; then
  log "no seeded org root with AGENTS.md after 15m; skipping session init"
  exit 0
fi

org_path=${org_root#/sandbox/src/}
title=${org_root##*/}
session=${org_path/\//:}
log "org_root=$org_root org_path=$org_path title=$title session=$session"

# The entrypoint starts the service before this helper; wait briefly anyway.
for _ in $(seq 1 60); do
  if opencode service status >/dev/null 2>&1; then break; fi
  sleep 1
done

# Create exactly one session at the org root. The explicit location is what
# keeps the UI out of /sandbox and /sandbox/home.
existing=$(opencode api GET /api/session --param directory="$org_root" 2>/dev/null \
  | jq -r '.data | length' 2>/dev/null || true)
[ -z "$existing" ] && existing=0
if [ "$existing" = "0" ]; then
  body=$(jq -n --arg t "$title" --arg d "$org_root" '{title:$t, location:{directory:$d}}')
  if opencode api --data "$body" POST /api/session >/dev/null 2>&1; then
    log "created OpenCode session title=$title directory=$org_root"
  else
    log "failed to create OpenCode session title=$title directory=$org_root"
  fi
else
  log "OpenCode session already exists for $org_root"
fi

# The zellij web server keeps web-created sessions in its own session manager;
# the CLI outside the session cannot see or rename them. Write the expected
# name; the entrypoint's shell hook renames the session from inside the first
# web pane (where ZELLIJ_SESSION_NAME is set).
mkdir -p "$HOME/.config"
printf '%s\n' "$session" > "$HOME/.config/oczjflow-session"
chmod 0644 "$HOME/.config/oczjflow-session"
log "wrote zellij session name=$session"

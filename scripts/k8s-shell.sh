#!/usr/bin/env bash
# Default zellij pane shell.
#
# Zellij web sessions are created in the web server's own session manager with
# a generated name (for example "lucky-cuckoo"). The CLI outside the pane
# cannot see them, but the pane shell can rename its current session. Run the
# rename and the oczjflow tab setup here, before bash, so it works for both
# CLI-created and web-created sessions without relying on .bashrc being sourced.
#
# The web session's initial tab is "Tab #1" in /sandbox. Reuse it as the
# organization tab: rename it and cd to the org root before oczjflow tabs adds
# the repository tab. This removes the extra /sandbox tab.
set -uo pipefail

export HOME=/sandbox/home
export XDG_CONFIG_HOME=/sandbox/home/.config
export XDG_CACHE_HOME=/sandbox/home/.cache
export XDG_DATA_HOME=/sandbox/home/.local/share
export XDG_STATE_HOME=/sandbox/home/.local/state
export ZELLIJ_CONFIG_FILE=/sandbox/home/.config/zellij/config.kdl

if [ -n "${ZELLIJ_SESSION_NAME:-}" ] && [ -n "${JOCZBOX_DEVCONTAINER:-}" ]; then
  # Two-sandbox mode: session-init writes the devcontainer name quickly; the
  # work tab is the SSH link, not an oczjflow repository tab.
  for _ in $(seq 1 15); do
    [ -f /sandbox/home/.config/oczjflow-session ] && break
    sleep 1
  done
  if [ -f /sandbox/home/.config/oczjflow-session ]; then
    want=$(cat /sandbox/home/.config/oczjflow-session 2>/dev/null)
    if [ -n "$want" ] && [ "$ZELLIJ_SESSION_NAME" != "$want" ]; then
      /usr/local/bin/zellij action rename-session "$want" \
        >>/sandbox/zellij-rename.log 2>&1 || true
    fi
    panes=$(/usr/local/bin/zellij action list-panes -t -j 2>/dev/null || true)
    tid=$(printf '%s' "$panes" | jq -r '[.[] | select(.is_focused)] | .[0].tab_id // empty' 2>/dev/null | head -1)
    tname=$(printf '%s' "$panes" | jq -r '[.[] | select(.is_focused)] | .[0].tab_name // empty' 2>/dev/null | head -1)
    if [ -n "$tid" ] && [ "$tname" = "Tab #1" ]; then
      /usr/local/bin/zellij action rename-tab organization --tab-id "$tid" \
        >>/sandbox/zellij-rename.log 2>&1 || true
    fi
    tabs=$(/usr/local/bin/zellij action query-tab-names 2>/dev/null || true)
    if ! printf '%s\n' "$tabs" | grep -qx jumpstarter; then
      /usr/local/bin/zellij action new-tab --name jumpstarter --cwd /sandbox -- \
        /usr/local/bin/k8s-jumpstarter-shell >>/sandbox/zellij-tabs.log 2>&1 || true
    fi
  fi
  exec /bin/bash "$@"
fi

if [ -n "${ZELLIJ_SESSION_NAME:-}" ]; then
  # The seed writes the expected name after AGENTS.md; a web pane can start
  # before that. Give it a short window instead of requiring a second pane.
  for _ in $(seq 1 30); do
    [ -f /sandbox/home/.config/oczjflow-session ] && break
    sleep 1
  done

  if [ -f /sandbox/home/.config/oczjflow-session ]; then
    want=$(cat /sandbox/home/.config/oczjflow-session 2>/dev/null)
    if [ -n "$want" ] && [ "$ZELLIJ_SESSION_NAME" != "$want" ]; then
      /usr/local/bin/zellij action rename-session "$want" \
        >>/sandbox/zellij-rename.log 2>&1 || true
    fi
    if [ -n "$want" ]; then
      org=${want/:/\/}
      panes=$(/usr/local/bin/zellij action list-panes -t -j 2>/dev/null || true)
      tid=$(printf '%s' "$panes" | jq -r '[.[] | select(.is_focused)] | .[0].tab_id // empty' 2>/dev/null | head -1)
      tname=$(printf '%s' "$panes" | jq -r '[.[] | select(.is_focused)] | .[0].tab_name // empty' 2>/dev/null | head -1)
      if [ -n "$tid" ] && [ "$tname" = "Tab #1" ]; then
        /usr/local/bin/zellij action rename-tab organization --tab-id "$tid" \
          >>/sandbox/zellij-rename.log 2>&1 || true
      fi
      cd "/sandbox/src/$org" 2>/dev/null || true
      OCZJFLOW_SRC_ROOT=/sandbox/src OCZJFLOW_WORKTREE_ROOT=/sandbox/worktrees \
        /usr/local/bin/oczjflow tabs "$org" >>/sandbox/zellij-tabs.log 2>&1 || true
    fi
  fi
fi

exec /bin/bash "$@"

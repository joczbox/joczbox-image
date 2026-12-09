#!/usr/bin/env bash
# Work-tab shell for the two-sandbox mode.
#
# The operator writes the devcontainer SSH config after the agent sandbox is
# Ready. Wait for it, then open the jumpstarter checkout in the devcontainer.
# The tab is created by k8s-shell before the link exists, so the wait matters.
set -uo pipefail

export HOME=/sandbox/home

for _ in $(seq 1 90); do
  [ -f /sandbox/home/.ssh/config ] && break
  sleep 2
done

if [ ! -f /sandbox/home/.ssh/config ]; then
  echo "devcontainer link is not ready; run 'ssh devcontainer' after Linked=True" >&2
  exec /bin/bash -l
fi

# The devcontainer follows the oczjflow source convention:
# /sandbox/src/<git-host>/<org>/<repo>. Find the checkout rather than assuming
# one project name.
exec ssh -t devcontainer 'repo=$(find /sandbox/src -maxdepth 4 -name .git -print -quit 2>/dev/null); if [ -n "$repo" ]; then cd "$(dirname "$repo")"; fi; exec bash -l'

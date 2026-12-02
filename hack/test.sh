#!/usr/bin/env bash
# Run every offline check for this repository.
#
# This is the image repository's whole verification surface, and it is tracked on
# purpose: a fresh clone must be able to prove the image without a cluster, a
# session directory or the local overlay (.opencode/ is excluded from git).
#
# Usage: hack/test.sh
# Exit: 0 when every check passes, 1 otherwise.
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
fail=0
step() { echo; echo "===== $* ====="; }
bad() { echo "FAIL: $*" >&2; fail=1; }

# Vendored toolkit: not ours to lint, and its examples intentionally include
# placeholders this repository's checks would flag.
vendored='^opencode-kit/'

step 'suites'
for suite in images/*/test/*.sh; do
  [ -f "$suite" ] || continue
  log="$(mktemp)"
  if bash "$suite" >"$log" 2>&1; then
    echo "PASS $suite"
  else
    bad "$suite"
    tail -15 "$log" >&2
  fi
  rm -f "$log"
done

step 'opencode config renders'
# The config is a heredoc in the entrypoint, rendered from site values at start.
# Render it here so a bad variable or a stray brace fails the build, not the
# sandbox.
config_tmpl=.opencode/tmp/opencode.tmpl.json
mkdir -p .opencode/tmp
awk '/opencode\.json" <<EOF/{f=1;next} f&&/^EOF$/{exit} f' scripts/k8s-entrypoint.sh >"$config_tmpl"
if [ -s "$config_tmpl" ]; then
  if render=$(OPENCODE_LLM_BASE_URL=x OPENCODE_LLM_MODEL=model-x OPENCODE_LLM_API_KEY=local \
       HOSTED_LLM_BASE_URL=x DEFAULT_MODEL=lab/model-x \
       bash -c 'template=$(cat "$1"); eval "cat <<EOF
$template
EOF"' _ "$config_tmpl" 2>/dev/null) && printf '%s' "$render" | jq empty 2>/dev/null; then
    printf '%s' "$render" | jq -e '.provider.hosted.options.apiKey == "{env:ENMAAS_API_KEY}"' >/dev/null \
      || bad 'the hosted provider does not read ENMAAS_API_KEY'
    printf '%s' "$render" | jq -e '.provider.hosted.models | has("rits/deepseek-ai/DeepSeek-V4.1-Flash-1017")' >/dev/null \
      || bad 'the hosted provider does not carry the default model'
    echo 'config: renders and carries the hosted provider'
  else
    bad 'the opencode config does not render'
  fi
else
  bad 'could not extract the opencode config from the entrypoint'
fi

step 'shell syntax'
while IFS= read -r script; do
  bash -n "$script" || bad "bash -n $script"
done < <(git ls-files '*.sh' | grep -Ev "$vendored")
echo 'bash -n: done'

step 'json'
while IFS= read -r file; do
  jq empty "$file" >/dev/null 2>&1 || bad "invalid JSON: $file"
done < <(git ls-files '*.json' | grep -Ev "$vendored")
echo 'json: done'

step 'yaml'
yaml_ok=0
if python3 -c 'import yaml' >/dev/null 2>&1; then
  yaml_ok=1
  while IFS= read -r file; do
    python3 -c 'import sys,yaml; list(yaml.safe_load_all(open(sys.argv[1])))' "$file" || bad "invalid YAML: $file"
  done < <(git ls-files '*.yaml' '*.yml' | grep -Ev "$vendored")
elif command -v ruby >/dev/null 2>&1; then
  yaml_ok=1
  while IFS= read -r file; do
    ruby -ryaml -e 'YAML.load_stream(File.read(ARGV[0]))' "$file" || bad "invalid YAML: $file"
  done < <(git ls-files '*.yaml' '*.yml' | grep -Ev "$vendored")
fi
if [ "$yaml_ok" = 1 ]; then echo 'yaml: done'; else echo 'yaml: SKIPPED (no python3-yaml or ruby)'; fi

step 'gateway scope is explicit'
# The CLI defaults --workspace to "default"; a Job that omits it would operate on
# the wrong environment's sandbox and succeed silently.
if git grep -nE 'openshell -g "\$GATEWAY_NAME" sandbox' -- images scripts >/dev/null 2>&1; then
  git grep -nE 'openshell -g "\$GATEWAY_NAME" sandbox' -- images scripts | sed 's/:.*/: <scope missing>/' >&2
  bad 'a gateway command omits --workspace and would target the gateway default'
fi
if git grep -n -- '--workspace "\$OPENSHELL_WORKSPACE"' -- images scripts >/dev/null 2>&1; then
  echo "scope: $(git grep -c -- '--workspace "\$OPENSHELL_WORKSPACE"' -- images scripts | tr '\n' ' ')"
else
  bad 'no gateway command names the scope'
fi
if git grep -n 'OPENSHELL_WORKSPACE:-default' -- images >/dev/null 2>&1; then
  echo 'scope: defaulted when the operator sets none'
else
  bad 'the scripts do not default the scope'
fi

step 'secret shapes'
shapes='ghp_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY-----|sk-[A-Za-z0-9]{20,}'
if git grep -n -I -E "$shapes" -- . ':!opencode-kit' >/dev/null 2>&1; then
  git grep -n -I -E "$shapes" -- . ':!opencode-kit' | sed 's/:.*/: <redacted>/' >&2
  bad 'secret-shaped strings in the tree'
else
  echo 'no secret shapes in the tree'
fi

step 'result'
if [ "$fail" -eq 0 ]; then
  echo 'ALL CHECKS PASS'
else
  echo 'CHECKS FAILED'
fi
exit "$fail"

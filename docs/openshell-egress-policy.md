# OpenShell Egress Policy for the Lab Inference Endpoints

Status: implemented and verified on the `okd` gateway (OpenShell
`0.1.6-rhaiv.4`, Kubernetes driver). Applies to the Phase 1 workspace sandbox.

## Question

Dewey needs `10.0.0.20:11434` (Ollama embeddings) from inside the cluster
sandbox, and OpenCode needs `10.0.0.20:8080` (LLM). Both returned `000` from
the sandbox while the host and a plain cluster pod reached them.

## Where the block actually is

The cluster network is not the problem:

| Source | `10.0.0.20:11434` | `10.0.0.20:8080` |
|---|---|---|
| Host (`<client-host>`) | `200` | `415` (GET `/`) |
| Plain pod on `okd` (test namespace, OVN `10.128.0.0/23`) | `200` | `415` |
| OpenShell sandbox before policy | `000` | `000` |

Inside the sandbox, `curl -v` fails immediately:

```text
* Trying 10.0.0.20:11434...
* Immediate connect fail for 10.0.0.20: Permission denied
```

That is not a route or firewall timeout: `connect(2)` is intercepted and denied.
The sandbox runtime (`/.openshell/runtime/openshell-sandbox`, PID 1) installs a
seccomp user-notification filter for the socket syscalls and runs a network
broker (`openshell_supervisor_network::proxy`) that asks an OPA policy whether
the calling binary may connect to the destination. See
`docs/openshell-seccomp-analysis.md` for the filter layout.

The runtime log states the reason exactly:

```text
Denied staged transparent connection destination=10.0.0.20:11434
reason=network connections not allowed by policy
...
Denied staged transparent connection destination=10.0.0.20:11434
reason=binary '/usr/bin/curl' not allowed in policy 'allow_10_10_0_10_11434'
(ancestors: [/usr/bin/bash], ...)
```

Read it bottom-up:

1. An empty `network_policies` map means **deny all** egress.
2. Even with an endpoint rule, the OPA runtime is configured with
   `require_binary_identity=true`, so the rule must name the calling binaries.
   The first denial is the generic "not allowed"; after the endpoint rules were
   added, the precise "binary ... not allowed" denial appears.

## Policy schema (v1, upstream `ai-openshell/openshell` v0.1.6)

Canonical types in `crates/openshell-policy-schema/src/lib.rs`:

```yaml
version: 1
filesystem_policy: { ... }
landlock: { compatibility: best_effort }
network_policies:
  <rule-key>:
    name: <string>                    # optional, defaults to the map key
    endpoints:
      - host: <host or IP>
        port: <u16>                   # or ports: [..]
        protocol: <""|tcp|http|https|mcp|...>   # "" == tcp == uninspected L4
        tls: <...>
        enforcement: <enforce|audit>
        access: <read-only|read-write|full>     # L7 presets
        rules: [ ... ]                # L7 method/path allow rules
        deny_rules: [ ... ]
        allowed_ips: [ ... ]
    binaries:
      - path: /usr/local/bin/dewey   # kernel-resolved /proc/<pid>/exe target
```

- `protocol: ""` or `tcp` is uninspected L4 (a "staged transparent
  connection"), which is what native HTTP clients such as Dewey and OpenCode
  use. L7 (`http`/`https`/`mcp`) requires the client to speak through the
  OpenShell proxy and is not needed here.
- `enforcement` defaults to enforce; `audit` only logs.
- Binary paths are the kernel's `/proc/<pid>/exe` resolution, not the shell
  lookup path. In this image `dewey`, `opencode`, and `curl` are real files, but
  a symlinked tool must be listed by its target (the runtime logs a
  `SYMLINK HINT` when this is wrong).

### Gotcha: empty `binaries` at enforcement time

The merge/coverage code treats an empty `binaries` list as "any binary"
(`binary_scope_covers`), and the incremental CLI refuses to narrow such a rule:

```text
! rule 'allow_10_10_0_10_11434' already authorizes any binary; kept that scope
  instead of narrowing it to /usr/local/bin/dewey, ...
```

But the runtime with `require_binary_identity=true` denies the connection
because no binary matched. So an endpoint added without `--binary` is accepted,
merges as "any", and is then unusable. Author the rules with explicit
`binaries` in the policy file and apply them with `policy set` (full replace)
rather than `policy update --add-endpoint` (incremental merge). This looks like
an upstream inconsistency worth reporting.

## Implemented policy

The lab additionally serves an image model on port `8090`; it is part of the
same `lab_inference` rule, with the same binary allowlist. Without it the
sandbox gets `000` from the image endpoint exactly as it did for `8080`
before the rule existed.

`scripts/k8s-sandbox-policy.yaml`:

```yaml
network_policies:
  lab_inference:
    name: lab_inference
    endpoints:
      - host: 10.0.0.20
        port: 11434   # Ollama embeddings (dewey)
      - host: 10.0.0.20
        port: 8080    # LLM API (opencode)
      - host: 10.0.0.20
        port: 8090    # image model
    binaries:
      - path: /usr/local/bin/dewey
      - path: /usr/local/bin/opencode
      - path: /usr/bin/curl   # entrypoint reachability probe / diagnostics
```

`curl` is listed because the entrypoint's Dewey availability probe is a curl
call; without it the probe always fails and Dewey falls back to keyword mode
even when embeddings are reachable. The host:port pairs remain the minimal
allowlist from the Phase 1 plan (embeddings, text LLM, image model); no
broader egress is granted.

Apply to a live sandbox:

```sh
openshell policy set --policy scripts/k8s-sandbox-policy.yaml <sandbox> --wait
openshell policy get <sandbox> --full -o json   # confirm the composed rule
```

New sandboxes created with `--policy scripts/k8s-sandbox-policy.yaml` get the
rule from the start.

## Model-name mismatch (the second half of the problem)

Once egress worked, `curl /api/tags` returned:

```json
{"models":[{"name":"hf.co/bartowski/granite-embedding-30m-english-GGUF:Q8_0", ...}]}
```

Dewey's default model is `granite-embedding:30m`, which is not an alias on the
lab Ollama server, so the image's Dewey build (older `dev`) exited with
`embedding model "granite-embedding:30m" not available`.

Dewey supports environment overrides (`embed/config.go`):

| Variable | Purpose | Default |
|---|---|---|
| `DEWEY_EMBEDDING_ENDPOINT` | Ollama base URL | `http://localhost:11434` |
| `DEWEY_EMBEDDING_MODEL` | model tag | `granite-embedding:30m` |
| `OLLAMA_HOST` | ecosystem fallback endpoint | — |

`Containerfile.k8s` now sets
`DEWEY_EMBEDDING_MODEL=hf.co/bartowski/granite-embedding-30m-english-GGUF:Q8_0`,
and the entrypoint probes `/api/tags` for that exact tag. If the tag is absent
(model renamed, endpoint unreachable, or egress not yet granted), it starts
Dewey with `--no-embeddings` instead of letting it exit, and writes
`DEWEY_MODE=keyword|embeddings` plus `DEWEY_MODEL` to `/sandbox/tokens.env`.

The endpoint is intentionally configurable: point
`DEWEY_EMBEDDING_ENDPOINT`/`DEWEY_EMBEDDING_MODEL` at another Ollama instance
and the same image works unchanged. Pulling an alias on the lab server
(`ollama cp hf.co/...:Q8_0 granite-embedding:30m`) is an alternative, but it
changes shared lab state and is not required.

## Verification

Historical verification (2026-11-21, sandbox `uf-phase1`, policy version 3,
hash `cee1c31b6236`); the same checks pass on the current sandbox:

```text
$ openshell sandbox exec uf-phase1 -- curl -s -o /dev/null -w '%{http_code}' \
    http://10.0.0.20:11434/api/tags
200
$ openshell sandbox exec uf-phase1 -- curl -s -o /dev/null -w '%{http_code}' \
    http://10.0.0.20:8080/
415
```

A real embedding call also succeeds through the broker:

```text
$ openshell sandbox exec uf-phase1 -- curl -s -X POST \
    http://10.0.0.20:11434/api/embed -d \
    '{"model":"hf.co/bartowski/granite-embedding-30m-english-GGUF:Q8_0","input":"egress verification"}'
{"model":"hf.co/bartowski/granite-embedding-30m-english-GGUF:Q8_0","embeddings":[[-0.04914902,...]]}
```

Dewey with embeddings, explicit tag:

```text
INFO dewey: serve starting version=dev backend=obsidian
INFO dewey: embedding model available model=hf.co/bartowski/granite-embedding-30m-english-GGUF:Q8_0
INFO dewey: listening addr=127.0.0.1:3333
```

### Fresh-sandbox verification (historical)

Rebuilt image `uf-workspace@sha256:ad29aa72…` and recreated `uf-phase1` from
`scripts/k8s-sandbox-policy.yaml` (no live policy update). The effective policy
already contains `lab_inference` with the three binaries, and the entrypoint
records:

```text
DEWEY_MODE=embeddings
DEWEY_MODEL=hf.co/bartowski/granite-embedding-30m-english-GGUF:Q8_0
```

with `tags 200` / `llm 415` from inside the sandbox and
`embedding model available` in `/sandbox/dewey.log`. `k8s-pair` still prints a
`127.0.0.1:15000` link and no longer spawns a second `opencode serve --service`
(the XDG environment fix).

The sandbox entrypoint now records `DEWEY_MODE=embeddings` on a fresh start.

## Operational notes

- Policy changes are hot-reloaded by the runtime; no sandbox restart is needed.
  `policy get --full -o json` shows the composed rules; `openshell logs
  <sandbox> --source sandbox` shows `Denied ... reason=...` and OCSF
  `NET:OPEN ... DENIED` events for troubleshooting.
- `policy update --add-endpoint` merges incrementally and refuses to narrow an
  existing any-binary rule; use a full `policy set` when changing binaries.
- The egress proxy CA is injected into the sandbox (`CURL_CA_BUNDLE`,
  `NODE_EXTRA_CA_CERTS`, `SSL_CERT_FILE` point under
  `/run/openshell-supervisor-ca`). L4 passthrough does not need it, but L7
  inspection does.
- `openshell sandbox exec` does not inherit the image `ENV`, so helper scripts
  that call `opencode` must set `HOME`/`XDG_*` explicitly (see
  `scripts/k8s-pair.sh`). Otherwise `opencode pair` misses the service state
  and spawns a second ephemeral service.

## Follow-ups

- Report the `binaries` merge-vs-enforcement inconsistency upstream.
- Consider per-binary rules (Dewey only `11434`, OpenCode only `8080`) if Dewey
  synthesis does not need the LLM endpoint; today both binaries are allowed to
  both ports, which is still the minimal host:port allowlist.
- Add `models.opencode.ai` only if the provider catalog is required (T111);
  keep it out until then.

## GitHub access for org repositories

The Phase 1 policy was lab-only. Cloning `github.com/joczbox/*` (and any other
hosted repo) needs a minimal GitHub rule:

```yaml
network_policies:
  github:
    name: github
    endpoints:
      - { host: github.com, port: 443 }
      - { host: api.github.com, port: 443 }
      - { host: codeload.github.com, port: 443 }
    binaries:
      - { path: /usr/bin/git }
      - { path: /usr/libexec/git-core/git-remote-http }
      - { path: /usr/libexec/git-core/git-remote-https }
      - { path: /usr/bin/gh }
      - { path: /usr/bin/curl }
```

The token is supplied by the Kubernetes Secret `joczbox-gh` (passed with
`--env-from`) and by each org's `.opencode/tmp/gh.env` (mode 600; sourced by
`session-env.sh`). It is never baked into the image. As of 2026-11-23 the
Secret does not exist in the `joczbox` namespace, so the sandbox is
unauthenticated to GitHub even though the egress rule is in place.

Verified before the migration (`uf-phase1`, with the then-existing Secret):

- `gh api user` → the token owner
- `gh repo clone <org>/<repo>`
- `gh auth setup-git` + `git fetch`/`ls-remote` (the credential helper forwards
  the session token)

Notes and constraints:

- The allowlist is host-based, not repository-based; the token's repository
  scope is the effective per-repo control. Remove or narrow this rule for a
  production/offline workspace and use the bundle-sync path instead.
- Plain `git -c http.extraheader=…` was rejected by GitHub (credential prompt);
  use `gh repo clone` or run `gh auth setup-git` once per session.
- `objects.githubusercontent.com`/`raw.githubusercontent.com` are not allowed;
  add them only if release assets or raw files are required.

## Per-URL allowlists (2026-11-23)

Egress is deny-by-default **per binary**, so allowing one site is an explicit
endpoint list rather than a URL pattern. Add a named policy per purpose:

```yaml
  freshnews:
    name: freshnews
    endpoints:
      - host: www.freshnews.org
        port: 443
      - host: freshnews.org       # apex redirect target
        port: 443
    binaries:
      - path: /usr/local/bin/opencode   # built-in fetch tool
      - path: /usr/bin/curl             # bash tool / diagnostics
```

Apply it to a running sandbox without recreating it:

```sh
bash deploy/phase2/gateway.sh sandbox exec <sandbox> -- true   # refreshes the okd token
openshell policy set --policy scripts/k8s-sandbox-policy.yaml <sandbox> --wait
# ✓ Policy version 2 submitted; ✓ Policy version 2 loaded (active version: 2)
```

Verified on `sandbox-3` (policy version 2):

```text
$ openshell sandbox exec sandbox-3 -- sh -c \
    'curl -sS -o /dev/null -m 15 -w "%{http_code}\n" https://www.freshnews.org/'
200
$ ... https://example.com/
000        # still denied
```

Constraints worth remembering:

- List **every** host the page needs, including redirect targets and asset
  CDNs; a rule for `www` does not cover `cdn`, `fonts`, or an apex redirect.
- Hostname endpoints need DNS resolvable from the sandbox; an IPv4 `A` record
  is sufficient even when the site also publishes AAAA.
- Adding only `/usr/bin/curl` covers the bash tool but not the agent's built-in
  fetch, which runs inside `/usr/local/bin/opencode`.
- `policy set` replaces the whole policy from the file, which is why the file
  (not the live sandbox) is the source of truth; new sandboxes inherit it from
  `create-sandbox.sh --policy`.

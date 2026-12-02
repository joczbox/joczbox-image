# joczbox-image

Workspace/sandbox image for joczbox on OKD/OpenShell.

Status: migrated from `unbound-force/containerfile` at commit `05e6b0d`
(see `docs/migration-joczbox.md`). Current image
`joczbox-image@sha256:a8af12f5…`; sandbox `sandbox-3` is Ready and passes
`deploy/smoke.sh`. Only the OpenCode service (15000) is published; browser
access is the one-time pairing link (cookie session), and the local forwards
are the password path.

## Layout

| Path | Purpose |
|---|---|
| `Containerfile.k8s` | Sandbox image layer (gnu zellij, OpenCode v2.3.2, UF tools, kit, gcc/make, jq, ripgrep) |
| `scripts/k8s-entrypoint.sh` | Supervisor: zellij web, OpenCode service/web, Dewey, kit/seed/project |
| `scripts/k8s-pair.sh` | One-time OpenCode pairing link |
| `scripts/k8s-sandbox-policy.yaml` | Filesystem/PTY/egress policy (lab inference, GitHub, per-URL allowlists) |
| `opencode-kit/` | UF OpenCode kit, commands/agents/skills/plugins, adapted oczjflow |
| `deploy/phase1/` | Namespace, BuildConfig, image pull, create/forward/teardown |
| `deploy/phase2/` | `openshell service expose`, per-sandbox HTTPRoute (+ `Origin` rewrite), timeout policy, pairing |
| `deploy/sandbox/` | Org/worktree bootstrap and repo sync helpers |
| `deploy/smoke.sh` | Surface/MCP/commands/project/worktree/egress smoke |
| `docs/` | Plan, seccomp analysis, egress policy, phase 3, review, migration |
| `specs/002-phase1-cluster-sandbox/` | Phase 1 spec/plan/tasks |

## Base image

`quay.io/unbound-force/opencode-dev@sha256:00de7933…` (pinned in
`Containerfile.k8s`). The base/UDI Containerfiles remain in the
`unbound-force/containerfile` repository; this repo owns the sandbox layer.

## Public defaults vs site values

This repository ships **example** values only. Anything site-specific — the
internal registry, the lab model endpoint, the Forgejo host, the gateway
domain, the gateway namespace and the sandbox names — is an example that a
deployment overrides:

| Knob | Example default | Override |
|---|---|---|
| Base image for `Containerfile.publish` | `registry.example.com/joczbox/joczbox-image:latest` | `--build-arg BASE_IMAGE=…` |
| `DEWEY_EMBEDDING_ENDPOINT` | `http://10.0.0.20:11434` | `--build-arg DEWEY_EMBEDDING_ENDPOINT=…` |
| `OPENCODE_LLM_BASE_URL` | `http://10.0.0.20:8080/v1` | environment at sandbox create |
| Hosted LLM | `https://llm.example.com/v1` | `HOSTED_LLM_BASE_URL`, `HOSTED_LLM_API_KEY` |
| Forgejo bases | `https://forgejo.example.com` | `FORGE_URL`, `FORGE_API_URL` |
| Gateway domain | `gw.example.com` | `BASE_DOMAIN` |
| Gateway namespace | `openshell-example` | `GATEWAY_NAMESPACE` / the namespace of the sandbox pod |
| Sandbox name | `sandbox-1` | `SANDBOX_NAME` |
| Sandbox policy | `scripts/k8s-sandbox-policy.yaml` | `SANDBOX_POLICY=<path>` for `create-sandbox.sh` |
| Zellij pane `TERM` | `xterm-256color` | `--env ZELLIJ_PANE_TERM=vt100` at sandbox create |
| Dewey index on start | `1` | `--env DEWEY_INDEX_ON_START=0` for a very large vault |

Keep the real values in an untracked overlay (for example `.opencode/site/`),
never in the tree. The shipped policy is an example: applying it to a real
cluster blocks every endpoint it does not list.

## Credentials

- `deploy/phase1/secrets.example.yaml` contains placeholders only. Create the
  real Secret with `oc create secret` or from a local copy outside the
  repository; never commit it.
- `deploy/phase1/forward.sh` prints `/sandbox/tokens.env`, which holds live
  credentials. Read the warning in the script before running it.
- `.opencode/` is a local working directory: the plugins referenced by
  `opencode.json` live there and are not part of this repository.

## Tests

Every offline check in one tracked runner — the four shell suites (publish push
and gate contracts, seed context, task payload), `bash -n` over the tree, JSON
and YAML parsing, and a secret-shape grep:

```sh
bash hack/test.sh
```

The suites are hermetic: a stub `opencode`, a stub forge and local git, so they
need no cluster and no credentials. `.github/workflows/ci.yml` runs the same
script on every push and pull request.

## Build and deploy

```sh
bash deploy/phase1/build.sh                       # namespace joczbox, ImageStream joczbox-image
SANDBOX_NAME=sandbox-3 bash deploy/phase1/create-sandbox.sh
SANDBOX_NAME=sandbox-3 bash deploy/phase2/apply.sh   # exposes/routes the service (15000)
bash deploy/smoke.sh sandbox-3 github.com/joczbox
```

`apply.sh` publishes only the service; the web client (4096) is reachable
through a local forward (`deploy/phase1/forward.sh`), not the gateway.

## Interactive session (zellij web)

The sandbox starts the zellij web server on `127.0.0.1:8082` (forward it
locally) and writes a login token to `/sandbox/zellij-web-token.txt`.

It does **not** pre-create a session. Zellij 0.46 sessions created from the CLI
are not registered with the web client's session list, so web clients reconnect
forever with `Unknown web_client_id`. The web client therefore creates a
session itself the first time you authenticate, and that session gets a random
name such as `considerate-donkey`.

`oczjflow` looks sessions up by workspace name (`<host>:<org>`), so rename the
auto-created session and add the tabs from inside it:

```sh
zellij action rename-session forgejo.example.com:org
oczjflow tabs forgejo.example.com/org
```

Pane `TERM` defaults to `xterm-256color` and is set through the zellij config
`env` block, because zellij overrides the process environment (CLI panes get
`xterm`, web-client panes get `dumb`). The web client renders with xterm.js, so
the 256-colour entry gives correct colour and cursor behaviour; `vt100` works
but is monochrome and `xterm` caps at 8 colours. Override it per sandbox with
`--env ZELLIJ_PANE_TERM=vt100`.

`ZELLIJ_PRELOAD_SESSION=1` opts back into a CLI-created session; that is only
useful with a terminal client, not the web UI.

## Current state (2026-11-23)

| Item | Value |
|---|---|
| Image | `joczbox-image@sha256:a8af12f5…` (zellij 0.46.0, OpenCode 2.3.2, ripgrep 14.1.1) |
| Sandbox | `sandbox-3` — Ready, smoke `PASS` |
| Public access | `https://default--sandbox-3--svc.gw.example.com/` after opening a pairing link |
| Local access | forwards 4096/15000/8082 into the sandbox (currently stopped) |
| Secrets | `joczbox-runtime` / `joczbox-gh` not created in `joczbox` yet |

Known gaps and the next workstreams are tracked in `docs/phase3-breakdown.md`.

## Related repositories

- `joczbox-operator` — Kubernetes/OpenShift operator (planned)
- `joczbox-console-plugin` — OKD console plugin (planned)

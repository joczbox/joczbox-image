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

`quay.io/unbound-force/opencode-dev@sha256:a5096ed2…` (pinned in
`Containerfile.k8s`). The base/UDI Containerfiles remain in the
`unbound-force/containerfile` repository; this repo owns the sandbox layer.

## Build and deploy

```sh
bash deploy/phase1/build.sh                       # namespace joczbox, ImageStream joczbox-image
SANDBOX_NAME=sandbox-3 bash deploy/phase1/create-sandbox.sh
SANDBOX_NAME=sandbox-3 bash deploy/phase2/apply.sh   # exposes/routes the service (15000)
bash deploy/smoke.sh sandbox-3 github.com/joczbox
```

`apply.sh` publishes only the service; the web client (4096) is reachable
through a local forward (`deploy/phase1/forward.sh`), not the gateway.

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

# joczbox-image

Workspace/sandbox image for joczbox on OKD/OpenShell.

Status: migrated from `unbound-force/containerfile` at commit `05e6b0d`.
The first joczbox image is
`joczbox-image@sha256:5ed022d2…`; sandbox `sandbox-1` is Ready and passes
`deploy/smoke.sh`. See `docs/migration-joczbox.md`.

## Layout

| Path | Purpose |
|---|---|
| `Containerfile.k8s` | Sandbox image layer (gnu zellij, OpenCode v2.3.2, UF tools, kit, gcc/make, jq, ripgrep) |
| `scripts/k8s-entrypoint.sh` | Supervisor: zellij web, OpenCode service/web, Dewey, kit/seed/project |
| `scripts/k8s-pair.sh` | One-time OpenCode pairing link |
| `scripts/k8s-sandbox-policy.yaml` | Filesystem/PTY/egress policy (lab + GitHub) |
| `opencode-kit/` | UF OpenCode kit, commands/agents/skills/plugins, adapted oczjflow |
| `deploy/phase1/` | Namespace, BuildConfig, image pull, create/forward/teardown |
| `deploy/phase2/` | `openshell service expose`, per-sandbox HTTPRoute, timeout policy, pairing |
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
bash deploy/phase1/build.sh          # namespace joczbox, ImageStream joczbox-image
bash deploy/phase1/create-sandbox.sh # sandbox sandbox-1
bash deploy/phase2/apply.sh          # web/svc routes for sandbox-1
bash deploy/smoke.sh
```

## Related repositories

- `joczbox-operator` — Kubernetes/OpenShift operator (planned)
- `joczbox-console-plugin` — OKD console plugin (planned)

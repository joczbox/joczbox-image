# Migration to joczbox

Date: 2026-11-21
Source: `unbound-force/containerfile` at `05e6b0d`
Destination: `github.com/joczbox/joczbox-image`

## Decisions

- Fresh repository (no filtered history); the source commit is recorded here.
- Migrated the sandbox layer only: `Containerfile.k8s`, `scripts/k8s-*`,
  `opencode-kit/`, `deploy/`, `docs/`, `specs/002-phase1-cluster-sandbox/`,
  `LICENSE`, `.gitignore`.
- The base/UDI Containerfiles and devfiles remain in `unbound-force/containerfile`;
  the base image is pinned by digest.
- Cluster naming: namespace `joczbox`, ImageStream/BuildConfig `joczbox-image`,
  default sandbox `sandbox-1`; the old `uf-workspaces/uf-workspace` and
  `uf-phase1` remain until the new sandbox passes.
- Secrets are recreated in `joczbox` (`joczbox-runtime`, `joczbox-gh`); no
  credential values are migrated or committed.
- The GitHub org/repos exist; remotes are added and pushes are manual.

## Steps performed

1. Created/initialized the org repos (`joczbox-image`, `joczbox-operator`,
   `joczbox-console-plugin`) with placeholder READMEs/licenses.
2. Copied the image/workflow assets and rewrote deployment names:
   `uf-workspaces`→`joczbox`, `uf-workspace`→`joczbox-image`,
   `uf-phase1`→`sandbox-1`, `uf-phase1-services`→`joczbox-services`.
3. Added `README.md`, this migration record, and remotes.
4. Scaffolded the repo with `uf init` (OpenCode/Speckit).
5. Initialized the org with `oczjflow init`/`tabs` (session
   `github.com:joczbox`, worktree root `<worktrees>`).
6. Built/pushed `joczbox-image`; created `sandbox-1`; exposed web/svc; smoke.

## Follow-ups

- Push the three repos (manual).
- Create `joczbox-gh`/`joczbox-runtime` Secrets and the joczbox org workspace in
  the sandbox.
- Decide whether the operator/console-plugin repos get `uf init` when work
  starts.

## Cluster results (2026-11-21)

- Namespace `joczbox`; ImageStream/BuildConfig `joczbox-image`;
  image `joczbox-image@sha256:5ed022d2…` (build succeeded).
- Sandbox `sandbox-1` Ready; services exposed at
  `https://default--sandbox-1--web.gw.example.com/` and
  `https://default--sandbox-1--svc.gw.example.com/`.
- `deploy/smoke.sh sandbox-1 github.com/joczbox` passes (surfaces, MCPs,
  commands, egress, tools); with the image repo seeded as the org it also
  passes project/worktree/session/tabs.
- Org seeded in the sandbox from a local `joczbox-image` bundle:
  `/sandbox/src/github.com/joczbox/joczbox-image`, `AGENTS.md`, session
  `github.com:joczbox`, project, and `joczbox-image-test` worktree.

### Route placement fix

The HTTPRoute backendRef `openshell-gateway` only resolves in the **gateway
namespace** (`openshell-example`), not the sandbox namespace. The
copied `apply.sh` applied it to the sandbox namespace, producing
`ResolvedRefs=False` and HTTP 500. Fixed in commit `0a01747`: the HTTPRoute and
`BackendTrafficPolicy` are applied in the gateway namespace; the sandbox-namespace
route is deleted. The old `uf-phase1-services` route in the sandbox namespace has
the same bug; the working route is the one in the gateway namespace.

### Remaining

- Push `joczbox-image`, `joczbox-operator`, `joczbox-console-plugin` (manual).
- Create `joczbox-gh` (joczbox token) and `joczbox-runtime` Secrets if GitHub
  access/password persistence is required; the current sandbox has neither.
- Clone the operator/console repos into the sandbox org when pushed.
- Start `sandbox-1` forwards or use the routes; the host's 8082/4096/15000
  forwards currently point at `uf-phase1`.
- The old `uf-workspaces`/`uf-phase1` remains until it is retired.

## Current state (2026-11-23)

The sections above describe the migration as performed on 2026-11-21. Since
then the sandbox lineup and the Phase 2 exposure changed materially:

| Item | 2026-11-21 | Now |
|---|---|---|
| Live sandbox | `sandbox-1` | `sandbox-3` (`sandbox-1`/`sandbox-2` deleted with their PVCs) |
| Image | `5ed022d2…` | `a8af12f5…` (adds ripgrep; `5ed022d2…` retired) |
| Routes | shared `joczbox-services` | `<sandbox>-services`, per sandbox, gateway namespace |
| Published ports | `web` (4096) + `svc` (15000) | `svc` only; 4096 is local-forward only |
| Browser auth | assumed password-or-pairing | one-time pairing link installs a session cookie |
| Writes over the route | failed with 401 | works via a `RequestHeaderModifier` `Origin` rewrite |
| Egress | lab inference + GitHub | also per-URL policies (e.g. `freshnews`) |

Notes for anyone re-reading the earlier sections:

- The route must live in the gateway namespace; this is fixed in code, but the
  legacy `uf-phase1-services` copy in the **sandbox** namespace still carries
  the old bug and is safe to delete.
- `--authorization-mode bearer-passthrough` is not a substitute for `strip`:
  the service rejects Basic with 400 and bearer pairing tokens with 401, and
  only accepts its own loopback `Origin`.
- The web client (4096) cannot pair through the gateway because the session
  cookie is scoped to the `--svc` hostname (`SameSite=Lax`); use a local
  forward.
- `joczbox-runtime` and `joczbox-gh` still do not exist, so the OpenCode
  password is regenerated per sandbox start and GitHub access inside the
  sandbox is unauthenticated.
- The legacy `uf-workspaces`/`uf-phase1` cluster objects are outside this
  repository's lifecycle; retire them separately when no longer referenced.

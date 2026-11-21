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

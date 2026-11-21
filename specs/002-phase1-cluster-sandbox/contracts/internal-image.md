# Contract: Internal Workspace Image

## Inputs

- Repository worktree containing `Containerfile.k8s`, `scripts/` and the
  deployment assets.
- `BASE_IMAGE` default `quay.io/unbound-force/opencode-dev:latest`.
- `ZELLIJ_VERSION=0.46.0`, `OPENCODE_VERSION=2.3.2`.

## Output

- ImageStream `uf-workspaces/uf-workspace:latest`.
- Internal reference:
  `registry.example.com/uf-workspaces/uf-workspace:latest`.
- Image digest recorded in the build log / `oc get istag`.

## Guarantees

- `USER dev` / arbitrary-UID compatible; no `USER root` at runtime.
- Tools resolve in `/usr/local/bin`; `/home/dev` is not required.
- No getrandom shim and no gcc in the image.
- `zellij --version` = 0.46.0, `opencode --version` = v2.3.2,
  `openspec` resolves.
- No credentials are baked into the image.

## Build failure modes

- Base image pull failure (quay) → build egress error.
- GitHub release fetch failure (zellij/OpenCode) → build egress error.
- Internal registry push failure → build output/auth error.

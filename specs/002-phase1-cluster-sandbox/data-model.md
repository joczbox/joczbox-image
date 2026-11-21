# Data Model: Phase 1 — In-Cluster OpenShell Workspace Sandbox

## WorkspaceImage

| Field | Type | Description |
|---|---|---|
| `name` | string | `uf-workspace` |
| `registryRef` | string | `registry.example.com/uf-workspaces/uf-workspace:latest` |
| `baseImage` | string | `quay.io/unbound-force/opencode-dev:latest` |
| `tools` | list | `uf`, `dewey`, `replicator`, `gaze`, `golangci-lint`, `govulncheck`, `opencode` 2.3.2, `zellij` 0.46.0, `openspec` |
| `constraints` | list | no shim/gcc; non-root; tools in `/usr/local/bin`; amd64 target |
| `digest` | string | resolved image digest after the build |

## Sandbox

| Field | Type | Description |
|---|---|---|
| `name` | string | `uf-phase1` |
| `image` | WorkspaceImage | the internal registry image |
| `policy` | Policy | PTY filesystem/process/network policy |
| `entrypoint` | string | `/usr/local/bin/k8s-entrypoint.sh` |
| `namespace` | string | OpenShell sandbox namespace (Kubernetes driver) |
| `phase` | string | `Pending` → `Ready` |
| `ports` | list | `8082` zellij web, `4096` OpenCode web client, `15000` OpenCode service |
| `workspace` | Workspace | managed/persistent workspace |

## Workspace

| Field | Type | Description |
|---|---|---|
| `mode` | enum | `managed` (OpenShell) or `pvc` |
| `size` | quantity | `2Gi` default, configurable |
| `storageClass` | string | `lvms-vg-md127-retained` for the PVC fallback |
| `path` | string | OpenShell workspace mount; entrypoint uses `/sandbox`/HOME |
| `persistence` | enum | data-only across sandbox restart |

## Secret

| Field | Type | Description |
|---|---|---|
| `name` | string | `uf-phase1-gh` (first pass), token Secrets later |
| `keys` | map | `GH_TOKEN`; future `OPENCODE_SERVER_PASSWORD`, `ZELLIJ_WEB_TOKEN` |
| `source` | enum | Kubernetes Secret; never baked into the image |

## Policy

| Field | Type | Description |
|---|---|---|
| `readOnly` | list | `/bin`, `/usr`, `/lib`, `/proc`, `/dev/urandom`, `/etc`, `/var/log` |
| `readWrite` | list | `/tmp`, `/dev/null`, `/dev/pts`, `/dev/ptmx`, `/dev/tty`, `/dev/shm` (workspace via workdir) |
| `process` | map | run as the image user (`dev`); no `/home/dev` requirement |
| `network` | list | `10.0.0.20:11434`, `10.0.0.20:8080` (provider/profile; deferred if blocked) |

## PortForward

| Field | Type | Description |
|---|---|---|
| `localPort` | int | 8082, 4096, 15000 |
| `sandboxPort` | int | same port in the sandbox |
| `sandbox` | string | `uf-phase1` |
| `status` | enum | `running` / `stopped` |

## Probe

| Field | Type | Description |
|---|---|---|
| `binary` | string | static Go probe (`CGO_ENABLED=0`) |
| `syscalls` | list | `getrandom`, `openat(/dev/urandom)`, `openat(/dev/ptmx)`, `ioctl TIOCSPTLCK/TIOCGPTN`, `socket`, `fork`, `clone3`, `execveat+AT_EMPTY` |
| `expected` | map | getrandom/PTY/socket/fork success; `clone3`→ENOSYS; `execveat+AT_EMPTY`→EPERM |
| `result` | map | captured cluster 0.1.6-rhaiv.4 result |

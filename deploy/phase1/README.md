# Phase 1 — In-Cluster OpenShell Workspace Sandbox

This directory contains the Phase 1 deployment assets (see
`specs/002-phase1-cluster-sandbox/`).

## Assets

| File | Purpose |
|---|---|
| `namespace.yaml` | `joczbox` namespace |
| `buildconfig.yaml` | Binary Docker BuildConfig + ImageStream `joczbox-image:latest` |
| `ensure-image-pull.sh` | Discover the sandbox SA namespaces and grant `system:image-puller` |
| `image-pull-rolebinding.yaml` | Static example binding (prefer the script) |
| `secrets.example.yaml` | `joczbox-runtime` (OpenCode password) + `joczbox-gh` templates |
| `capture-runtime-secret.sh` | Capture a generated OpenCode password into the runtime Secret |
| `build.sh` | Apply namespace/BuildConfig; `oc start-build --from-dir`; print the image |
| `create-sandbox.sh` | Ensure image-pull access; create `sandbox-1` from the internal image |
| `forward.sh` | Forward 8082/4096/15000; print tokens and a pairing link |
| `teardown.sh` | Stop forwards; delete the sandbox |
| `probe/probe.go` | Static syscall probe (amd64) |
| `probe/run-probe.sh` | Create a minimal sandbox, upload/run the probe, delete it |

## Runbook

```sh
cd <workspace>
oc login ...                       # already authenticated in this workspace
~/.local/bin/openshell gateway select okd

bash deploy/phase1/build.sh
bash deploy/phase1/create-sandbox.sh
bash deploy/phase1/forward.sh
bash deploy/phase1/probe/run-probe.sh
```

The image entrypoint starts zellij web (8082), the OpenCode service (15000)
and web client (4096), and in-container Dewey (127.0.0.1:3333). Tokens are in
`/sandbox/tokens.env`; the pairing link comes from `/usr/local/bin/k8s-pair`.

OpenCode is configured with a `lab` provider pointing at
`http://10.0.0.20:8080/v1` (model
`ISTA-DASLab/Qwen3.8-27B-GSQ-RCO-GGUF:IQ3_S` by default; override with
`OPENCODE_LLM_BASE_URL`, `OPENCODE_LLM_MODEL`, `OPENCODE_LLM_API_KEY`).

Zellij sessions must be created **from the web client**. A session created by
the CLI (`zellij attach --create-background`) is not registered with the web
server in 0.46 and reconnect-loops; set `ZELLIJ_PRELOAD_SESSION=1` only if you
need the old behaviour.

### Org workflow (oczjflow)

See `deploy/sandbox/README.md` for the sandbox adaptation of the local
org-centric Zellij/OpenCode workflow (org roots, worktrees, repo sync, web
session rename, and the requirements that do not map to OpenShift).

### OpenCode kit and MCP servers

The image runs `uf init` at build time and installs:
- commands/agents/skills globally (`/uf.*`, `/speckit.*`, `/opsx-*`, plus the
  Dewey/Gaze/Forge commands);
- the project `.specify` tree (speckit scripts/templates) in `/sandbox`;
- the UF plugins in `/sandbox/.opencode/plugins`.

`opencode.json` configures the in-container Dewey MCP (remote), the Replicator
MCP (`replicator serve`, local stdio), the `lab` LLM provider, and the four UF
plugins. `opencode mcp list` reports both servers connected; `replicator setup`
initializes the per-user database at startup.

## Validated results (2026-11-23)

- Image: `joczbox-image@sha256:a8af12f524ef5c1984f4b223ca4e9635bb95907726c380745077cb35d5eb0dda`
  (ripgrep added; earlier joczbox digests `5ed022d2…` and `2a882442…` are retired).
- Sandbox `sandbox-3`: `Phase: Ready`, supervisor connected, smoke `PASS`.
- `http://127.0.0.1:8082/` → 200 (zellij web, session created).
- `http://127.0.0.1:4096/` → 200; `/api/info` 401 anon, 200 Basic (server password).
- `http://127.0.0.1:15000/` → 200; `/api/info` 401 anon, 200 with the service password.
- Pairing link targets `127.0.0.1:15000`; one-time, 5 minutes.
- OpenCode server password: generated per start unless Secret `joczbox-runtime`
  exists; `create-sandbox.sh` passes it with `--env-from` when present (the
  Secret is not created in `joczbox` yet, so the password rotates on recreate).
- `/etc/uf-tool-versions.txt` records the pinned base digest and tool versions.
- Tools resolve in `/usr/local/bin`: `uf`, `dewey`, `replicator`, `gaze`,
  `opencode` v2.3.2, `zellij` 0.46.0, `openspec` 2.0.0, `oczjflow`.
  `/usr/bin` adds `jq`, `rg` (ripgrep 14.1.1), `gcc`, `make`.
- Workspace: XFS at `/sandbox`, `2.0G`.
- Dewey: `DEWEY_MODE=embeddings`, model `hf.co/bartowski/granite-embedding-30m-english-GGUF:Q8_0`;
  egress to `10.0.0.20:11434` returns 200.
- Probe (0.1.6-rhaiv.4, workspace policy): getrandom/urandom/PTMX/PTY ioctls/
  sockets/fork OK; `clone3` ENOSYS; `execveat+AT_EMPTY` EPERM.

### Implementation notes

- The OpenCode service is started by the entrypoint itself as
  `opencode serve --service --hostname 127.0.0.1 --port 15000`. The
  `opencode service start/restart` helper picks an ephemeral port and ignores
  `service.json` on restart, which made the pairing link point at a random port.
- `k8s-pair` passes `--url http://127.0.0.1:15000` so links are deterministic.
- Dewey falls back to `--no-embeddings` when the configured model is not
  present in `10.0.0.20:11434/api/tags`, instead of exiting. The model tag is
  pinned by `DEWEY_EMBEDDING_MODEL` in the image.
- Egress is enforced by the OpenShell network broker with binary identity:
  `scripts/k8s-sandbox-policy.yaml` names `dewey`, `opencode`, and `curl` for
  `10.0.0.20:11434`/`:8080`. See `docs/openshell-egress-policy.md`.

### Secrets

```sh
# Pin an OpenCode password:
oc create secret generic joczbox-runtime -n joczbox \
  --from-literal=OPENCODE_SERVER_PASSWORD='<value>'
bash deploy/phase1/create-sandbox.sh

# Or capture a generated one from a running sandbox:
bash deploy/phase1/capture-runtime-secret.sh
```

`GH_TOKEN` follows the same path through Secret `joczbox-gh`. The Zellij web
token cannot be pinned (no import path) and is generated per start.

## Known constraints

- Phase 1 uses port-forward only; Service/Route is Phase 2.
- The workspace is the OpenShell managed workspace (2 GiB default); the
  Hypershell size knob is deferred.
- Dewey runs in-container with the lab embedding model; egress is limited to
  `10.0.0.20:11434`/`:8080` for the three named binaries.
- `GH_TOKEN` and the OpenCode/zellij tokens are not baked into the image.
  `create-sandbox.sh` already consumes `joczbox-runtime`/`joczbox-gh` via
  `--env-from` when they exist; neither Secret exists in `joczbox` yet.


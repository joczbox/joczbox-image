# oczjflow in the OpenShell Sandbox

This directory adapts the org-centric Zellij workflow (`oczjflow`) to the
OpenShell Kubernetes sandbox. The local workflow assumes `<workspace>/...`, GitHub
network access, and a terminal Zellij client; the sandbox uses `/sandbox/...`,
a minimal egress allowlist, and the Zellij **web** client.

## What was missing (and is now provided)

| Local oczjflow expectation | Sandbox before | Remediation |
|---|---|---|
| `jq` for tabs/pane capture/worktrees | missing | `jq` in the image (dnf); `/sandbox/bin/jq` + libs in the live sandbox |
| `oczjflow` CLI and AGENTS.md template | absent | `opencode-kit/oczjflow` baked at `/usr/local/share/uf/oczjflow`, `oczjflow` on PATH |
| `<workspace>/src/<host>/<org>` | no org root | `/sandbox/src/<host>/<org>` (`OCZJFLOW_SRC_ROOT`) |
| `<workspace>/worktrees/<host>/<org>` | none | `/sandbox/worktrees/<host>/<org>` (`OCZJFLOW_WORKTREE_ROOT`) |
| GitHub clones | egress blocked | `sync-repo.sh` streams a host `git bundle` into `/sandbox/src` |
| Session `<host>:<org>` with per-repo tabs | ad-hoc web session, no tabs | `bootstrap-org.sh` runs the adapted `oczjflow init/tabs` against the web session |
| `opencode.json` `worktree.directory` | absent | org-root `opencode.json` written by `oczjflow init` |
| Per-repo OpenCode project for `/worktrees` | only `/sandbox` and `/sandbox/home` projects | open the repo once (web UI or a `run --server` in its tab); `oczjflow worktrees` then refreshes/lists |
| `session-env.sh` on PATH | no `/sandbox/bin` | adapted template prepends `/sandbox/bin` |

## Bootstrap an org

1. **Create a Zellij session in the web UI**, then rename it once (the UI
   generates names like `kind-peach`; a CLI-created session is not
   web-shareable in zellij 0.46):

   ```sh
   zellij --session kind-peach action rename-session github.com:joczbox
   ```

   Or keep the generated name and set `OCZJFLOW_SESSION` to it.

2. **Sync the repositories** from the host (GitHub is not reachable from the
   sandbox):

   ```sh
   bash deploy/sandbox/sync-repo.sh github.com/joczbox containerfile
   ```

3. **Bootstrap the org** (AGENTS.md, session-env, opencode.json, tabs):

   ```sh
   bash deploy/sandbox/bootstrap-org.sh github.com/joczbox sandbox-1 \
     github.com:joczbox
   ```

4. **Open a repo in OpenCode once** so it becomes a project (the web UI can
   open the directory; alternatively run the CLI in that tab, which registers
   the project even if its stream errors):

   ```sh
   cd /sandbox/src/github.com/joczbox/containerfile
   opencode run --server http://127.0.0.1:15000 \
     --model lab/ISTA-DASLab/Qwen3.8-27B-GSQ-RCO-GGUF:IQ3_S "hi"
   ```

5. **Worktrees** live at `/sandbox/worktrees/<host>/<org>/<repo>-<role>`:

   ```sh
   git -C /sandbox/src/github.com/joczbox/containerfile \
     worktree add /sandbox/worktrees/github.com/joczbox/containerfile-fix -b fix
   bash deploy/sandbox/bootstrap-org.sh github.com/joczbox   # re-init
   # inside the sandbox (PATH=/sandbox/bin):
   oczjflow worktrees github.com/joczbox
   ```

   The OpenCode `/worktrees` view is per project; use a repo-rooted session.

## Project selection (important)

Sandbox creation does **not** set an OpenCode project. The image `WORKDIR` is
`/sandbox`, so the service starts with `/sandbox` as its default project. That
is the workspace volume root: it is not a git repository, has no `AGENTS.md`,
and shows no worktrees.

The project is selected **after** creation by opening a directory:

- **Web UI** — the project/directory picker opens a project for a directory
  (the SPA calls `openProjectNewSession(server, directory)`).
- **CLI** — `opencode <directory>` or `--directory`; a one-time
  `opencode run --server http://127.0.0.1:15000 …` from the directory also
  registers it (the CLI may print an h2 stream error after registering; the
  project is still added).
- Once registered, `/api/project` lists it and the **active** project supplies
  the session context: its `AGENTS.md` and its `opencode.json`
  (`worktree.directory`).

Current sandbox projects:

```text
/sandbox                                                  default (not git, no AGENTS.md)
/sandbox/home
/sandbox/src/github.com/joczbox                     org root (active; loads AGENTS.md)
/sandbox/src/github.com/joczbox/containerfile       repo (git; shows worktrees)
```

For a new workspace: sync the repos, open the **org root** once (to load the
oczjflow AGENTS.md) and each **repo** once (for the worktree view). A future
`OPENCODE_PROJECT_DIR` create option would set the initial project, but the
directory must exist when the service starts.

## Pre-populating code (init containers vs. seed volume)

**A user-defined init container is not available.** The OpenShell Kubernetes
driver generates the workload pod (with its own trusted bootstrap init
container) and exposes only a narrow `driver_config`:

- pod: `node_selector`, `runtime_class_name`, `tolerations`,
  `priority_class_name`
- agent container: `resources`, `volume_mounts`
- volumes: existing PVCs only (`persistent_volume_claim.claim_name`,
  `read_only`)

The config uses `deny_unknown_fields`, so `initContainers` or arbitrary pod
spec fields are rejected. The gateway also has `allow_driver_config = false`;
`--driver-config-json` is disabled until the administrator enables it in the
gateway config (`[openshell.drivers.kubernetes] allow_driver_config = true`,
then restart the gateway). The Hypershell/Helm config may reconcile it.

### Supported alternative: a read-only seed PVC

Mount a pre-populated PVC into the agent at `/seed` and let the entrypoint run
it before OpenCode starts:

```json
{
  "kubernetes": {
    "volumes": [
      { "name": "seed", "persistent_volume_claim": { "claim_name": "uf-seed", "read_only": true } }
    ],
    "containers": {
      "agent": {
        "volume_mounts": [
          { "name": "seed", "mount_path": "/seed", "read_only": true }
        ]
      }
    }
  }
}
```

```sh
openshell sandbox create --from <image> --name sandbox-1 \
  --driver-config-json '<json above>' -- /usr/local/bin/k8s-entrypoint.sh
```

The entrypoint already implements the hook: if `/seed/seed.sh` exists it runs
it (logging to `/sandbox/seed.log`), or it copies `/seed/workspace/.` into
`/sandbox/` as a fallback. Typical `seed.sh` content:

```sh
#!/bin/sh
set -eu
mkdir -p /sandbox/src/github.com/joczbox
cp -a /seed/containerfile /sandbox/src/github.com/joczbox/
```

The seed PVC lives in the sandbox namespace
(`openshell-example-default`) and can be populated by a Job, CI, or a
snapshot. Because the driver config can mount any PVC in that namespace,
enabling `allow_driver_config` is an administrative trust decision.

### Other options

- Bake public/template code into the image (no private repos).
- Sync after start (current path): `deploy/sandbox/sync-repo.sh` or
  `openshell sandbox upload`; no init container required.
- For a true init container, use the Phase 3 StatefulSet + retained PVC path
  (T101), which gives full pod-spec control at the cost of the managed
  OpenShell sandbox.

## Test repositories (joczbox/joczbox-image and -1)

The test workspace is `github.com/joczbox`:

```sh
# Token comes from Secret joczbox-gh / the org gh.env; egress is the minimal
# GitHub rule in scripts/k8s-sandbox-policy.yaml.
gh repo clone joczbox/joczbox-image /sandbox/src/github.com/joczbox/fs-scratch-0
gh repo clone joczbox/joczbox-operator /sandbox/src/github.com/joczbox/fs-scratch-1

export OCZJFLOW_SRC_ROOT=/sandbox/src OCZJFLOW_WORKTREE_ROOT=/sandbox/worktrees
export OCZJFLOW_SESSION=github.com:joczbox
oczjflow init github.com/joczbox
oczjflow tabs github.com/joczbox   # OCZJFLOW_ALLOW_DETACHED=1 if no web session
```

- Session `github.com:joczbox` with `organization`, `fs-scratch-0`, and
  `fs-scratch-1` tabs (created detached; open it in the web UI, or create a
  web session and rename).
- Both repos are registered as OpenCode projects and have worktrees under
  `/sandbox/worktrees/github.com/joczbox/*-test`; `oczjflow worktrees
  github.com/joczbox` lists them.
- `fs-scratch-0` is Go (`go test ./...` passes). `fs-scratch-1` is C and needs
  `gcc`/`make`; the image now installs them (build14). The live `sandbox-1`
  predates that build.
- `gh auth setup-git` is run by `session-env.sh` so `git fetch`/`push` use the
  session token.
- Smoke: `bash deploy/smoke.sh sandbox-1 github.com/joczbox`.

## What does not map cleanly to OpenShift/OpenShell

1. **Host mounts and paths** — `<workspace>/src`, `<workspace>/worktrees`, `/home`, host
   UIDs, and host keyrings do not exist; the sandbox uses `/sandbox/...` and an
   arbitrary UID.
2. **GitHub/GitLab egress** — the sandbox allowlist is `10.0.0.20:11434` and
   `:8080`. Clones, `gh`, and `git fetch` to public hosts are blocked. Use
   `sync-repo.sh` (bundles) or extend the egress policy deliberately.
3. **GitHub token contract** — `.opencode/tmp/gh.env` + `GH_CONFIG_DIR` works
   for host `gh`, but `gh` has no network path in the sandbox; `GH_TOKEN` is
   supplied via a Kubernetes Secret (`joczbox-gh`) instead.
4. **Terminal Zellij attach** — there is no terminal client; the web client is
   the only UI. CLI-created sessions are not web-shareable; create in the UI
   and rename. `zellij attach --create-background` is not usable.
5. **Session naming** — the web UI generates `adjective-noun` names; the
   canonical `<host>:<org>` name requires a one-time rename (or
   `OCZJFLOW_SESSION`).
6. **Per-repo OpenCode TUI/projects** — a single OpenCode service is rooted at
   `/sandbox`. Repo projects must be opened once; the org-rooted session shows
   no worktrees. The local workflow's per-repo TUI is replaced by web projects.
7. **Cluster admin commands** — `oc login`, `kubectl`, kubeconfig, and token
   refresh do not belong in the workspace; they are host-side operations (and
   the `okd` runner token expires every ~5 minutes).
8. **Local services/tooling** — systemd user services, podman/docker, desktop
   keyrings, host file watching, and the local `opencode` TUI are unavailable.
9. **Persistence** — `/tmp` (Zellij live sessions) is ephemeral; only
   `/sandbox` (OpenCode DB, caches, repos, worktrees) is on the managed
   workspace volume, and that volume is per-sandbox until T110/T101 land.
10. **Zellij web sharing** — a session must be created by the web server;
    `zellij action new-tab` works against it, but a CLI-created session
    reconnect-loops.

## Notes

- The image installs `jq` and `oczjflow` (`/usr/local/bin/oczjflow`); the live
  sandbox uses `/sandbox/bin` because `/usr` is read-only under the policy.
- `oczjflow init` preserves foreign content outside its ownership markers, and
  `opencode.json` is only created/set when the worktree directory is absent.
- Re-run `bootstrap-org.sh` after adding a repo; re-run `oczjflow worktrees`
  after external `git worktree add|move|remove`.

## Allowing egress to a URL

Egress is deny-by-default and enforced per binary: a host is reachable only if
it appears in `scripts/k8s-sandbox-policy.yaml` under `network_policies` with
the binaries that may connect. An empty `binaries` list blocks everything.

Add a block (one entry per host; include redirect targets and asset CDNs, not
just the URL you typed):

```yaml
  freshnews:
    name: freshnews
    endpoints:
      - host: www.freshnews.org
        port: 443
      - host: freshnews.org
        port: 443
    binaries:
      - path: /usr/local/bin/opencode   # built-in fetch tool
      - path: /usr/bin/curl             # bash tool / diagnostics
```

Apply it to a **live** sandbox (no recreate, no workspace loss):

```sh
bash ../fullsend-ai/.opencode/scripts/gw-discover.sh   # refresh the okd token
openshell policy set --policy scripts/k8s-sandbox-policy.yaml <sandbox> --wait
openshell policy get <sandbox>                          # confirm the revision
```

New sandboxes pick the file up automatically via `create-sandbox.sh --policy`.

Verify from inside, and confirm an unlisted host is still refused:

```sh
openshell sandbox exec <sandbox> -- sh -c '
  curl -sS -o /dev/null -m 15 -w "%{http_code}\n" https://www.freshnews.org/
  curl -sS -o /dev/null -m 10 -w "%{http_code}\n" https://example.com/'   # 000 = blocked
```

Notes:

- Hostname endpoints require DNS from the sandbox; IPv4-only egress is fine as
  long as the host has an `A` record.
- The OpenCode binaries run their own HTTP client, so `/usr/local/bin/opencode`
  must be listed for `webfetch`-style tools — adding only `curl` covers the
  bash tool, not the agent's built-in fetch.
- A browser extension running in the **host** browser does not use sandbox
  egress at all; its page loads happen on your machine. Sandbox egress only
  matters for fetches performed by processes inside the sandbox.

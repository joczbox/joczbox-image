# Kubernetes / OpenShell plan (updated 2026-11-23)

Status: **Phases 0, 1, and 2 are complete**, migrated to the `joczbox` org and
namespace. Phase 1 runs in-cluster on the `okd` gateway (OpenShell
0.1.6-rhaiv.4): internal image, OpenShell sandbox with the PTY and egress
policies, in-container Dewey with the lab embedding model, and
zellij/OpenCode exposed on 8082/4096/15000 via port-forward. Phase 2 publishes
the OpenCode **service** at
`https://default--<sandbox>--svc.gw.example.com/` through
`openshell service expose` + an Envoy HTTPRoute; the web client (4096) is
local-forward only. Browser access is a one-time pairing link that installs a
session cookie, and the route rewrites `Origin` so authenticated writes succeed
(both mechanics are documented in `deploy/phase2/README.md`).

Phase 3 (operations/breadth) is next; see `docs/phase3-breakdown.md`. The
2026-11-21 review (`docs/project-review-2026-11-21.md`) is retained as a
point-in-time record; several of its findings have since been fixed.

## 0. Decisions (2026-11-21)

1. **OpenShell sandbox is required.** ✅ Implemented. The seccomp analysis shows
   the runtime is default-allow with targeted blocks and `getrandom` works; the
   earlier zellij failure was the static musl build. The image uses the **gnu**
   zellij build, no shim/gcc, and the cluster 0.1.6-rhaiv.4 probe passed.
2. **Workspace size is configurable, 2Gi default.** ⚠️ Partial. The managed
   workspace is 2 GiB (verified `2.0G` at `/sandbox`). The Hypershell size knob
   is still unidentified; the StatefulSet PVC fallback is deferred (T101), as is
   restart/persistence validation (T110, deliberately deferred).
3. **Phase 1 uses port-forward; Phase 2 uses a Service and Route.** ✅ Phase 1
   uses `openshell forward start -d` per port. Phase 2 uses
   `openshell service expose` + an Envoy `HTTPRoute` (a Kubernetes Service
   cannot reach the sandbox's isolated workload netns). Only the service port
   is routed; the web client cannot pair across hostnames. The route lives in
   the gateway namespace, is named per sandbox, and rewrites `Origin` because
   the service only accepts its own loopback origin.
4. **OpenShell auth refresh** ✅ implemented as `deploy/phase2/gateway.sh`
   (runs `gw-discover.sh` when `whoami` fails). A ~3-minute systemd timer is
   documented for unattended use.
5. **Relocate the toolchain** to `/usr/local/bin` or `/opt` and include it in
   the sandbox policy; drop `/home/dev` from the policy after relocation.
   ✅ Implemented: tools are in `/usr/local/bin`, the policy no longer grants
   `/home/dev`.
6. **Minimal egress allowlist:** `10.0.0.20:11434` for the embedding model and
   `10.0.0.20:8080` for the LLM; binaries `dewey` and `opencode`. No broader
   egress. ✅ Implemented in `scripts/k8s-sandbox-policy.yaml`
   (`network_policies.lab_inference`, plus `curl` for the entrypoint probe);
   verified and documented in `docs/openshell-egress-policy.md`. The gateway
   also offers a `fullsend-local-llm` provider profile for `10.0.0.20:8080`.
7. **Secrets in Kubernetes Secrets.** ⚠️ Partial. The OpenCode server password
   can be supplied through `OPENCODE_SERVER_PASSWORD` (Secret → `--env-from`);
   the zellij web token is created per start because the CLI has no import
   path. `GH_TOKEN` is not consumed yet. Vault/Valkey remains Phase 3+.
8. **amd64 only.** ✅ No multi-arch requirement; the getrandom shim is removed.

## 1. What was verified locally

- OpenShell gateway 0.1.7 (podman driver, mTLS, systemd user service).
- Image: `opencode-dev` base + gnu zellij 0.46.0 + OpenCode v2.3.2
  (checksum-verified) + supervisor.
- Zellij web on `127.0.0.1:8082` with a login token; a live `uf-sandbox`
  session.
- OpenCode v2.3.2: service (15000) + web client (4096); one-time pairing link;
  API Basic-auth password; service UI 200. Pairing verified end-to-end.
- `openshell forward start -d <port> <sandbox>` per port; create-time
  `--forward` is not repeatable.
- Probe (0.1.7 runtime): `getrandom`, `/dev/urandom`, `/dev/ptmx`,
  `TIOCSPTLCK`/`TIOCGPTN`, `posix_openpt`, `AF_UNIX`/`AF_INET`, `fork` all
  succeed; `clone3`→ENOSYS and `execveat+AT_EMPTY`→EPERM as designed.
- GNU zellij works **without** the getrandom shim (web server, token, session).

## 2. Seccomp conclusion

- The runtime filter is default-allow with targeted blocks; no `getrandom`
  block in the v0.1.6/v0.1.7 source. The static musl zellij was the failure;
  the gnu build is the remediation.
- **No seccomp patch is required.** Remove the shim and gcc; keep the PTY
  policy; relocate tools.
- Contingency (only if a future runtime blocks a needed syscall): patch
  `crates/openshell-sandbox` (seccomp/child/notify), build and publish the
  runtime image, and set `hypershell-controller` env
  `GATEWAY_SANDBOX_RUNTIME_IMAGE` (the gateway ConfigMap may be reconciled from
  it). See `docs/openshell-seccomp-analysis.md` for the exact files, current
  images, and requirements.
- Cluster probe (0.1.6-rhaiv.4): ✅ passed with the workspace policy —
  `getrandom`, `/dev/urandom`, `/dev/ptmx`, PTY ioctls, sockets, and `fork`
  succeed; `clone3`→`ENOSYS` and `execveat+AT_EMPTY`→`EPERM` as designed.

## 3. Target architecture

### Runtime

- **OpenShell sandbox (required)** using the Kubernetes driver. A plain pod is
  only a temporary development fallback if the sandbox is unavailable.
- Workspace container: zellij web (`8082`), OpenCode web client (`4096`), and
  the OpenCode service (`15000`, configurable); toolchain relocated to
  `/usr/local/bin`/`/opt`. OpenCode is configured with a `lab` provider at
  `http://10.0.0.20:8080/v1`. Zellij sessions are created from the web client;
  CLI-created sessions are not web-shareable in 0.46.
- Dewey runs **in-container** for Phase 1: `dewey serve --vault /sandbox
  --http 127.0.0.1:3333` (single writer); OpenCode MCP uses `type: remote`.
  A separate sidecar remains a deferred option (T102).
- Replicator: local stdio MCP (`replicator serve`) in `opencode.json`, backed
  by `replicator setup`. The UF OpenCode kit (commands, agents, skills, plugins)
  is installed globally, with a project `.specify` tree for the speckit
  commands.

### Org workflow (oczjflow) in the sandbox

- Workspace layout: `/sandbox/src/<host>/<org>` for clones and
  `/sandbox/worktrees/<host>/<org>` for worktrees (adapted from `<workspace>/...`).
- `oczjflow` is installed in the image with `OCZJFLOW_SRC_ROOT`/
  `OCZJFLOW_WORKTREE_ROOT`/`OCZJFLOW_SESSION` overrides; `jq` is installed.
- The Zellij session must be created in the web UI and renamed to
  `<host>:<org>` (`zellij action rename-session`); CLI-created sessions are not
  web-shareable in 0.46. Tabs are then created per repo by `oczjflow tabs`.
- Public git egress is blocked, so repos are synced as host git bundles
  (`deploy/sandbox/sync-repo.sh`).
- OpenCode repo projects must be opened once; the `/worktrees` view is per
  project. `opencode.json` at the org root sets `worktree.directory`.
- Host-only requirements (see `deploy/sandbox/README.md` for the full list):
  `<workspace>` mounts, GitHub/GitLab network, `gh` keyring, terminal Zellij attach,
  per-repo OpenCode TUI, `oc`/kubeconfig, and durable `/tmp`.

### Workspace and storage

- Phase 1 uses the OpenShell **managed workspace**, verified at 2 GiB
  (`/sandbox`, XFS).
- Native size configuration (community CR
  `spec.sandbox.workspaceStorageSize`) and the StatefulSet PVC fallback
  (`storageClassName: lvms-vg-md127-retained`, snapshots via
  `lvms-vg-md127-1`) are deferred (T101); restart/persistence validation is
  deferred (T110).
- Data-only persistence: workspace, OpenCode `opencode.db`, Zellij cache;
  HOME subPaths; tools outside HOME.

### OpenCode access

- Phase 1: `oc port-forward` / `openshell forward` for 8082, 4096, 15000.
- Phase 2: Route for the **service**; the pairing link targets the externally
  reachable service URL (`OPENCODE_PAIR_URL`, rewritten by `k8s-pair`). Opening
  the link sets the `opencode_session_<port>` cookie. The service rejects
  anonymous `/api/*` (401), and non-GET calls additionally require the route's
  `Origin` rewrite. The web client stays on a local forward until single-origin
  routing or an authenticating relay exists.
- Pairing links are one-time/5 minutes: provide an on-demand `k8s-pair` action;
  no long-lived pairing token.
- WebSocket/SSE timeouts on the Routes.

### Secrets and egress

- Kubernetes Secrets: `GH_TOKEN`; OpenCode API password (supply via
  `OPENCODE_SERVER_PASSWORD` + `sandbox create --env-from`; otherwise generated
  per start); Zellij web token (created per start; the CLI has no import path,
  so it remains a rotation).
- Vault/Valkey later (Phase 3+); the cluster already has a Vault credential
  driver for OpenShell.
- Egress allowlist (✅ implemented): `10.0.0.20:11434` (embeddings) and
  `10.0.0.20:8080` (LLM); binaries `dewey`, `opencode`, `curl`. A second,
  minimal GitHub rule (`github.com`, `api.github.com`, `codeload.github.com`;
  binaries `git`, `git-remote-http`, `gh`, `curl`) supports cloning org repos
  once a token Secret exists. Additional per-URL policies (for example
  `freshnews`) are added the same way; see `docs/openshell-egress-policy.md`
  and `deploy/sandbox/README.md`.
- Images built via the internal registry BuildConfig; arbitrary-UID compatible;
  amd64 only.

## 4. Phases

1. **Phase 0 (done):** local OpenShell sandbox, zellij web, OpenCode v2.3.2
   pairing, forwards, seccomp probe.
2. **Phase 1 (done) — in-cluster, port-forward:** BuildConfig image, OpenShell
   sandbox with the PTY + egress policies, managed 2 GiB workspace, in-container
   Dewey with the lab embedding model, tool relocation, `openshell forward`
   8082/4096/15000; cluster probe; pairing at `127.0.0.1:15000`.
3. **Phase 2 (done, with follow-ups) — remote access:** `openshell service
   expose` for 15000 plus an Envoy HTTPRoute under `*.gw.example.com` in the
   gateway namespace (per-sandbox name, `Origin` rewrite); cookie pairing via
   the external pairing URL; CORS; streaming timeout policy; gateway token
   refresh wrapper. The gateway `server_sans` wildcard patch is applied by
   `deploy/phase2/enable-service-domain.sh`. Follow-ups: project provisioning
   (T120), proxy auth for API clients (T122), Zellij session lifecycle (T123),
   base-domain persistence (T124), refresh without `oc` (T125), seed/pre-population
   (T121), image rollout (T128), observability (T129), multi-project (T131),
   security review (T132), smoke/e2e (T133).
4. **Phase 3 — operations and breadth:** per-org workspaces, backups, quotas,
   Vault/Valkey, pinned CI images, multi-org lifecycle; break this down further
   before starting.

## 5. Outstanding items (reconciled 2026-11-23)

Closed since the previous revision:

- ~~Cluster seccomp probe on 0.1.6-rhaiv.4~~ — passed (T016).
- ~~Egress profile for `10.0.0.20:11434`/`8080`~~ — implemented and verified
  (T029, `docs/openshell-egress-policy.md`).
- ~~Tool relocation and shim removal~~ — implemented.
- ~~HTTPRoute in the sandbox namespace~~ — moved to the gateway namespace; the
  sandbox-namespace copy produced `ResolvedRefs=False` and HTTP 500.
- ~~Shared route name~~ — routes are now `<sandbox>-services`, so sandboxes
  coexist.
- ~~Public pairing assumed broken~~ — pairing works through `strip` because the
  session is a cookie; writes needed the route `Origin` rewrite (not
  `bearer-passthrough`).
- ~~ripgrep missing~~ — added to the image; smoke asserts `rg` resolves and runs.

Still open (IDs are the Phase 1 deferred tasks unless noted):

1. Workspace-size knob and StatefulSet/PVC fallback (T101); restart/persistence
   validation (T110). The workspace PVC is per sandbox, 2 GiB RWO
   (`lvms-vg-md127-1`, `reclaim=Delete`); `/tmp` (Zellij sessions) is ephemeral.
2. Phase 2 follow-ups: project provisioning (T120), seed/pre-population (T121),
   authenticating relay / single-origin routing for the web client (T122; the
   service API itself is reachable and authenticated), Zellij session lifecycle (T123),
   base-domain persistence (T124), auth refresh without `oc` (T125),
   repo-supply decision (T126), persistence/backup (T127), image rollout (T128),
   observability (T129), OpenCode h2 transport (T130), multi-project (T131),
   security review (T132), smoke/e2e (T133), kit/tool pinning (T134).
3. `GH_TOKEN` Secret value (T026); wiring is in place.
4. Model-catalog/provider configuration and egress (T111).
5. Multi-arch validation (T112, only if a non-amd64 target appears).
6. Phase 3 breakdown (Vault/Valkey T108, backups, quotas, multi-org) — see
   `docs/phase3-breakdown.md` and the review.

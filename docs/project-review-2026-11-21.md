# Project Review — Phase 0/1/2 vs Specification, Plan, and Tasks

Date: 2026-11-21
Branch: `002-phase1-cluster-sandbox`
Live sandbox: `uf-phase1` (Ready, created 2026-11-21 14:08)
Live image: `uf-workspace@sha256:2a882442…` (patched in place)
Current image stream: `uf-workspace@sha256:b8d67431…`
Latest commit: `310dfb6` (seed-volume hook; not yet in an image)

> **Historical record.** This review describes the `unbound-force` workspace as
> it stood on 2026-11-21, before the `joczbox` migration. Do not read the
> sandbox/image/commit identifiers below as current.
>
> Status update (2026-11-23):
>
> - Migrated to `joczbox`: namespace `joczbox`, image `joczbox-image`
>   (`a8af12f5…`), live sandbox `sandbox-3`; `uf-phase1` predates all of this.
> - Fixed since the review: HTTPRoute placement (gateway namespace), per-sandbox
>   route names, public browser auth (cookie pairing works through `strip`;
>   writes needed a route `Origin` rewrite — `bearer-passthrough` is not the
>   fix), ripgrep, smoke coverage for `rg`, live egress updates (`policy set`).
> - Still open, as described here: T101/T110 persistence, Vault/secrets
>   (T103/T108), single-origin routing or a relay for the 4096 web client,
>   gateway token refresh without `oc`, project provisioning/bootstrap, image
>   rollout/versioning, observability/CI, multi-org lifecycle.
> - `joczbox-runtime` and `joczbox-gh` do not exist, so the OpenCode password
>   rotates per sandbox start and GitHub access inside the sandbox is
>   unauthenticated (the wiring in `create-sandbox.sh` is in place).


## 1. Phase status

| Phase | Status | Evidence |
|---|---|---|
| Phase 0 — local sandbox | ✅ Complete | Local no-shim image, zellij web, OpenCode v2.3.2 pairing, seccomp probe |
| Phase 1 — in-cluster, port-forward | ✅ Complete except deferred items | Sandbox Ready, 8082/4096/15000, Dewey embeddings, probe passed, 2 GiB workspace |
| Phase 2 — remote access | ✅ Implemented (with documented limits) | `openshell service expose` + HTTPRoute, external pairing URL, CORS, timeout policy, gateway refresh wrapper |
| Org workflow (oczjflow) | ✅ Adapted and verified | `/sandbox/src` + `/sandbox/worktrees`, jq/oczjflow, session rename/tabs, AGENTS.md, repo project, worktree refresh/list |
| Phase 3 — operations/breadth | ⏸ Not started | `docs/phase3-breakdown.md`; new requirements below need to be folded in |

## 2. Phase 1 specification compliance

| Requirement | Status | Notes |
|---|---|---|
| FR-001 image build/publish | ✅ | Current `b8d67431`; live `2a882442` |
| FR-002 image contents | ✅ | gnu zellij 0.46, OpenCode 2.3.2, tools `/usr/local/bin`, no shim/gcc |
| FR-003 image pull | ✅ | `system:image-puller` in both gateway namespaces |
| FR-004 sandbox + policy + entrypoint | ✅ | Ready; PTY/egress policy; `k8s-entrypoint.sh` |
| FR-005 zellij web / sessions | ✅ | Web-created sessions; CLI sessions not shareable (renamed) |
| FR-006 OpenCode service/web/pairing | ✅ | 15000/4096; one-time links |
| FR-007 port-forward surfaces | ✅ | 8082/4096/15000 (plus Phase 2 HTTPS) |
| FR-008 2 GiB configurable | ⚠️ Partial | 2 GiB verified (`workspace-uf-phase1`, RWO, `lvms-vg-md127-1`); size knob/PVC fallback is T101 |
| FR-009 secrets | ⚠️ Partial | OpenCode password from Secret; zellij token per-start (no import); GH_TOKEN wiring done, value missing (T026) |
| FR-010 policy paths/PTY | ✅ | `/usr/local/share/uf` used (policy allows `/usr`, not `/opt`) |
| FR-011 amd64 | ✅ | Single-node amd64 |
| FR-012 Dewey/egress | ✅ | Embeddings via `10.0.0.20:11434`; LLM `:8080`; binary-identity rules |
| FR-013 cluster probe | ✅ | Matches 0.1.7 baseline; no seccomp patch |
| FR-014 non-root/no secrets | ✅ | Arbitrary UID; no baked credentials |
| FR-015 deferred investigations | ✅ | Second pass completed; remaining items tracked |
| FR-016 UF kit + MCPs | ✅ | 43 commands (13 uf/10 speckit/4 opsx), 21 agents, 16 skills, 4 plugins; Dewey + Replicator connected |
| FR-017 oczjflow workspace | ✅ | `/sandbox/src`, `/sandbox/worktrees`, jq/oczjflow, tabs, worktree config, bundle sync |

Success criteria: SC-001–005, SC-007, SC-008 pass. **SC-006 is partial**: the workspace reports 2 GiB, but restart/persistence is still unverified (T110), and the PVC is per-sandbox with `reclaim=Delete`.

## 3. Remaining tasks from Phases 0/1/2

| ID | Task | Status | Why it remains |
|---|---|---|---|
| T026 | `GH_TOKEN` Secret value | ⚠️ Wiring only | `create-sandbox.sh` passes `uf-phase1-gh` with `--env-from`; no token supplied |
| T034 | Teardown sandbox/forwards | ⏸ Not run | Intentionally left running; `deploy/phase1/teardown.sh` |
| T101 | Managed-workspace size knob / StatefulSet+PVC fallback | ⏳ Open | 2 GiB works; no configurable size or retained fallback |
| T102 | Dewey sidecar vs in-container | ⏳ Open (egress done) | In-container works; placement decision deferred |
| T110 | Restart/persistence + reindex | ⏸ Deliberately deferred | PVC is per-sandbox, `reclaim=Delete`; `/tmp` is ephemeral |
| T111 | Model catalog/provider egress | ⏳ Open | Lab model configured; `models.opencode.ai` still blocked/not needed |
| T112 | Multi-arch validation | ⏳ Open | amd64 only by decision |
| T108 | Vault/Valkey | Phase 3 | In `docs/phase3-breakdown.md` |

Phase 0 has no remaining tasks. Phase 2's planned items (T105/T106/T107, WS/SSE timeouts) are done, but the implementation surfaced follow-ups in §5.

## 4. What is actually live now

- `uf-phase1` Ready; services `web` (4096) and `svc` (15000) exposed at
  `https://default--uf-phase1--{web,svc}.gw.example.com/`.
- Zellij session `github.com:unbound-force` with `organization` and
  `containerfile` tabs; session was renamed from the web-generated `kind-peach`.
- OpenCode: lab provider (`lab/ISTA-DASLab/Qwen3.8-27B-GSQ-RCO-GGUF:IQ3_S`),
  Dewey + Replicator MCP connected, 43 commands/21 agents/16 skills/4 plugins.
- Org workspace: `/sandbox/src/github.com/unbound-force` with `AGENTS.md`,
  `opencode.json` (`worktree.directory`), `containerfile` clone, and a
  `containerfile-test` worktree; `/api/worktree` and `oczjflow worktrees` list it.
- Projects registered: `/sandbox` (default), `/sandbox/home`, the org root, and
  the repo. Project selection is still manual.
- Workspace PVC `workspace-uf-phase1`: 2 GiB, RWO, `lvms-vg-md127-1`, PV
  `pvc-a9f7d8ac…`, `reclaim=Delete`. `/tmp` is ephemeral; OpenCode DB (5.6 MB)
  and Zellij cache (852 KB) are on `/sandbox`.

## 5. New requirements learned (to fold into later phases)

| ID | Requirement | Why / evidence | Phase |
|---|---|---|---|
| R1 | Automatic OpenCode project provisioning | Default project is `/sandbox` (non-git, no AGENTS.md); org/repo must be opened manually. Add `OPENCODE_PROJECT_DIR` and/or register the org/repo at bootstrap | 2 follow-up / 3 |
| R2 | Pre-population path: seed PVC / init-container alternative | `driver_config` exposes no init containers; it supports existing PVC mounts only. Seed hook added; needs `allow_driver_config` + RBAC/trust | 3 |
| R3 | Service-proxy authentication for API clients | Proxy strips `Authorization`; `bearer-passthrough` rejects Basic. Pairing works; Basic/API clients need an authenticating relay | 3 |
| R4 | Zellij web session lifecycle | CLI sessions are not web-shareable; names are generated. Need canonical rename/automation, and session persistence/resume | 2 follow-up / 3 |
| R5 | Persist the gateway service base domain | `server_sans` wildcard patch is Helm-managed; upstream Hypershell should derive it from `GATEWAY_API_BASE_DOMAIN`; cert/SAN review | 3 |
| R6 | `okd` auth refresh without `oc` | `gw-discover.sh` needs `oc`; a failed refresh corrupted gateway metadata (repaired). Add a Keycloak client-credentials/refresh-token path and metadata recovery | 2 follow-up / 3 |
| R7 | Offline/controlled repo supply | Public git egress blocked; bundles work. Decide whether to allow `github.com` egress or keep bundles; GH token/Secret path | 3 |
| R8 | Persistence and backup/restore | PVC per sandbox, `reclaim=Delete`, `/tmp` ephemeral; T110/T101. Add snapshots/backups and a restore drill | 3 |
| R9 | Image size / startup budget | 6.5 GB image, ~6–7 min builds, slow first pull; live sandbox is older than the stream. Slim/prepull/rollout plan | 3 |
| R10 | Observability and drift detection | Gateway config drift, proxy 5xx, token expiry, metadata corruption, MCP/commands, PVC health | 3 |
| R11 | OpenCode CLI/service transport quirk | `opencode run --server` can fail with an h2 reset while still registering the project; web UI is reliable. Investigate HTTP/1.1/proxy behavior | 3 |
| R12 | Multi-project / multi-org registry | One service, many projects; per-repo worktrees; per-org sandboxes and tabs | 3 |
| R13 | Security review of new trust points | `allow_driver_config` (any PVC in the sandbox namespace), seed PVC, exposed service auth, gh token | 3 |
| R14 | Automated smoke/e2e | Current validation is manual (surfaces, MCP, commands, projects, worktrees, egress) | 3 |
| R15 | Live image lifecycle | The running sandbox is on `2a882442`; current stream `b8d67431`; the seed hook `310dfb6` is unbuilt. Define rebuild/recreate/rollout | 3 |
| R16 | Kit/oczjflow version pinning | Kit is now tracked, but UF tools/openspec inherit `dev`/2.0.0 from the base; pin/refresh process (T109) | 3 |

## 6. Phase 3 updates

`docs/phase3-breakdown.md` now includes the new workstreams: project
provisioning (R1), seed/pre-population (R2), proxy/auth (R3/R6), Zellij session
lifecycle (R4), gateway domain persistence (R5), repo supply (R7),
persistence/backup (R8), image/startup (R9/R15), observability/automation
(R10/R14), multi-project (R12), security (R13), and kit pinning (R16).

## 7. Operational notes

- `oc` is authenticated again and `gw-discover.sh` refreshes the `okd` gateway
  token; the metadata is healthy.
- The live sandbox is patched in place; a recreate will use the current image
  stream but will lose `/tmp` (Zellij sessions) and the current worktree test.
  The PVC is deleted on sandbox deletion (`reclaim=Delete`).
- Rebuild after `310dfb6` is required for the seed hook to be available in new
  sandboxes.

## 8. Update — Phase 2 completion with the test repositories

The supplied GH token and the two FullSend test repositories were wired in:

- Secret `uf-phase1-gh` created; `gh.env` in both orgs (mode 600);
  `gh auth status`, `gh repo clone`, and `gh auth setup-git` + `git fetch`
  verified.
- Minimal GitHub egress added (`github.com`, `api.github.com`,
  `codeload.github.com`; binaries `git`, `git-remote-http`, `gh`, `curl`).
  Bundles remain the offline fallback (T126 decided and done).
- `RoddieKieley/fs-scratch-0` (Go) and `fs-scratch-1` (C) cloned into
  `/sandbox/src/github.com/RoddieKieley`; AGENTS.md, `session-env.sh`,
  `opencode.json`, the `github.com:RoddieKieley` session/tabs, both OpenCode
  projects, and `*-test` worktrees are in place. `fs-scratch-0` tests pass.
- `deploy/smoke.sh` passes for `uf-phase1` / `github.com:RoddieKieley`
  (surfaces, MCPs, commands, project, worktree, egress, session/tabs, tools).
- T120 (`OPENCODE_PROJECT_DIR`) implemented; T026/T126/T131/T133 done.
- R17 (C toolchain) verified: build14 (`b2fd1681`) has gcc 14.3.1 / make 4.4.1;
  `make` built `fs-scratch-1` and `go test` passed in a fresh sandbox. The live
  `uf-phase1` predates build14.
- R18 (plugin dependencies): the UF plugins need `node_modules`; without them
  OpenCode rejects the config (plugins + MCP) and `mcp list` shows none. The
  image now installs them (build15); `dewey` and `replicator` connect.
- Build15 (`79f37ac49c0e`) carries the seed hook (`/seed`), the project-dir
  `cd`, gcc/make, and the plugin `node_modules`; a fresh sandbox verified both
  MCPs, the C build (`Hello C World!`), and the Go tests. The live `uf-phase1`
  remains on `2a882442`.

Still open: T101, T102, T110, T111, T112, T108; Phase 2/3 follow-ups T121,
T122, T123, T124, T125, T127, T129, T130, T132, T134. The RoddieKieley session
was created detached; web-client attach should be verified (if it reconnects,
create a session in the UI and rename it).

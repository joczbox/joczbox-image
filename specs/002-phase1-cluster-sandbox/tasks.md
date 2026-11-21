# Tasks: Phase 1 — In-Cluster OpenShell Workspace Sandbox

**Input**: Design documents from `/specs/002-phase1-cluster-sandbox/`
**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/, quickstart.md

**Tests**: Infrastructure validation is the test suite (image smoke, sandbox
Ready, web surfaces, pairing, cluster probe). No unit tests.

**Organization**: First-pass tasks are grouped by user story; non-blocking
investigations are deferred to the Second Pass section at the end.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: can run in parallel (different files, no dependencies)
- **[Story]**: US1..US6; omitted for setup/foundational/polish
- Paths are relative to the worktree root.

## Phase 1: Setup

- [x] T001 [P] Create `deploy/phase1/README.md` with the Phase 1 runbook and directory layout.
- [x] T002 [P] Create `deploy/phase1/namespace.yaml` for `uf-workspaces`.
- [x] T003 [P] Create `deploy/phase1/buildconfig.yaml` (binary Docker BuildConfig + ImageStream `uf-workspace:latest`).
- [x] T004 [P] Create `deploy/phase1/image-pull-rolebinding.yaml` (`system:image-puller` for the sandbox SA; placeholder namespace/SA to verify).
- [x] T005 [P] Create `deploy/phase1/secrets.example.yaml` (`uf-phase1-gh`, `GH_TOKEN`; future token keys).
- [x] T006 [P] Create `deploy/phase1/probe/probe.go` (static Go syscall probe: getrandom, /dev/urandom, /dev/ptmx, TIOCSPTLCK/TIOCGPTN, sockets, fork, clone3, execveat+AT_EMPTY).
- [x] T007 [P] Create `deploy/phase1/probe/run-probe.sh` (create minimal sandbox, upload static probe, exec, delete).
- [x] T008 Update `scripts/k8s-entrypoint.sh` to start in-container Dewey (`dewey serve --vault /sandbox --http 127.0.0.1:3333`) and write the OpenCode MCP config (`dewey` remote).
- [x] T009 Create `deploy/phase1/build.sh` (`oc apply` namespace/buildconfig; `oc start-build --from-dir=. --follow`; print istag).
- [x] T010 Create `deploy/phase1/create-sandbox.sh` (`openshell sandbox create` from the internal image with `scripts/k8s-sandbox-policy.yaml` and `k8s-entrypoint.sh`).
- [x] T011 Create `deploy/phase1/forward.sh` (forwards 8082/4096/15000; print tokens and the `k8s-pair` command).
- [x] T012 Create `deploy/phase1/teardown.sh` (stop forwards; delete the sandbox).

## Phase 2: Foundational (blocking)

- [x] T013 Apply the namespace and BuildConfig; start the image build via `deploy/phase1/build.sh` and wait for completion.
- [x] T014 Verify the internal image/istag (`oc get istag -n uf-workspaces uf-workspace:latest`) and record the digest.
- [x] T015 Discover the OpenShell sandbox service account/namespace (`oc get sa -A | grep openshell`); apply `deploy/phase1/image-pull-rolebinding.yaml` (or record the pull-secret fallback).
- [x] T016 Run the cluster static probe via `deploy/phase1/probe/run-probe.sh` on the `okd` gateway (0.1.6-rhaiv.4); record results.

**Checkpoint**: the image is pullable and the cluster seccomp behavior is known.

## Phase 3: US1 — Publish the workspace image (P1)

- [x] T017 [US1] Build/publish the workspace image to the internal registry (depends T013).
- [x] T018 [US1] Verify the image reference/digest and that the base/tool inputs resolved (build log).

## Phase 4: US2 — Run the workspace sandbox (P1)

- [x] T019 [US2] Create the OpenShell sandbox via `deploy/phase1/create-sandbox.sh` (image + policy + entrypoint).
- [x] T020 [US2] Verify `openshell sandbox get uf-phase1` is `Ready`; check the entrypoint logs and `/usr/local/bin` tool resolution; confirm no `/home/dev` dependency.
- [x] T021 [US2] Verify the in-container Dewey process and the OpenCode MCP config are present (`/sandbox/dewey.log`, `$XDG_CONFIG_HOME/opencode/opencode.json`).
  - **Extended (2026-11-21):** `opencode mcp list` reports `dewey connected` and `replicator connected`. The UF kit (43 commands, 21 agents, 16 skills, 4 plugins) is installed globally, `/sandbox/.specify` is present, and the lab LLM provider is configured.

## Phase 5: US3 — Port-forward surfaces and pairing (P1)

- [x] T022 [US3] Run `deploy/phase1/forward.sh` and verify the three forwards are running.
- [x] T023 [US3] Verify zellij web (`http://127.0.0.1:8082/` 200) and the `uf-sandbox` session.
  - **Follow-up (2026-11-21):** the CLI-created `uf-sandbox` session reconnect-loops in the web client (zellij 0.46 `Unknown web_client_id`). The entrypoint no longer pre-creates it; sessions are created from the web client and work (verified with a web-created session). Set `ZELLIJ_PRELOAD_SESSION=1` to restore the old behaviour.
- [x] T024 [US3] Verify the OpenCode web client (`4096`), service (`15000`), and a fresh `k8s-pair` pairing link (200).
- [x] T025 [US3] Verify OpenCode API auth: 401 unauthenticated, 200 with Basic credentials.

## Phase 6: US4 — Workspace and secrets (P2)

- [x] T026 [US4] Create the `GH_TOKEN` Secret if the token is available; otherwise record it as deferred with the exact command.
  - **Done (2026-11-21):** Secret `uf-phase1-gh` created with the supplied token; `gh auth status` and `gh repo clone` verified in the sandbox; the token is also in each org's `.opencode/tmp/gh.env` (mode 600).
  - **Wiring done; value pending:** `create-sandbox.sh` passes `GH_TOKEN` with `--env-from` when Secret `uf-phase1-gh` exists. Supply it with `oc create secret generic uf-phase1-gh -n uf-workspaces --from-literal=GH_TOKEN="$GH_TOKEN"`. No token is committed.
- [x] T027 [US4] Verify the 2 GiB managed workspace/workspace mount and the data-only persistence paths (workspace, OpenCode data, zellij cache).

## Phase 7: US5 — Dewey and lab endpoints (P2)

- [x] T028 [US5] Verify Dewey health/keyword mode in the sandbox; record the embedding status.
- [x] T029 [US5] Test `10.0.0.20:11434` and `10.0.0.20:8080` from the sandbox; if blocked, record the required provider/policy work for the second pass.
  - **Result (2026-11-21):** fixed. The OpenShell network broker denied `connect()` (EPERM) because the policy had no `network_policies` and then no `binaries`. `scripts/k8s-sandbox-policy.yaml` now allows `10.0.0.20:11434`/`:8080` for `dewey`, `opencode`, and `curl`; the sandbox returns `200`/`415`. See `docs/openshell-egress-policy.md`. Dewey's model tag is pinned via `DEWEY_EMBEDDING_MODEL`.

## Phase 8: US6 — Cluster runtime and deferred items (P2)

- [x] T030 [US6] Compare the cluster probe results with the local 0.1.7 baseline; document any difference.
- [x] T031 [US6] Record the deferred investigations and their commands in the Second Pass section.

## Phase 9: Polish & cross-cutting

- [x] T032 [P] Update `deploy/phase1/README.md` with the validated commands and observed results.
- [x] T033 Validate the `quickstart.md` flow end to end.
- [ ] T034 Tear down the Phase 1 sandbox/forwards (leave the image/namespace if requested).
  - **Intentionally not executed:** `uf-phase1` and its three forwards are left running for use and inspection. Run `deploy/phase1/teardown.sh` when done.

## First-Pass Results (2026-11-21)

**Image**: `registry.example.com/uf-workspaces/uf-workspace@sha256:2a8824421577272206602aa07f51ebca380c6ab86bffca49bb68f60960439aa9`
(BuildConfig `uf-workspace`, binary build from `Containerfile.k8s`.)

**Sandbox**: `uf-phase1` — `Phase: Ready`, supervisor connected, `PodScheduled`,
`ConfigurationAccepted`; policy `scripts/k8s-sandbox-policy.yaml`; entrypoint
`/usr/local/bin/k8s-entrypoint.sh`.

**Surfaces** (through `openshell forward start -d`):

| Port | Surface | Result |
|---|---|---|
| 8082 | zellij web | `200`, session created |
| 4096 | OpenCode web client | `200`; `/api/info` `401` anon / `200` Basic |
| 15000 | OpenCode service | `200`; `/api/info` `401` anon / `200` with the service password |

Pairing link: `http://127.0.0.1:15000/auth/connect/<code>` (one-time, 5 min).

**Tools** (all in `/usr/local/bin`): `uf`, `dewey`, `replicator`, `gaze`,
`opencode` v2.3.2, `zellij` 0.46.0, `openspec` 2.0.0.

**Workspace**: XFS mount at `/sandbox`, size `2.0G` (2 GiB managed workspace).

**Dewey**: in-container on `127.0.0.1:3333`; `DEWEY_MODE=embeddings` with
`DEWEY_MODEL=hf.co/bartowski/granite-embedding-30m-english-GGUF:Q8_0`;
`10.0.0.20:11434` returns 200 and the LLM port returns 415. MCP POST returns
`400` for an empty body (listener healthy).

**Cluster seccomp probe** (runtime 0.1.6-rhaiv.4, workspace policy):
`getrandom` ok, `/dev/urandom` ok, `/dev/ptmx` ok, PTY ioctls ok, AF_UNIX/AF_INET
ok, `fork` ok; `clone3` → `ENOSYS`; `execveat+AT_EMPTY_PATH` → `EPERM` — matches
the local 0.1.7 baseline. No seccomp patch required.

**Image-pull access**: `system:image-puller` granted to
`system:serviceaccount:openshell-example-default:openshell-gateway-sandbox`
and the same SA in `openshell-example`.

**Known gaps / deferred**: egress to `10.0.0.20:11434`/`:8080` is now allowed
(T029) via `network_policies` with binary identity; see
`docs/openshell-egress-policy.md`. Phase 2 (T105/T106/T107) is complete.
Remaining: `GH_TOKEN` value (T026), workspace size knob (T101),
restart/persistence (T110, deliberately deferred), Dewey sidecar decision
(T102), Vault (T108), model catalog (T111), multi-arch (T112).

## Org Workflow (oczjflow) in the Sandbox (2026-11-21)

- Installed `jq` and an adapted `oczjflow` (SRC_ROOT/WORKTREE_ROOT/SESSION
  overrides, web-session tabs, `/sandbox/bin` PATH) in the image and live
  sandbox.
- Created `/sandbox/src/github.com/unbound-force` and
  `/sandbox/worktrees/github.com/unbound-force`; synced the containerfile repo
  via a host git bundle; generated AGENTS.md, session-env.sh, and the org
  `opencode.json` (`worktree.directory`).
- Renamed the web Zellij session to `github.com:unbound-force`; tabs
  `organization` and `containerfile` exist; `oczjflow status` reports `tab ok`.
- Registered the repo project in OpenCode; created a git worktree and verified
  `/api/worktree` and `oczjflow worktrees` list it.
- Added `deploy/sandbox/{sync-repo.sh,bootstrap-org.sh,README.md}`. The
  OpenShift-unmappable requirements (host <workspace>, public git egress, gh keyring,
  terminal attach, per-repo TUI, oc/kubeconfig, durable /tmp) are listed there.

## Second Pass (Deferred — not executed in the first implement)

- [ ] T101 [Deferred] Determine the Hypershell managed-workspace size knob; otherwise implement the StatefulSet + retained PVC (`lvms-vg-md127-retained`) fallback.
- [ ] T102 [Deferred] Decide Dewey sidecar vs in-container final placement; implement the OpenShell egress provider profile for `10.0.0.20:11434`/`8080`.
  - **Egress portion done (2026-11-21):** `scripts/k8s-sandbox-policy.yaml` `network_policies.lab_inference` allows both endpoints for the named binaries; verified `200`/`415`. Remaining deferred item is the Dewey sidecar-vs-in-container decision only.
- [x] T103 [Deferred] Pin/extract `OPENCODE_SERVER_PASSWORD` and `ZELLIJ_WEB_TOKEN` into Kubernetes Secrets.
  - **Done (2026-11-21):** the OpenCode password is read from Secret `uf-phase1-runtime` and passed with `--env-from` (verified: API 200 with the Secret value). `capture-runtime-secret.sh` captures a generated password. The Zellij web token stays per-start: `zellij web` has no token-import path, so a Secret cannot pin it; it is recorded in `/sandbox/tokens.env` and `DEWEY_MODE` remains independent.
- [x] T104 [Deferred] Automate the sandbox SA/namespace discovery and the image-pull rolebinding.
  - **Done (2026-11-21):** `deploy/phase1/ensure-image-pull.sh` discovers every namespace hosting `openshell-gateway-sandbox` and grants `system:image-puller`; `create-sandbox.sh` calls it (verified in the recreate log).
- [x] T105 [Deferred] Automate pairing-link generation for remote use.
  - **Done (2026-11-21):** `deploy/phase2/pair.sh` prints the one-time link (and a QR when `qrencode` exists); `k8s-pair` generates locally and rewrites the base to `OPENCODE_PAIR_URL`, so the link is externally usable without sandbox egress.
- [x] T106 [Deferred] Add the Phase 2 OpenShift Service and Route with authentication.
  - **Done (2026-11-21):** the sandbox workload netns is isolated (pod IPs unreachable), so the supported path is `openshell service expose` + an Envoy `HTTPRoute` for `*--<sandbox>--web|svc.gw.example.com`. Auth is pairing (the exposure proxy strips Authorization; Basic is unavailable). `enable-service-domain.sh` adds the wildcard SAN; `timeout-policy.yaml` keeps streams open. Verified: web 200, service 401 anon, CORS allowed, external pairing link.
- [x] T107 [Deferred] Automate OpenShell OIDC refresh (runner client credentials vs user login).
  - **Done (2026-11-21):** `deploy/phase2/gateway.sh` runs `gw-discover.sh` when `whoami` fails, then execs the openshell command. A ~3-minute systemd timer is documented for unattended use.
- [ ] T108 [Deferred] Vault/Valkey secret integration.
- [x] T109 [Deferred] Pin the UF tool versions in the image.
  - **Done (2026-11-21):** `BASE_IMAGE` is pinned by digest (`quay.io/unbound-force/opencode-dev@sha256:a5096ed2…`); zellij/OpenCode remain ARG-pinned; `/etc/uf-tool-versions.txt` records every resolved version. UF tools/openspec still report `dev`/`2.0.0` because they inherit from the pinned base — refreshing the base is the version bump.
- [ ] T110 [Deferred] Validate sandbox restart/persistence and workspace reindexing.
  - **Deliberately deferred (2026-11-21):** kept out of this pass by request; the managed workspace is verified at 2 GiB but restart/persistence is untested.
- [ ] T111 [Deferred] Add the model-catalog/provider configuration and egress.
- [ ] T112 [Deferred] Multi-arch image target validation.
- [x] T113 [Deferred] Cluster probe fallback if the default image pull/token blocks T016.
  - **Closed (2026-11-21):** moot. The probe ran successfully against the internal image and the workspace policy; no fallback was needed.

## Review 2026-11-21 — Remaining and New Work

Remaining Phase 1 items are listed above (T026, T034, T101, T102, T110, T111,
T112; T108 is Phase 3). Phase 2's planned items are complete; the following
follow-ups were learned during implementation and belong to Phase 2 follow-up /
Phase 3.

- [x] T120 [R1] Provision the OpenCode project automatically: add
  `OPENCODE_PROJECT_DIR` (create-time) and register/open the org root + repos in
  `bootstrap-org.sh` so `/sandbox` is not the default project.
  - **Implemented (2026-11-21):** entrypoint `cd`s to `OPENCODE_PROJECT_DIR` when
    it exists; `create-sandbox.sh` passes it. The default remains `/sandbox`
    until a pre-seeded/persistent workspace exists; the web project picker and
    the repo registration path are documented.
- [ ] T121 [R2] Seed-volume pre-population: enable `allow_driver_config` with a
  trust/RBAC decision, create a seed PVC, mount it read-only at `/seed`, and
  roll out the `seed.sh` hook (rebuild required).
- [ ] T122 [R3] Service-proxy auth for API clients: add an authenticating relay
  or supported bearer flow; document that Basic is stripped and pairing remains
  the browser path.
- [ ] T123 [R4] Zellij web session lifecycle: automate canonical
  `<host>:<org>` rename, session creation/cleanup, and decide session
  persistence/resume semantics.
- [ ] T124 [R5] Persist the gateway service base domain: upstream the wildcard
  SAN/`GATEWAY_API_BASE_DOMAIN` behavior in Hypershell or a Helm values change;
  review cert SANs.
- [ ] T125 [R6] Refresh `okd` auth without `oc`: add a Keycloak
  client-credentials/refresh-token path and automatic `metadata.json` recovery.
- [x] T126 [R7] Decide repo supply: keep bundle sync or allow a minimal
  GitHub/GitLab egress; wire the GH token/Secret contract.
  - **Done (2026-11-21):** minimal GitHub egress (`github.com`, `api.github.com`,
    `codeload.github.com`) for `git`/`git-remote-http`/`gh`/`curl`; `gh repo
    clone` of both test repos; `gh auth setup-git` enables git fetch/push.
    Bundles remain the offline fallback.
- [ ] T127 [R8] Persistence and backup/restore: validate T110, define retained
  PVC/snapshots (T101), and a restore drill (PVC is per-sandbox,
  `reclaim=Delete`).
- [ ] T128 [R9/R15] Image and rollout: slim/prepull the 6.5 GB image, rebuild
  after the seed hook, define the recreate/rollout procedure and data-loss
  warning.
- [ ] T129 [R10] Observability: alerts for gateway config drift, proxy 5xx,
  token expiry, metadata corruption, MCP/command/PVC health.
- [ ] T130 [R11] Investigate the OpenCode `run --server` h2 reset; prefer the web
  UI and document the workaround.
- [x] T131 [R12] Multi-project/multi-org registry: per-repo worktree views,
  per-org sandboxes/tabs.
  - **Validated (2026-11-21):** `RoddieKieley/fs-scratch-0` and `fs-scratch-1`
    cloned, registered as OpenCode projects, with worktrees under
    `/sandbox/worktrees/github.com/RoddieKieley`; the org session has
    `organization` + both repo tabs.
- [ ] T132 [R13] Security review of `allow_driver_config`, seed PVCs, exposed
  service auth, GH token, and proxy trust.
- [x] T133 [R14] Automated smoke/e2e for surfaces, MCPs, commands, projects,
  worktrees, egress, and pairing.
  - **Done (2026-11-21):** `deploy/smoke.sh` checks sandbox Ready, exposed
    services, HTTP/CORS auth, MCPs, commands, projects, worktrees, egress,
    sessions/tabs, jq/oczjflow; PASS against `uf-phase1` / `github.com/RoddieKieley`.
- [ ] T134 [R16] Kit/tool version pinning and base-image refresh process (T109).
- [x] T136 [R18] Bundle the plugin `node_modules` for the UF kit.
  - **Done (2026-11-21):** without them OpenCode rejected the full config
    (plugins + MCP) and `mcp list` reported no servers; with them both MCPs
    connect after service startup. The image generates and installs `node_modules` (build15 `79f37ac49c0e`).
- [x] T135 [R17] Add the C toolchain (`gcc`, `make`) for C repositories.
  - **Verified (2026-11-21):** build15 (`79f37ac49c0e`) has gcc 14.3.1 / make 4.4.1;
    `make` built `fs-scratch-1` (`hello`) and `go test` passed in a fresh
    sandbox. The live `uf-phase1` predates build14.

## Dependencies & Execution Order

- Setup (T001–T012) → Foundational (T013–T016) → US1 → US2 → US3 → US4/US5 → US6 → Polish.
- T019 depends on T013/T014 (image) and T015 (pull access).
- T022–T025 depend on T019/T020 (sandbox Ready).
- T028/T029 depend on T021 (Dewey) and the policy.
- T016 can run in parallel with T013–T015 once the `okd` gateway is authenticated.
- The Second Pass tasks depend on the first-pass results; they are not executed in the first implement.

## Parallel Opportunities

- T001–T007 are independent files.
- T013 (build) and T016 (cluster probe) can run in parallel.
- T026/T027 and T028/T029 can run in parallel once the sandbox is Ready.

## Implementation Strategy

1. Complete Setup + Foundational; validate the image and the cluster probe.
2. Complete US1/US2 (image + sandbox) and stop to validate `Ready`/entrypoint.
3. Complete US3 (port-forward + pairing) and validate the browser surfaces.
4. Complete the US4/US5/US6 checks and record the deferred items.
5. Polish; commit the first-pass implementation; the Second Pass is a separate,
   incremental execution against this file.

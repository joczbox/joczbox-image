# Feature Specification: Phase 1 — In-Cluster OpenShell Workspace Sandbox

**Feature Branch**: `002-phase1-cluster-sandbox`  
**Created**: 2026-11-21  
**Status**: Draft  
**Input**: Phase 1 in-cluster OpenShell workspace sandbox on the OKD single-node
cluster: publish the workspace image to the internal registry, create the
OpenShell sandbox with the PTY policy and entrypoint, run zellij and OpenCode
v2.3.2 (service + web client + pairing), validate the cluster seccomp runtime,
and expose the web surfaces via port-forward. Non-blocking investigations are
deferred to a second pass.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Publish the workspace image to the internal registry (Priority: P1)

As an operator, I want the purpose-built workspace image (gnu zellij 0.46.0,
OpenCode v2.3.2, UF toolchain in `/usr/local/bin`, no shim/gcc) built from
`Containerfile.k8s` and pushed to the OKD internal registry, so the cluster
sandbox runtime can pull the exact image we validated locally.

**Why this priority**: The sandbox cannot start without a cluster-pullable image;
this is the first blocking step for Phase 1.

**Independent Test**: The internal image reference exists and resolves
(`oc get is`), and the sandbox runtime can pull it into a sandbox.

**Acceptance Scenarios**:

1. **Given** the worktree and the `okd` admin context, **When** the build is
   started from `Containerfile.k8s` into `uf-workspaces/uf-workspace:latest`,
   **Then** the build completes and the image stream reports the image.
2. **Given** the image in the internal registry, **When** the OpenShell sandbox
   service account pulls it, **Then** the pull succeeds without an auth error.

---

### User Story 2 - Run the workspace sandbox on the cluster (Priority: P1)

As an operator, I want to create an OpenShell sandbox from the workspace image
with the sandbox policy and supervisor entrypoint, so zellij and OpenCode run
inside the cluster's OpenShell isolation boundary.

**Why this priority**: This is the Phase 1 deliverable — the workspace running
remotely in the cluster.

**Independent Test**: `openshell sandbox get uf-phase1` reports `Ready`, the
entrypoint logs show zellij web and the OpenCode service/web client, and the
sandbox uses the expected image and policy.

**Acceptance Scenarios**:

1. **Given** the image and policy, **When** the sandbox is created,
   **Then** it reaches `Ready` and the entrypoint starts the workspace
   processes.
2. **Given** the sandbox is started, **When** the entrypoint runs,
   **Then** the UF toolchain resolves from `/usr/local/bin` and no
   `/home/dev` access is required.

---

### User Story 3 - Access zellij and OpenCode through port-forward (Priority: P1)

As a user, I want to reach zellij web, the OpenCode web client, and the OpenCode
service through local port-forwards, so I can use the cluster workspace from
this host without a Service or Route.

**Why this priority**: Phase 1 explicitly uses port-forward; the browser
surfaces are how the workspace is used.

**Independent Test**: With forwards on 8082, 4096, and 15000, zellij web loads,
the OpenCode web client loads, and a fresh `k8s-pair` link authenticates the
web client to the service.

**Acceptance Scenarios**:

1. **Given** the sandbox is Ready, **When** the forwards are started,
   **Then** `http://127.0.0.1:8082/`, `http://127.0.0.1:4096/`, and
   `http://127.0.0.1:15000/` respond.
2. **Given** the OpenCode service is running, **When** `k8s-pair` is run in the
   sandbox and the link is opened, **Then** the web client connects.

---

### User Story 4 - Persist the workspace and inject secrets (Priority: P2)

As an operator, I want the workspace on a persistent 2 GiB volume (configurable)
and runtime secrets injected from Kubernetes Secrets, so the workspace survives
the sandbox lifecycle and no credentials are baked into the image.

**Why this priority**: Persistence and secrets are required for real work, but
the P1 stories can be demonstrated with the managed workspace.

**Independent Test**: The workspace storage size is visible in the sandbox
configuration; the sandbox sees the injected secret values; the image contains
no credentials.

**Acceptance Scenarios**:

1. **Given** the sandbox workspace, **When** the workspace size is set to 2 GiB
   (or the project override), **Then** the sandbox reports that size.
2. **Given** a Kubernetes Secret for `GH_TOKEN`, **When** the entrypoint runs,
   **Then** `gh`/git can use the token without it being in the image.

---

### User Story 5 - Use Dewey and the lab inference endpoints (Priority: P2)

As a user, I want Dewey and the lab model endpoints available in the workspace,
so semantic search and the agent's model calls work from the cluster.

**Why this priority**: Important for the full agent experience, but can degrade
gracefully without blocking the P1 workspace.

**Independent Test**: Dewey health responds; the embedding endpoint
`10.0.0.20:11434` and the LLM endpoint `10.0.0.20:8080` are reachable under
the egress policy.

**Acceptance Scenarios**:

1. **Given** the workspace starts, **When** Dewey is queried, **Then** health
   reports a usable state (or a documented degraded state if embeddings are
   unavailable).
2. **Given** the egress policy allows `10.0.0.20` on 11434/8080, **When** the
   workspace calls the endpoints, **Then** they respond.

---

### User Story 6 - Validate the cluster runtime (Priority: P2)

As an operator, I want a small static probe run inside the cluster's OpenShell
runtime (0.1.6-rhaiv.4) to confirm the seccomp profile allows the syscalls the
workspace needs, and to record any non-blocking investigations for a second
pass.

**Why this priority**: Confirms the local 0.1.7 seccomp conclusion on the
cluster runtime; not blocking the image or sandbox creation.

**Independent Test**: The probe reports `getrandom`, PTY, and socket success and
`clone3`/`execveat+AT_EMPTY` as designed; the deferred-investigation list is
recorded in the plan/tasks.

**Acceptance Scenarios**:

1. **Given** the `okd` gateway and a minimal sandbox, **When** the static probe
   runs, **Then** the expected syscall results are recorded.
2. **Given** non-blocking unknowns, **When** the first pass ends,
   **Then** they are listed for the second pass rather than blocking Phase 1.

### Edge Cases

- Internal registry pull fails for the sandbox service account → document the
  required rolebinding/pull secret; the image task is blocked until fixed.
- The OpenShell managed workspace does not honor the requested 2 GiB size → use
  the StatefulSet/PVC fallback or defer the size knob to the second pass.
- The cluster build cannot reach quay/GitHub → record the egress/build
  prerequisite; the image task is blocked.
- The OpenCode service pairing link is one-time/5 minutes → always generate a
  fresh link with `k8s-pair`; never store it.
- Dewey embeddings are unavailable under the egress policy → start in degraded
  mode (keyword tools still work) and defer the provider-profile work.
- The 0.1.6-rhaiv.4 runtime differs from the local 0.1.7 probe → record the
  difference and open the contingency runtime-patch path.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The system MUST build the workspace image from
  `Containerfile.k8s` and publish it to the OKD internal registry
  (`uf-workspaces/uf-workspace`).
- **FR-002**: The image MUST contain gnu zellij 0.46.0, OpenCode v2.3.2, and
  the UF toolchain in `/usr/local/bin`; it MUST NOT contain the getrandom shim
  or gcc.
- **FR-003**: The OpenShell sandbox service account MUST be able to pull the
  internal image (rolebinding or pull secret).
- **FR-004**: The system MUST create an OpenShell sandbox from the image with
  the PTY-aware policy and the `k8s-entrypoint.sh` supervisor.
- **FR-005**: The entrypoint MUST start zellij web on `127.0.0.1:8082`.
  Sessions are created from the web client (zellij 0.46 does not register a
  CLI-created session with the web server; see `deploy/phase1/README.md`) and
  MUST survive CLI execs.
- **FR-006**: The entrypoint MUST start OpenCode v2.3.2 with the service on
  `15000` and the web client on `4096`, and expose `k8s-pair` for one-time
  pairing links.
- **FR-007**: Phase 1 MUST expose the surfaces via local port-forward (8082,
  4096, 15000); no Service or Route is required in this phase.
- **FR-008**: The workspace MUST default to 2 GiB and be configurable per
  project (managed workspace size where available; StatefulSet/PVC fallback).
- **FR-009**: Runtime credentials (`GH_TOKEN`, OpenCode API password, zellij
  web token) MUST be provided via Kubernetes Secrets or generated at runtime;
  none may be baked into the image.
- **FR-010**: The sandbox policy MUST allow PTY devices and MUST NOT require
  `/home/dev`; the toolchain path MUST be `/usr/local/bin`.
- **FR-011**: The image definition MUST support the amd64 target used by the
  cluster (arm64 assets are present; the first pass targets amd64 only).
- **FR-012**: Dewey MUST run in the workspace (in-container or sidecar) with the
  vault on the workspace volume; embedding/LLM egress MUST be limited to
  `10.0.0.20:11434` and `10.0.0.20:8080`.
- **FR-013**: A static syscall probe MUST be runnable in a minimal cluster
  sandbox to validate the 0.1.6-rhaiv.4 seccomp behavior.
- **FR-014**: The image MUST run as a non-root/arbitrary UID under
  `restricted-v3` and MUST NOT embed secrets.
- **FR-015**: The first pass MUST record non-blocking investigations for a
  second pass; the second pass MUST be executable against the generated
  `tasks.md` without re-planning.
- **FR-017**: The sandbox MUST provide an oczjflow-compatible org workspace:
  `/sandbox/src/<host>/<org>`, `/sandbox/worktrees/<host>/<org>`, the adapted
  `oczjflow` CLI and template, `jq`, per-repo Zellij tabs on the web session,
  and the org `opencode.json` worktree directory. Repositories are synced as
  git bundles where public git egress is unavailable.
- **FR-016**: The image MUST install the UF OpenCode kit globally (commands,
  agents, skills, plugins) and a project `.specify` tree so `/uf.*`,
  `/speckit.*`, and `/opsx-*` are available, and MUST configure the in-container
  Dewey MCP plus the local Replicator MCP (`replicator serve`).

### Key Entities

- **Workspace image**: the `Containerfile.k8s` OCI image and its internal
  registry reference.
- **Sandbox**: the OpenShell workload (k8s driver) with its policy, image,
  workspace, and entrypoint.
- **Workspace volume**: the managed/PVC storage (2 GiB default, configurable).
- **Secret**: Kubernetes Secrets for GH/API/web-token credentials.
- **Policy**: the sandbox filesystem/process/network policy (PTY devices,
  `/usr/local/bin`, egress).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: The internal image builds and is pullable by the sandbox runtime.
- **SC-002**: The sandbox reaches `Ready` and the entrypoint logs show zellij
  web and the OpenCode service/web client.
- **SC-003**: `http://127.0.0.1:8082/`, `http://127.0.0.1:4096/`, and
  `http://127.0.0.1:15000/` respond through port-forward.
- **SC-004**: The OpenCode web client pairs successfully with a fresh
  one-time link; the API rejects unauthenticated calls.
- **SC-005**: `uf`, `dewey`, `replicator`, `gaze`, `opencode`, `zellij`, and
  `openspec` resolve and report versions in the sandbox.
- **SC-006**: The workspace reports the configured size and survives a sandbox
  restart (data-only persistence).
- **SC-007**: The cluster probe matches the expected seccomp behavior, or the
  difference is documented with the contingency path.
- **SC-008**: No credentials are present in the image; no shim/gcc is present.

## Assumptions

- The `okd` OpenShell gateway is authenticated with admin roles.
- The internal registry is running and the BuildConfig can egress to
  quay/GitHub for the base image and releases.
- The OpenShell sandbox service account can be granted image-pull access.
- The user supplies `GH_TOKEN` for the workspace secret (or the secret is
  created in the second pass without blocking the UI validation).
- The OpenShell managed workspace is 2 GiB by default; the exact Hypershell
  size knob is a deferred investigation.
- The local no-shim image (`localhost/uf-workspace:test`) and the committed
  `Containerfile.k8s`/scripts are the validated baseline.

## Dependencies

- The no-shim image work committed on `quick/k8s-sandbox-test`.
- The `okd` gateway (0.1.6-rhaiv.4) and the `openshell` 0.1.6 CLI.
- The OKD internal registry and `oc` access.
- The sandbox image pull rolebinding/pull secret.
- The `10.0.0.20` embedding/LLM endpoints (reachable per the egress policy).

## Out of Scope (Phase 2+)

- OpenShift Service and Route exposure; external pairing URLs.
- OpenShell auth-refresh automation for long-lived workspaces.
- Vault/Valkey integration; multi-org lifecycle; backups/quotas.
- Multi-arch runtime targets (amd64 only for this cluster).
- Model-catalog (models.opencode.ai) egress and full provider configuration.

## Deferred to Second Pass

- Hypershell managed-workspace size knob vs StatefulSet/PVC; native size
  configuration.
- Dewey sidecar vs in-container final placement and the OpenShell egress
  provider profile.
- GH/OpenCode/zellij secret values and Secret-based token injection.
- Image pull rolebinding automation and exact sandbox service-account
  namespace.
- Pairing-link automation for remote use.
- Tool-version pinning for the UF toolchain.
- Sandbox restart/persistence validation and workspace reindexing.
- Cluster seccomp probe if the default image pull or token blocks it.

# Research: Phase 1 — In-Cluster OpenShell Workspace Sandbox

## Decision: Internal registry build via a binary BuildConfig

- **Decision**: Add `uf-workspaces/uf-workspace` as a binary Docker BuildConfig
  built from `Containerfile.k8s` with `oc start-build --from-dir=<repo>`.
- **Rationale**: The OKD internal registry is the sanctioned image path; the
  binary build avoids committing image layers and uses the existing
  `Containerfile.k8s`. The base image (`quay.io/unbound-force/opencode-dev`) and
  the zellij/OpenCode releases are pulled at build time.
- **Alternatives**: `podman push` to the internal registry route (needs route
  cert/auth on the host); quay push (external registry, not the Phase 1 target).
- **Prerequisite**: build egress to quay.io, github.com, and the base image.

## Decision: Image pull access for the OpenShell sandbox service account

- **Decision**: Grant `system:image-puller` in `uf-workspaces` to the sandbox
  service account used by the Kubernetes driver (`openshell-gateway-sandbox`),
  after verifying its namespace (the gateway namespace vs the
  `openshell-<id>-default` sandbox namespace).
- **Rationale**: The sandbox pods run in a gateway-managed namespace; the
  internal registry image in `uf-workspaces` is not automatically pullable.
- **Alternatives**: an image pull secret on the sandbox SA; a public image in
  the internal registry (not ideal).
- **Deferred**: exact SA/namespace discovery and automation.

## Decision: OpenShell sandbox creation with the existing image/policy/entrypoint

- **Decision**: `openshell sandbox create --from <internal-image> --name uf-phase1
  --policy scripts/k8s-sandbox-policy.yaml -- /usr/local/bin/k8s-entrypoint.sh`
  using the `okd` gateway (0.1.6-rhaiv.4) and the 0.1.6 CLI.
- **Rationale**: Matches the validated local flow; the image entrypoint owns
  zellij + OpenCode; the policy grants PTYs and `/usr/local/bin` access.
- **Alternatives**: a plain pod (rejected by decision 1); a StatefulSet
  (deferred for the workspace size).
- **Constraint**: `openshell sandbox create --forward` is not repeatable; use
  `openshell forward start -d` per port.

## Decision: Workspace storage

- **Decision**: Use the OpenShell managed workspace (2 GiB default) for the
  first pass. If the size cannot be configured in the Hypershell gateway, use
  a retained PVC (`lvms-vg-md127-retained`) in a deferred StatefulSet path.
- **Rationale**: The Kubernetes driver config is `workspace_mode=managed`; the
  community `OpenShellGateway` CR exposes `workspaceStorageSize: "2Gi"`, but the
  Hypershell controller's size knob is unverified.
- **Alternatives**: StatefulSet PVC (more control, more moving parts).
- **Deferred**: native size knob and restart/persistence validation.

## Decision: Port-forward access

- **Decision**: `openshell forward start -d 8082|4096|15000 uf-phase1` from the
  host with the `okd` gateway active; `oc port-forward` is the fallback.
- **Rationale**: Phase 1 accesses the sandbox from this host; the OpenShell
  forward uses the authenticated gateway and the sandbox loopback.
- **Alternatives**: a Service/Route (Phase 2); `oc port-forward` directly to the
  sandbox pod (needs the pod name/namespace).
- **Deferred**: OpenShift Service/Route and external pairing URLs.

## Decision: OpenCode service + web client + one-time pairing

- **Decision**: Run the OpenCode service on 15000 and the web client on 4096;
  generate a one-time pairing link with `k8s-pair` (`opencode pair`).
- **Rationale**: v2.3.2 separates the service from the web client; the web
  client pairs with the service; the link is one-time/5 minutes.
- **Alternatives**: expose the service UI directly (unauthenticated on
  localhost; rejected).
- **Deferred**: pairing-link automation and external service URLs.

## Decision: Dewey in-container, minimal egress

- **Decision**: Start `dewey serve --vault /sandbox --http 127.0.0.1:3333` in
  the workspace container; configure OpenCode's MCP dewey as remote to
  `http://127.0.0.1:3333/mcp/`; allow only `10.0.0.20:11434` (embeddings) and
  `10.0.0.20:8080` (LLM).
- **Rationale**: The OpenShell sandbox is a single workload pod; a true sidecar
  would need a second Deployment/PVC. In-container Dewey shares the vault and
  lock safely; degraded keyword mode works without embeddings.
- **Alternatives**: a separate Dewey Deployment (deferred); a plain pod
  (rejected).
- **Deferred**: the OpenShell egress provider profile and the sidecar decision.

## Decision: Cluster seccomp probe

- **Decision**: Build a `CGO_ENABLED=0` Go static probe and run it in a minimal
  sandbox from the gateway's default image (`nvcr.io/nvidia/base/ubuntu:24.04`)
  via `openshell sandbox create/upload/exec/delete`.
- **Rationale**: The static C probe failed without static glibc; Go static is
  portable. The probe tests `getrandom`, PTY, sockets, `clone3`, and
  `execveat+AT_EMPTY`; the local 0.1.7 result is the baseline.
- **Alternatives**: run the probe in the workspace image (heavier); start the
  stopped `fs-tri` sandbox (disturbs a FullSend sandbox).
- **Deferred**: only if the default image pull or the OIDC token blocks it.

## Decision: Secrets

- **Decision**: Use Kubernetes Secrets for `GH_TOKEN`; the OpenCode API
  password and zellij web token remain generated at runtime for the first pass
  (the entrypoint logs/captures them); pin/extract them into Secrets in the
  second pass.
- **Rationale**: The UI and pairing validation do not require GH; the generated
  tokens are ephemeral and local to the sandbox.
- **Alternatives**: bake secrets (rejected); Vault/Valkey (Phase 3+).

## Deferred investigations

- Hypershell managed-workspace size knob vs StatefulSet/PVC.
- Dewey sidecar vs in-container final placement; the OpenShell egress provider.
- OpenShell OIDC refresh automation (runner client credentials vs user token).
- Image-pull rolebinding automation and the exact sandbox SA/namespace.
- Pairing-link automation; external service URLs; Service/Route (Phase 2).
- UF tool-version pinning; multi-arch runtime target; model-catalog egress.
- Sandbox restart/persistence and workspace reindexing.
- Cluster probe if the default image pull or token blocks the first pass.

# Implementation Plan: Phase 1 — In-Cluster OpenShell Workspace Sandbox

**Branch**: `002-phase1-cluster-sandbox` | **Date**: 2026-11-21 | **Spec**: `specs/002-phase1-cluster-sandbox/spec.md`
**Input**: Feature specification from `/specs/002-phase1-cluster-sandbox/spec.md`

## Summary

Publish the purpose-built workspace image to the OKD internal registry, create
an OpenShell sandbox (Kubernetes driver) from it with the PTY-aware policy and
the supervisor entrypoint, run zellij web + OpenCode v2.3.2 (service + web
client + pairing), expose the surfaces via host port-forward, and validate the
cluster runtime (0.1.6-rhaiv.4) with a static syscall probe. Dewey runs
in-container. Non-blocking investigations (workspace-size knob, Dewey sidecar,
auth refresh, Service/Route, Vault, multi-arch, model-catalog egress) are
deferred to a second pass against `tasks.md`.

## Technical Context

**Language/Version**: Containerfile (OCI), Bash; OpenShell gateway
`0.1.6-rhaiv.4`; OKD 4.22 single node (amd64); OpenCode `v2.3.2`; zellij `0.46.0`.  
**Primary Dependencies**: OKD internal registry + BuildConfig; OpenShell `okd`
gateway; `oc`; `openshell` 0.1.6 CLI; local podman; `Containerfile.k8s` and
`scripts/` from the no-shim commit.  
**Storage**: OpenShell managed workspace (2 GiB default); fallback to a retained
PVC (`storageClassName: lvms-vg-md127-retained`) if the managed size cannot be
configured.  
**Testing**: image smoke (tool versions, no shim/gcc); sandbox `Ready`; zellij
web 200; OpenCode web client/service/pairing; API auth; cluster static probe.  
**Target Platform**: OKD single node, linux/amd64; OpenShell Kubernetes driver.  
**Project Type**: infrastructure / container image + cluster deployment.  
**Performance Goals**: sandbox `Ready` < 5 minutes; web surfaces responsive;
image build/pull within the cluster's limits.  
**Constraints**: no secrets in the image; PTY policy; tools in `/usr/local/bin`;
no `/home/dev`; no shim/gcc; egress limited to `10.0.0.20:11434` and
`10.0.0.20:8080`; port-forward only; amd64 target.  
**Scale/Scope**: one org workspace sandbox, 2 GiB, three web ports.

## Constitution Check

*GATE: must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Check | Status |
|---|---|---|
| I. Composability First | The image runs standalone; Ollama/LLM stay external at 10.0.0.20; Dewey degrades without embeddings. | PASS |
| II. Security Through Isolation | Non-root/arbitrary UID; no baked secrets; OpenShell isolation; minimal egress; Kubernetes Secrets. | PASS |
| III. Reproducible Builds | zellij/OpenCode pinned; base image pinned; arch-aware definition (amd64 target); smoke tests. | PASS |
| IV. Executable Truth | Containerfile is the source; scripts are referenced; build/smoke before completion. | PASS |

No violations; no complexity-tracking justification required. The image
definition handles `x86_64` and `aarch64`; Phase 1 targets the cluster's amd64
node only.

## Project Structure

### Documentation (this feature)

```text
specs/002-phase1-cluster-sandbox/
├── spec.md
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   ├── internal-image.md
│   ├── sandbox.md
│   ├── web-surface.md
│   └── cluster-probe.md
└── tasks.md            # /speckit.tasks output
```

### Source / deployment (repository root)

```text
Containerfile.k8s                         # workspace image definition
scripts/k8s-entrypoint.sh                 # zellij web + OpenCode supervisor
scripts/k8s-pair.sh                       # one-time OpenCode pairing link
scripts/k8s-sandbox-policy.yaml           # PTY policy, /usr/local/bin, no /home/dev
deploy/phase1/
├── namespace.yaml                        # uf-workspaces
├── buildconfig.yaml                      # binary Docker build + ImageStream
├── image-pull-rolebinding.yaml           # system:image-puller for the sandbox SA
├── secrets.example.yaml                  # GH_TOKEN / token templates
├── build.sh                              # oc start-build --from-dir
├── create-sandbox.sh                     # openshell sandbox create
├── forward.sh                            # openshell forward 8082/4096/15000
├── teardown.sh                           # delete sandbox/forwards
├── probe/
│   ├── probe.go                          # static Go syscall probe
│   └── run-probe.sh                      # create/upload/exec/delete
└── README.md                             # Phase 1 runbook
docs/k8s-openshell-plan.md
docs/openshell-seccomp-analysis.md
docs/k8s-sandbox-test.md
```

**Structure Decision**: The containerfile repo stays an infrastructure repo; the
image definition remains at the root, scripts under `scripts/`, and the
deployment assets under `deploy/phase1/`. Phase 1 targets a single OKD cluster
and a single org workspace.

## Complexity Tracking

| Deviation | Why Needed | Simpler Alternative Rejected Because |
|---|---|---|
| Dewey in-container (not a pod sidecar) | The OpenShell sandbox is a single workload pod created by the gateway; a true sidecar would need a second Deployment and cross-pod PVC sharing | A separate sidecar/PVC is deferred to the second pass; in-container Dewey shares the vault and lock safely |
| Managed workspace size | The Kubernetes driver uses `workspace_mode=managed` with a 2 GiB default; the Hypershell size knob is unverified | StatefulSet/PVC fallback is deferred; the managed workspace demonstrates Phase 1 |
| Port-forward only | Phase 1 decision; no Service/Route | Routes and external pairing URLs are Phase 2 |

## Phases

- **Phase 0 (research)**: internal registry/build, image pull, sandbox/workspace,
  port-forward, pairing, Dewey/egress, cluster probe, secrets, deferred items.
  Output: `research.md`.
- **Phase 1 (design)**: entities, contracts, quickstart. Output:
  `data-model.md`, `contracts/`, `quickstart.md`.
- **Implementation**: `tasks.md` drives the incremental first pass; the second
  pass executes the deferred tasks.

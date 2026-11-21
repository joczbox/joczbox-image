# Phase 3 Breakdown — Operations and Breadth

Phase 3 turns the single Phase 1/2 workspace into a durable, multi-org
platform. This is a workstream breakdown, not a full Speckit plan; each
workstream should get its own spec before implementation.

## Sequencing

```text
3.1 Persistence & sizing ──┬─> 3.3 Secrets (Vault) ──> 3.4 Lifecycle/multi-org
3.2 Gateway hardening  ────┘                          └─> 3.5 Backups/quotas
3.6 Observability & CI ──────── runs alongside all workstreams
3.7 Project provisioning (R1) ──> 3.8 Seed/pre-population (R2)
3.9 Proxy auth + token refresh (R3/R6)
3.10 Image/rollout/versioning (R9/R15/R16)
3.11 Multi-project/security/automation (R12/R13/R14)
```

## 3.1 Persistence, sizing, and placement

| Item | Tasks | Notes |
|---|---|---|
| Workspace size knob / PVC fallback | T101 | Determine the Hypershell `workspaceStorageSize` override; otherwise StatefulSet + retained PVC (`lvms-vg-md127-retained`) |
| Restart/persistence validation | T110 | Deliberately deferred until this workstream; verify `/sandbox`, `opencode.db`, zellij cache |
| Reindex on restart | T110 | Dewey vault reindex; OpenCode state |
| Dewey sidecar decision | T102 | In-container is fine for one org; a sidecar needs a second workload + shared PVC |

**Exit criteria:** a workspace survives stop/start with data intact and a
2 GiB (or per-project) size that is configured, not assumed.

## 3.2 Gateway and exposure hardening

| Item | Notes |
|---|---|
| Persist the `*.gw.example.com` base domain | Today `enable-service-domain.sh` patches a Helm-managed ConfigMap; upstream fix in Hypershell (wildcard SAN from `GATEWAY_API_BASE_DOMAIN`) or a Helm values change |
| Auth in front of the web client | Optional oauth-proxy / IP allowlist in front of the HTTPRoute; pairing remains the workspace auth |
| Service proxy authorization | Basic auth is stripped; document bearer-passthrough or add an authenticating proxy if API clients need it |
| Certificate lifecycle | Envoy/Gateway cert rotation; verify the OpenShell backend CA renewal |
| Rate limits / quotas at the edge | Envoy `BackendTrafficPolicy` / `ClientTrafficPolicy` |

**Exit criteria:** the public URLs survive a gateway upgrade without a manual
patch, and the exposure surface is authenticated/limited as agreed.

## 3.3 Secrets (Vault/Valkey)

| Item | Tasks | Notes |
|---|---|---|
| Vault credential driver | T108 | The gateway already mounts a Vault driver (`openshell-gw/<gateway>` KV v2) |
| Pin `GH_TOKEN`, OpenCode password, zellij token | T103 (done for OpenCode) | Zellij has no token-import path; evaluate a startup hook or accept rotation |
| Secret rotation | — | Vault leases / Kubernetes Secret rotation; no baked credentials |
| Remove the local runtime Secret | — | Once Vault is authoritative, delete `uf-phase1-runtime` |

**Exit criteria:** no credential lives in a sandbox manifest or Helm value;
rotation is a Vault operation.

## 3.4 Multi-org lifecycle

| Item | Notes |
|---|---|
| One sandbox per org | Naming `${org}-phase1`; workspace/service per org |
| Provisioning pipeline | Create image tag, sandbox, exposure, route, secrets in one command |
| Org isolation | Separate namespaces/workspaces; no shared writable volumes |
| Teardown/retention | `teardown.sh` per org with retention policy |
| Quotas | CPU/memory/storage per org; gateway/Envoy quotas |

**Exit criteria:** onboarding a second org is a documented, repeatable command
with no manual cluster edits.

## 3.5 Backups, quotas, recovery

| Item | Notes |
|---|---|
| Workspace backups | PVC snapshots (`lvms-vg-md127-1`) or restic to object storage |
| Restore drill | Restore into a fresh sandbox and verify Dewey/OpenCode |
| Quotas and alerts | Storage 80% warnings; sandbox count/CPU limits |
| Disaster recovery | Gateway ConfigMap/CR, HTTPRoute, secrets in Git or Vault |

**Exit criteria:** a destroyed workspace is restorable within an agreed RTO.

## 3.6 Observability, CI, and testing

| Item | Notes |
|---|---|
| Smoke script | Automate the Phase 1/2 checks (surfaces, API auth, Dewey, egress, pairing link) into `deploy/smoke.sh` |
| CI image pinning | Pin the base digest (done) and publish a versioned tag per release |
| Metrics/logs | Gateway metrics (9090), sandbox OCSF events, denial logs; ship to the cluster stack |
| Upgrade tests | Gateway/sandbox image upgrades; seccomp/egress regression |
| Multi-arch (T112) | Only if a non-amd64 target appears |
| Model catalog (T111) | Add `models.opencode.ai` only if provider discovery is required |

**Exit criteria:** CI runs the smoke suite on every image/gateway change, and
dashboards cover gateway health and denials.

## 3.7 Project provisioning (R1, R12)

The OpenCode project is currently selected manually; a new sandbox defaults to
`/sandbox` (non-git, no AGENTS.md). This workstream makes the org/repo the
default project.

| Item | Notes |
|---|---|
| `OPENCODE_PROJECT_DIR` create option | Entrypoint `cd`s there before starting the service; the directory must exist at start |
| Org/repo registration at bootstrap | `bootstrap-org.sh` opens/registers the org root (AGENTS.md) and each repo (worktrees); the web UI picker remains the fallback |
| Project registry | List/track org and repo projects per sandbox; worktree view is per repo project |
| Multi-org | One service may host several projects; per-org sandbox/tab policy |

**Exit criteria:** a new sandbox opens the org/repo context without manual
steps, and `/worktrees` shows the repo worktrees.

## 3.8 Pre-population and seed volumes (R2, R13)

| Item | Notes |
|---|---|
| Seed PVC + `/seed` hook | `driver_config` supports existing PVCs only; mount read-only at `/seed`; `seed.sh` or `/seed/workspace` populates `/sandbox/src` before OpenCode |
| `allow_driver_config` | Gateway-wide; enable deliberately (any PVC in the sandbox namespace can be mounted) |
| RBAC/trust review | Restrict who can set driver config / create seed PVCs |
| True init containers | Only via the StatefulSet/PVC path (3.1); not the managed sandbox |

**Exit criteria:** a seeded workspace is ready before OpenCode starts, with no
post-start copy, and the trust model is documented.

## 3.9 Service-proxy auth and token refresh (R3, R6)

| Item | Notes |
|---|---|
| Basic/API clients | The exposure proxy strips `Authorization`; `bearer-passthrough` rejects Basic. Add an authenticating relay or a supported bearer flow |
| Pairing remains the browser auth | Keep pairing as the primary path; document the direct service UI (Basic over the local forward) |
| `okd` refresh without `oc` | `gw-discover.sh` currently needs `oc`; add a Keycloak client-credentials/refresh-token path and metadata recovery |
| Unattended refresh | systemd timer or gateway-side refresh; detect/repair `metadata.json` corruption |

**Exit criteria:** API clients can authenticate through the exposed service,
and an unattended environment keeps the gateway token fresh without `oc`.

## 3.10 Image, rollout, and versioning (R9, R15, R16)

| Item | Notes |
|---|---|
| Image size/startup | 6.5 GB image, ~6–7 min builds, slow first pull; slim layers/prepull/cache |
| Live image drift | Live sandbox is `2a882442`; current stream `b8d67431`; the seed hook `310dfb6` is unbuilt |
| Rollout | Document recreate/rollout, data-loss warning (PVC `reclaim=Delete`, `/tmp` ephemeral) |
| Kit/tool pinning | Kit tracked; UF tools/openspec inherit `dev`/2.0.0 from the pinned base (T109) |
| Language toolchains | Go present; `gcc`/`make` added (build15 `79f37ac49c0e`) for C repos |
| Plugin dependencies | Plugin `node_modules` baked (build15 `79f37ac49c0e`); MCPs connect after startup |

**Exit criteria:** new sandboxes converge on the current image within an agreed
startup budget, and drift is visible.

## 3.11 Multi-project, security, and automation (R12–R14)

| Item | Notes |
|---|---|
| Multi-project/org | Registry, per-repo projects, per-org sandboxes/tabs |
| Security review | `allow_driver_config`, seed PVCs, service exposure auth, GH token, proxy trust |
| Smoke/e2e | Automate surfaces, MCPs, commands, projects, worktrees, egress, pairing |
| Observability | Gateway config drift, proxy 5xx, token expiry, metadata corruption, PVC health (3.6) |

**Exit criteria:** CI runs the smoke suite, trust points are reviewed, and
dashboards cover the gateway/workspace health.

## Known risks

1. **Hypershell/Helm drift** — the base-domain patch is not yet upstream; an
   upgrade can break public URLs until re-applied.
2. **Workspace persistence remains unproven** (T110) — do this before storing
   real work.
3. **Token friction** — the ~5-minute `okd` runner token is mitigated by
   `gateway.sh` but still a manual/unattended-timer dependency.
4. **Single node** — no HA; gateway and workspace share one failure domain.
5. **Image drift** — UF tools report `dev`; pinning the base digest makes builds
   reproducible but not semantically versioned.
6. **Project selection is manual** (R1) — a new sandbox defaults to `/sandbox`;
   the org/repo must be opened.
7. **Proxy auth limits** (R3) — Basic/API clients cannot authenticate through
   the exposed service; pairing only.
8. **Live image drift** (R15) — the running sandbox predates the current image
   and the seed hook; a recreate loses `/tmp` sessions and the worktree test.

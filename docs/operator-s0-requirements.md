# S0 — Contract capture and shadow scaffolding (deep review)

Status: **implemented and shadow-verified 2026-11-25.** This is the original
design review, kept as the record of what was measured before implementation.
The delivered state, the success-criteria evidence and the bootstrap are in
`joczbox-operator/specs/001-workspace-operator-s0/shadow-results.md`. Written
2026-11-24 from live inspection of the `okd` cluster and the installed CLI.
Parent: [`operator-migration.md`](operator-migration.md).

> **Decisions since this review.** Where this document disagrees with the
> operator spec, the spec wins:
> - **Q2**: the gateway client is `ai-openshell/sdk-go` v0.1.7 behind our
>   interface, not the CLI. The CLI remains only the policy-apply fallback.
> - **Q4**: discovery is the hypershell `Gateway` record; the `grpcroutes`
>   fallback was removed, so there is one discovery path by design.
> - **Single namespace**: the operator runs with a `Role` in `joczbox`, so the
>   `Sandbox` informer, gateway-namespace reads and cluster-scoped `grpcroute`
>   access are gone.
> - **Conditions** are `Valid`/`Deployed`/`Ready`/`GatewayReachable`; the earlier
>   `SandboxFound`/`Exposed`/`PolicyLoaded` set was replaced by the
>   reference-operator convention.
> - **Two grants**, not one: the management API (`aud=hypershell-api`) and the
>   gateway (`aud=<gateway client>`) cannot share a Keycloak client.
> - **Events** are deferred (no consumer; keeps the audit claim status-only).
> - **Fixtures** are status-only for S0; the broader object capture arrives with
>   exposure ownership.

S0 exists to make later steps cheap: a gateway client with real credentials, a
read-only `Workspace` controller that mirrors reality, and golden fixtures that
prove parity. It must not create, mutate, or delete anything.

## 1. S0 scope

**In:** repository scaffold; `Workspace` CRD v1alpha1 (spec + status); gateway
client interface with a CLI-backed implementation; OIDC credentials and token
refresh; gateway discovery; read-only reconciler filling status/conditions;
golden fixtures and a normalised diff tool; shadow deployment runbook.

**Out:** any write to the gateway or cluster (no finalizer, no adoption action,
no policy apply); exposure ownership (S2/S3); secrets (S4); egress (S5);
lifecycle (S6); bootstrap (S7); image rollout (S8).

## 2. Facts established (2026-11-24)

These are measured, not assumed, and they constrain the design.

| Fact | Evidence |
|---|---|
| Active gateway is Hypershell-managed | `openshell status` → `Server: https://gw-openshell-example.gw.example.com`, `Version: 0.1.6-rhaiv.4`, `Authentication: Authenticated (OIDC)` |
| Gateway identity is discoverable, not fixed | `oc get grpcroute -A -l app.kubernetes.io/name=openshell` → namespace `openshell-example`, host `gw-openshell-example.gw.example.com` |
| OIDC config is readable | ConfigMap `openshell-gateway-config` → `issuer=https://keycloak.example.com/realms/hypershell`, `audience=3LvCTLg6l3GG1XNl1Z3N5ZWXNKe`, roles claim `hypershell.roles` |
| Auth tokens are Keycloak client-credentials, short-lived | `gw-discover.sh` exchanges `fullsend-runner` client creds and writes `~/.config/openshell/gateways/okd/{metadata.json,oidc_token.json}` |
| The CLI has structured output | `sandbox get/list -o json`, `policy get -o json`, `service list -o json` |
| Sandbox state is rich enough for status | `sandbox get -o json` → `phase`, `conditions[]`, `current_policy_version`, `policy_source`, `policy` (document), `labels`, `annotations`, `created_at` |
| Exposure state is separate from sandbox state | `service list -o json` returns `{sandbox, service, target_port, url, authorization_mode, workspace}`; `endpoint_statuses` on the sandbox was empty for an exposed sandbox |
| Sandboxes accept labels/annotations at create, not after | `sandbox create --label/--annotation`; existing `sandbox-3` has `labels: {}`; no `sandbox label` subcommand |
| Lifecycle verbs exist beyond create/delete | `sandbox stop/start/suspend/resume`, `restart-policy` |
| Templates, providers, settings are first-class | `sandbox template`, `provider create/refresh`, `settings get/set`; `created_from_workload_template` in get output |
| CLI and server versions already skew | CLI package `openshell-0.1.7-1.fc44`; server `0.1.6-rhaiv.4` |
| Non-interactive OIDC hooks exist | CLI env vars include `OPENSHELL_OIDC_CLIENT_SECRET`, `OPENSHELL_GATEWAY_ENDPOINTS`, `OPENSHELL_SYSTEM_GATEWAY_DIR`, `OPENSHELL_WORKSPACE` |
| The `gateway.ogo.aknochow.io` CRDs were inert and have been removed | They existed with an orphan `OpenShellGateway/openshell` (`phase: Running`, namespace `ogo` absent) and no controller; removed 2026-11-24, `oc api-resources` now shows no such types |
| A size knob exists upstream, not through Hypershell | `OpenShellGateway.spec.sandbox.workspaceStorageSize: 2Gi` (observed before removal) — evidence for T101, not a usable field here |
| Unqualified `oc` lookups can fail transiently after CRD churn | Right after the removal, `oc get grpcroute -A` answered "server doesn't have a resource type"; the same query worked on the next invocation. During that window `gw-discover.sh` discovered an empty host and wrote `gateway_endpoint: "https://"`, breaking the CLI until re-run |
| Legacy sandboxes are gone | `uf-phase1` (and its pod/PVC/routes/services) and stopped `fs-tri-bd7234328cfa` were deleted 2026-11-24; `sandbox list` and `service list` show only `sandbox-3`, and `sandbox-3` answers 200 |
| A Go SDK exists and works against this gateway | `github.com/ai-openshell/sdk-go` (local `<workspace>/src/github.com/ai-openshell/sdk-go`, `v0.1.9-9-gac99e3b`, Apache-2.0). Builds offline with Go 1.26. A read-only spike using `oidc.NewClientCredentialsAuth` returned `version=0.1.6-rhaiv.4`, `sandbox-3` `Ready` with 4 conditions and policy v2, one service endpoint (15000, auth=strip), and policy revision 2 hash `37cb28bd…` — matching the applied policy |
| Delete reporting races termination | `sandbox delete uf-phase1` returned `failed to delete 1 sandbox` although the gateway log shows `DeleteSandbox ... completed successfully`; a second call said `already deleted`. The post-delete verification runs while the workload pod/PVC are still Terminating |

Two consequences:

1. **The ogo CRDs are gone, so there is nothing to choose.** The Hypershell
   install is the only target. (Had they remained, they were unusable: no
   controller ran.)
2. **The CLI is the only mature gateway client.** There is no Go SDK in evidence
   and no proto in the repo; `-o json` on every read makes a subprocess client
   viable and testable.

## 3. Requirements

Numbered so they can become tickets and acceptance criteria.

### R1 — Repository scaffold

- New Go module in `joczbox-operator`, layout per the reference operator.
- `make` targets for generate/manifests/install/test/lint; manager image build.
- Pin: Go, controller-runtime, Kubernetes libs, and the **`openshell` CLI
  version** the manager image ships.
- No CRD is installed on a shared cluster by default (`make install` only
  against the dev namespace).

### R2 — `Workspace` CRD v1alpha1

- Group/domain and plural per Q7; shortnames; printer columns
  (`Phase`, `Sandbox`, `App URL`, `Age`).
- Spec is **minimal and observable** (see §5); no field that S0 cannot report on.
- Status is derived only from gateway + k8s reads, never from spec.
- Validation: required fields, enum for `exposure.mode`, size pattern; prefer
  CEL over webhooks (Q12) so there is no second component to deploy in S0.
- `subresources: status`; no finalizer logic in S0.

### R3 — Gateway client interface

Read-only surface for S0:

```go
type Gateway interface {
    Status(ctx) (GatewayStatus, error)              // version, reachability, auth mode
    ListSandboxes(ctx, ListOptions) ([]Sandbox, error)
    GetSandbox(ctx, name) (Sandbox, error)          // phase, conditions, policy, labels
    ListServices(ctx) ([]Service, error)            // exposure truth
    GetPolicy(ctx, sandbox string) (Policy, error)  // effective, with version
}
```

Semantics that must be tested, not assumed:

- **Error taxonomy:** `NotFound`, `Unauthenticated`, `Unavailable`, `Invalid`,
  `Unknown`. The SDK already exposes this set as typed `ErrorCode` values, so the
  operator maps rather than parses. No human-formatted output is inspected.
- **Delete reporting is unreliable by design:** the CLI may report failure after
  a *successful* delete because its verification races pod/PVC termination
  (observed 2026-11-24). The interface must therefore expose `Delete` as
  idempotent — re-read state to decide success — and S6 must treat
  "still Terminating" as progress, not as an error.
- **Timeouts and retries:** per-call deadline; retry only `Unavailable`; no
  retry on auth failure (a refresh is attempted once, then fail closed).
- **Idempotency:** read methods are safe; the interface must not expose writes
  in S0 at all (compile-time prevention).
- **Concurrency:** bounded parallel reads; no unbounded fan-out per reconcile.
- **Logging:** commands, exit codes, and durations at debug; never tokens, never
  environment values, never full policy on error.

### R4 — Credentials and token lifecycle

- Dedicated OIDC client (Q3) with client-credentials grant against the
  hypershell realm; audience must match the gateway's `audience`.
- Token held in memory with expiry tracking and refresh at ~60% of TTL; a small
  file cache only if the CLI path requires it.
- CA trust: read `openshell-ca-tls` (or the gateway TLS secret) and pass through
  without disabling verification. `--gateway-insecure` must never be used in
  the manager.
- Fail closed: if credentials are missing or the gateway is unreachable, status
  reports a condition and the controller backs off; it must not block startup.
- Startup self-test: one `Status` call; log gateway version and auth mode.

### R5 — Read-only reconciler

- Watches `Workspace`; also requeues on a fixed interval (Q10) because the
  gateway has no watch. Additionally watches `agents.x-k8s.io` `Sandbox` CRs
  read-only: OpenShell creates one per sandbox (labeled
  `openshell.ai/managed-by=openshell`), and its `Ready`/`Suspended` conditions
  and pod identity corroborate the gateway's phase without extra write scope.
- Maps one CR to at most one sandbox (Q5); claims are explicit and checked
  against other CRs to prevent two CRs reporting the same sandbox.
- Status fields: `phase`, `sandboxName`, `gatewayVersion`, `policyVersion`,
  `exposedServices[]`, `conditions[]`, `observedGeneration`, `lastReconcileTime`.
- Conditions: `Ready`, `GatewayReachable`, `SandboxFound`, `Exposed`,
  `PolicyLoaded`. Each with `reason`/`message` and transition time.
- Must be **pure**: no `Create/Update/Patch/Delete` calls except the status
  subresource. Enforced by an RBAC that cannot write, plus a unit test using a
  recording client.
- Events only on condition transitions (avoid per-poll noise).

### R6 — Shadow deployment safety

- `--read-only` (default true in S0) flag; the binary refuses to start with
  write capability until S2.
- RBAC: namespaced read (configmaps/secrets in the gateway namespace), minimal
  cluster-scoped `get/list` on `grpcroute` for discovery (Q4), no write verbs.
- Deployable in the `joczbox` namespace with leader election off (single
  replica) for S0.
- Metrics: `reconcile_total{result}`, `gateway_request_duration_seconds`,
  `gateway_auth_failures_total`, `sandbox_not_ready` gauge.

### R7 — Fixtures and parity harness

- Capture (redacted): `sandbox get -o json`, `policy get -o json`, `service list
  -o json`, plus the k8s objects a later step will own (`HTTPRoute`,
  `BackendTrafficPolicy`, PVC, workload pod, image puller RoleBinding).
- Normalisation: drop `resourceVersion`, `uid`, `managedFields`, timestamps,
  token/annotation values matching a redaction list; sort lists; canonical JSON.
- Tool: `hack/capture-golden.sh` (uses the CLI) and `hack/parity-diff.sh`
  (normalised diff), both runnable in CI.
- Fixtures live in the operator repo (Q11), not in `joczbox-image`.

### R8 — Documentation

- CRD reference generated from types.
- Shadow runbook: deploy, read status, interpret conditions, uninstall.
- Explicit "S0 cannot change the cluster" statement plus the RBAC that proves it.

### R9 — Non-functional

- Unit coverage for renderers/parsers ≥ 80%; fake-gateway tests for every error
  class; one envtest for CRD validation/status.
- Deterministic reconcile (no map-order flakiness in status lists).
- Manager starts in < 5 s without the gateway reachable.

## 4. Adoption and identity rules (S0 only reports)

- A `Workspace` names its sandbox explicitly (`spec.sandbox.name`, or derived
  from the CR name); status echoes the observed name.
- Because sandbox labels cannot be added after creation, the CR — not the
  sandbox — carries the ownership annotation. New sandboxes get
  `joczbox.kieley.io/workspace=<cr>` as a create-time label from S6 onward.
- If two CRs name the same sandbox, both go `Ready=False, reason=DuplicateClaim`
  and no further reporting happens for that sandbox.
- If the sandbox exists but the gateway is unreachable, `GatewayReachable=False`
  and the previous status is preserved (no flapping to `Unknown`).

## 5. CRD draft (spec fields S0 must support)

```yaml
apiVersion: <group>/v1alpha1
kind: Workspace
metadata:
  name: joczbox            # org slug; see Q5
spec:
  org: github.com/joczbox
  sandbox:
    name: sandbox-3        # explicit today; generated later
  image:
    stream: joczbox-image
    digest: ""             # empty = follow the stream's current tag
  size: 2Gi                # reported only; applied in S6
  exposure:
    mode: service          # service | none
    port: 15000
    baseDomain: gw.example.com
    originRewrite: true
  egressPolicyRefs: []     # reported only until S5
  secrets:
    runtime: joczbox-runtime
    github: joczbox-gh
  project:
    dir: /sandbox/src/github.com/joczbox
```

Status (abridged): `phase`, `sandboxName`, `gatewayVersion`, `gatewayAuthMode`,
`policyVersion`, `exposedServices[{name,port,url,authorizationMode}]`,
`conditions[]`, `observedGeneration`, `lastReconcileTime`.

## 6. Shadow verification plan

1. Deploy read-only alongside `sandbox-3`; apply a CR that names it.
2. Assert status matches a hand-captured baseline within one interval, twice in
   a row (idempotent).
3. Assert no writes: audit log shows no write verbs from the operator
   ServiceAccount; plus the RBAC has none.
4. Kill the gateway token (wait past expiry) → `GatewayReachable=False` then
   `True` after refresh, with no crash and no status churn beyond the condition.
5. Delete the sandbox (in a throwaway namespace, not `sandbox-3`) → status
   reports `SandboxFound=False` without recreating it.

## 7. Test plan

| Layer | Coverage |
|---|---|
| Unit | JSON → domain mapping, error classification, normalisation, token expiry math |
| Fake gateway | Interface fake replaying recorded fixtures; every error class |
| Envtest | CRD validation, status subresource, printer columns, duplicate-claim handling |
| Golden | `capture-golden.sh` then `parity-diff.sh` on the same input is empty |
| Lab (manual, S0) | Shadow run against `sandbox-3` per §6 |

## 8. Questions that need answers before implementation

Each has a recommendation; **Blocking** means it changes the code shape.
Q1 and Q2 are settled; the rest are open.

**Also relevant:** [`operator-agent-sandbox-impact.md`](operator-agent-sandbox-impact.md)
— OpenShell already materialises each sandbox as an `agents.x-k8s.io` `Sandbox`
CR owned by the gateway. S0 should add a `Sandbox` informer as a status source
(never a write target), which also gives the operator k8s-native conditions
without extra scopes beyond `sandboxes` get/list/watch.

**Pending:** [`operator-hypershell-integration.md`](operator-hypershell-integration.md)
proposes replacing Q3 (credential provisioning) and Q4 (discovery) with calls to
the hypershell API — gateway records for discovery, gateway service accounts for
credentials. If adopted, both questions close without a Keycloak bootstrap or
cluster-scoped RBAC.

| # | Question | Options | Recommendation | Blocking |
|---|---|---|---|---|
| ~~Q1~~ | ~~Which gateway is the target: Hypershell or the `gateway.ogo.aknochow.io` CRDs?~~ | **Resolved 2026-11-24** — the ogo CRDs (and the orphan `OpenShellGateway/openshell`) were removed; Hypershell is the only target | — | No |
| ~~Q2~~ | ~~How does the operator talk to the gateway?~~ | **Resolved 2026-11-24: option (b)** — `ai-openshell/sdk-go` pinned at **v0.1.7** behind our own `Gateway` interface. Typed errors, in-memory client-credentials, `Watch`/`WaitReady`, pagination/labels, create-time policy/exposures, `DeleteOptions.AllowMissing`. The one gap — applying a policy document to a live sandbox — is a narrow CLI fallback specified in [`operator-policy-fallback.md`](operator-policy-fallback.md) | — | No |
| ~~Q3~~ | ~~Credentials: which OIDC client, and who creates it?~~ | **Resolved 2026-11-24:** hypershell is adopted. The operator authenticates as a `joczbox-operator` service account and requests a per-gateway `OpenShellGatewayServiceAccount`; the relay uses a `joczbox-relay` public client. Bootstrap YAML + `oc apply` for phase 1, OLM bundle later. See [`operator-hypershell-integration.md`](operator-hypershell-integration.md) §6a | — | No |
| ~~Q4~~ | ~~Gateway discovery vs static config, and the RBAC cost~~ | **Resolved 2026-11-24:** discovery via the hypershell `Gateway` record (namespace, route, version, phase) — no cluster-scoped RBAC. Direct `grpcroutes` discovery remains the fallback behind a config switch | — | No |
| ~~Q5~~ | ~~Is a `Workspace` one org or one sandbox?~~ | **Resolved 2026-11-24:** one CR per org; sandbox name defaults to the CR name, `spec.sandbox.name` is the adoption override; a set-but-missing sandbox is an error, a changed override is a confirmed "move", and deletion requires confirmation. Multi-instance becomes `spec.instances` later | — | No |
| Q6 | Namespaced or cluster-scoped CR? | (a) namespaced in `joczbox`; (b) cluster-scoped | **(a)** — simpler RBAC; the gateway's own `workspace` field stays `default` | No |
| ~~Q7~~ | ~~API group and shortname~~ | **Resolved 2026-11-24: `joczbox.kieley.io`, shortname `jbws`** | — | No |
| Q8 | Ownership markers and field manager | labels/annotations on CR and (from S6) sandbox; SSA manager name | `app.kubernetes.io/managed-by=joczbox-operator`, `joczbox.kieley.io/workspace=<cr>`, manager `joczbox-operator` | No |
| Q9 | Which spec fields are authoritative in v1alpha1? | the §5 set or a smaller one | **§5 as-is**, marking `size`/`egressPolicyRefs`/`secrets` as reported-only until their steps | No |
| Q10 | Reconcile cadence and drift policy | fixed interval (30/60/120 s), CR-change only, or both | **both**, 60 s default, configurable; status churn limited to condition changes | No |
| Q11 | Where do fixtures live, and what is redacted? | operator repo vs image repo | **operator repo**; never capture secret values, token values, or full env; hash/omit | No |
| Q12 | Kubernetes/OKD floor and validation style | CEL vs webhook; OKD 4.x only? | **CEL, OKD 4.14+** (matches the cluster); no webhook in S0 | No |
| Q13 | GH token model: env-from vs provider | (a) `--env-from` from a Secret; (b) `openshell provider` | decide by S4; for S0 only record both as valid `CredentialRef` shapes | No (defer) |
| Q14 | Version-skew policy (CLI 0.1.7 vs server 0.1.6-rhaiv.4) | pin CLI to server, allow tested skew, or use `--gateway-endpoint`+JSON only | **pin the CLI minor, test skew in CI**; fail closed on unknown JSON schema | No |
| Q15 | Does the operator need a stop/start-based persistence story before S6? | ignore for now / validate `sandbox stop|start` preserves the workspace | **validate during T110**, not S0; it may make S8 rollout safe without recreate | No |

## 9. Work breakdown

| Ticket | Content | Depends on |
|---|---|---|
| S0-a | OIDC credentials + gateway discovery + `Status`/`List*`/`Get*` read client (CLI impl), with error taxonomy and tests | Q2, Q3, Q4 |
| S0-b | Golden capture + normalisation + parity diff scripts and fixtures | S0-a |
| S0-c | Scaffold + `Workspace` CRD v1alpha1 (spec/status/CEL) + envtest | Q5, Q6, Q7, Q12 |
| S0-d | Read-only reconciler (status/conditions, duplicate-claim, requeue) | S0-a, S0-c |
| S0-e | Shadow RBAC, metrics, events, runbook; deploy beside `sandbox-3` | S0-d |
| S0-f | §6 shadow verification executed and recorded | S0-e |

Sequencing: `S0-a` first (it is useful to the existing scripts even before the
operator exists), then `S0-b`, then `S0-c`/`S0-d` in parallel, then `S0-e`/`S0-f`.

## 10. Risks for S0

1. **Undocumented CLI file contract** — the token/metadata files are not a public
   API; pin the CLI and self-test on startup.
2. **Identity drift and discovery fragility** — the namespace hash changes on
   reprovision, and discovery of *other* resources is not always stable
   (a transient failure after CRD churn produced an empty endpoint). Discovery
   must run per reconcile, use fully-qualified API names through client-go (never
   `oc`), validate before trusting a result, and report a condition instead of
   proceeding with a partial config.
3. **Error classification by string matching** — mitigate with fixtures covering
   auth expiry, not-found, and gateway-down.
4. **Schema lock-in** — group/name/field decisions are expensive to reverse
   (Q1, Q5, Q7); settle them before `S0-c`.
5. **Accidental write** — prevent structurally (RBAC + interface + flag), not by
   review.

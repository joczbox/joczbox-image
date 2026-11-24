# Operator migration — incremental path (proposal)

Status: **exploration only, nothing implemented.** Written 2026-11-23 against
image `a8af12f5…`, sandbox `sandbox-3`, and the scripts in this repository.

The operator itself will live in `github.com/joczbox/joczbox-operator`. This
document stays here because the scripts, the requirements, and the evidence for
every behaviour the operator must reproduce are all in this repository.

## 1. Purpose and non-goals

**Purpose.** Replace the imperative shell workflow (`deploy/phase1`,
`deploy/phase2`, `deploy/sandbox`) with a Kubernetes operator that reconciles a
declared workspace, one reconciler at a time, with no big-bang cutover.

**Non-goals (for now).** No CRD is applied, no controller code is written, no
cluster object is created by this document. It exists to fix the sequence,
ownership boundaries, and acceptance criteria before code.

## 2. What has to be owned (inventory)

Every script mutates something. The table below is the migration backlog, and
the "operator candidate" column is the ownership decision.

| Script | What it mutates | Kind | Operator candidate |
|---|---|---|---|
| `phase1/namespace.yaml` | namespace `joczbox` | cluster bootstrap | **No** — install-time (Helm/OLM) |
| `phase1/buildconfig.yaml` + `build.sh` | ImageStream, BuildConfig, Build | image pipeline | **Later (S8)** — `ImageBuild` CR or keep BuildConfig + watch |
| `phase1/ensure-image-pull.sh` | RoleBindings for `system:image-puller` in every namespace hosting the sandbox SA | RBAC, cluster-scoped discovery | **Yes (S4)** — reconcile on SA/namespace watch |
| `phase1/create-sandbox.sh` | OpenShell sandbox (gateway object), env/`--env-from`, policy, entrypoint | external API + secrets | **Yes (S6)**, secrets in S4 |
| `phase1/forward.sh` | host port-forwards, prints tokens | developer-local | **No** — stays a CLI convenience |
| `phase1/teardown.sh` | stop forwards, delete sandbox | external API | **Yes (S6)** — finalizer |
| `phase1/capture-runtime-secret.sh` | copies generated password into a Secret | secrets | **Superseded (S4)** — the operator generates the password |
| `phase2/apply.sh` | `service expose` (2 ports), HTTPRoute, BackendTrafficPolicy (`Origin` rewrite, timeouts) | external API + k8s | **Yes (S3)** |
| `phase2/pair.sh` / `scripts/k8s-pair.sh` | in-sandbox `opencode pair`, rewrites URL | in-sandbox exec | **Yes (S9)** — `PairingToken` CR / API instead of exec |
| `phase2/gateway.sh`, `gw-discover.sh` | refreshes the ~5-minute `okd` token | host auth | **Replaced (S0)** — operator holds service credentials |
| `phase2/enable-service-domain.sh` | patches a Helm-managed gateway ConfigMap (`server_sans`) | gateway platform config | **No** — Helm value / upstream fix (T124) |
| `sandbox/bootstrap-org.sh` | in-sandbox `oczjflow init`, tabs, session | in-sandbox exec | **Yes (S7)** |
| `sandbox/sync-repo.sh` | git bundle → clone inside sandbox | in-sandbox exec | **Yes (S7)** or seed volume (R2) |
| `smoke.sh` | nothing (asserts) | test harness | **No** — becomes the acceptance suite |

Two observations that shape everything:

1. **Half the state is not Kubernetes.** Sandboxes, service exposure, and policy
   are OpenShell gateway objects. The gateway is a gRPC service
   (`openshell.v1.OpenShell/*` appears in its logs) reached through the
   `openshell` CLI today. The operator needs a gateway client (S0) and its own
   credentials, which also retires the `oc`-based token refresh.
2. **The workflow is already declarative in intent.** `create-sandbox.sh` +
   `apply.sh` + a policy file are a hand-executed reconcile loop. The operator
   formalises it; it does not invent new behaviour.

## 3. Ownership boundaries

| Domain | Owner after migration | Notes |
|---|---|---|
| `Workspace`/`EgressPolicy`/`ImageBuild` CRs | operator | Declared intent, defaults, validation |
| OpenShell sandbox lifecycle | operator → gateway API | Adopt existing, then create/delete |
| Service exposure | operator → gateway API | Same call `apply.sh` makes |
| HTTPRoute / BackendTrafficPolicy | operator | Pure k8s, already debugged |
| Secrets (`runtime`, `gh`) | operator | Generated or referenced; never re-rendered from literals |
| Image pull RBAC | operator | Cluster-scoped reads; namespace-scoped writes |
| Namespace, gateway ConfigMap, wildcard domain | install-time (Helm/OLM/upstream) | Not per-workspace |
| Port forwards, `gh.env`, local Zellij attach | developer tooling | Not cluster state |
| Sandbox *workload* pod | OpenShell gateway | Operator must never own the pod directly |

The last row is the main conflict risk: the gateway owns the workload and may
restart it. The operator owns only the *Sandbox* object and must treat pod
changes as drift to report, not to fight.

## 4. Target model (sketch, not applied)

```text
Workspace (joczbox.kieley.io/v1alpha1)
  spec:
    org: github.com/joczbox
    image: { stream: joczbox-image, digest: sha256:… }   # digest optional
    workspaceSize: 2Gi
    secrets: { runtime: joczbox-runtime, github: joczbox-gh }
    egressPolicyRefs: [lab-inference, github, org-web]
    exposure:
      service: { port: 15000, baseDomain: gw.example.com, originRewrite: true }
      webClient: disabled            # 4096 remains forward-only for now
    project: { dir: /sandbox/src/github.com/joczbox }
    seed: { claim: workspace-seed }  # read-only /seed
    bootstrap: { org: true, repos: [joczbox-image] }
  status:
    phase: Ready | Pending | Degraded | Deleting
    sandboxName: sandbox-3
    endpoints: { app: https://…--svc…/ }
    conditions: [Ready, Exposed, PolicyLoaded, Seeded, ImagePulled]
    observedGeneration, imageDigest, lastReconcile
```

Companion CRDs, split by ownership and change frequency:

| CRD | Why separate |
|---|---|
| `EgressPolicy` | Shared across workspaces; changes often; maps 1:1 to `network_policies` |
| `ImageBuild` | Build lifecycle and digest promotion, independent of a workspace |
| `PairingToken` (S9) | Short-lived, one-shot, must never be stored in a workspace spec |
| `WorkspaceClass` / `OrgProfile` (optional) | Defaults for size, egress set, bootstrap |

Deliberately **not** in v1: renaming workspaces, in-place image upgrades
(persistence is unproven), multi-cluster, per-user workspaces.

## 5. Infrastructure needed before step 1 (one-off, shared)

These are prerequisites that would otherwise be re-litigated in every step:

1. **Gateway client library** wrapping the gRPC API (create/delete/get sandbox,
   expose/unexpose service, set/get policy, exec, upload). One implementation
   used by both the operator and (temporarily) the remaining scripts, so parity
   is real and not "looks the same".
2. **Operator credentials** — a service account + Keycloak client-credentials
   flow, with in-memory refresh and metadata repair. This retires
   `gw-discover.sh`/`oc` from the operator path (R6/T125).
3. **Ownership markers** — labels `app.kubernetes.io/managed-by=joczbox-operator`
   and `joczbox.kieley.io/workspace=<name>`, plus
   `joczbox.kieley.io/adopted-from-script: "true"` for pre-existing objects.
4. **Server-side apply** with field manager `joczbox-operator`, so adopting an
   object does not rewrite fields another owner set.
5. **Parity harness** — render the objects a shell step would produce
   (`oc get -o yaml` + gateway get, normalised) and diff against operator
   output. Fixtures live in `testdata/golden/`.
6. **Dry-run mode** (`--dry-run=shadow`) that logs the diff it *would* apply and
   emits an event, so the operator can run beside the scripts without acting.

## 6. The incremental path

Each step is independently shippable, leaves the cluster working, and ends with
the smoke suite green. "Replaces" means the script stops being the source of
truth for that domain; it stays in the repo until the step's acceptance is
demonstrated twice (once scripted, once operator).

### S0 — Contract capture and shadow scaffolding

> Detailed requirements, measured gateway facts, and the decisions that must be
> answered first are in [`operator-s0-requirements.md`](operator-s0-requirements.md).

- **Do:** inventory table above, golden fixtures from `sandbox-3`, gateway
  client skeleton, operator scaffold from the reference template, `Workspace`
  CRD with `spec` only, controller that **reads** and fills `status`. Add a
  read-only `agents.x-k8s.io` `Sandbox` informer: OpenShell materialises every
  sandbox as a `Sandbox` CR (owned by the gateway), and its conditions/pod
  identity are the best k8s-native status source.
- **Replaces:** nothing.
- **Exit:** `kubectl get workspaces` shows `sandbox-3` with `phase: Ready`,
  correct endpoint, and conditions derived from live state; no writes occur
  (verified by audit logs / `--dry-run=shadow`).
- **Risk:** none to the workload; the risk is schema churn. Keep `v1alpha1`
  internal until S3.

### S1 — Status, conditions, events

- **Do:** conditions (`Ready`, `Exposed`, `PolicyLoaded`, `Seeded`), events on
  transitions, metrics (`reconcile_total`, `sandbox_not_ready_seconds`).
- **Replaces:** ad-hoc `openshell sandbox get` checks in runbooks.
- **Exit:** `kubectl describe workspace` explains a broken sandbox without
  reading logs; smoke can assert on conditions instead of CLI output.

### S2 — Own the Kubernetes half of exposure

- **Do:** render `HTTPRoute` + `BackendTrafficPolicy` (per-sandbox name,
  gateway namespace, `Origin` rewrite, streaming timeouts) from
  `spec.exposure`; adopt the existing objects; no gateway calls yet.
- **Replaces:** the *route* half of `phase2/apply.sh`.
- **Exit:** deleting the route causes recreation with an identical, normalised
  spec; app still answers 200 and anonymous API still 401; parity diff empty.
- **Why first:** pure Kubernetes, already debugged, and it exercises adoption,
  SSA, and the gateway-namespace rule with zero external-API risk.
- **Rollback:** delete the CR's exposure block; `apply.sh` still works.

### S3 — Own service exposure (gateway API)

- **Do:** call `expose`/`unexpose` through the gateway client; put exposure
  state in `status.endpoints`; make idempotent (no-op when unchanged).
  Verified alternative for a future relay: agent-sandbox's `service: true`
  yields a stable `status.serviceFQDN`, so an authenticating relay (T122) can
  route per sandbox without the gateway's expose path.
- **Replaces:** the *expose* half of `phase2/apply.sh` and `pair.sh`'s URL
  handling.
- **Exit:** a fresh sandbox reaches "pairing link works in a browser" with only
  `kubectl apply -f workspace.yaml`; removing the exposure removes the hostname.
- **Risk:** double-expose or flap if the gateway reorders services — reconcile
  by desired-vs-actual set, not by call count.

### S4 — Own secrets and image-pull RBAC

- **Do:** generate `OPENCODE_SERVER_PASSWORD` when absent, own `joczbox-runtime`
  and `joczbox-gh` references, pass them to the gateway create call
  (`--env-from` equivalent), and stop `capture-runtime-secret.sh` from being
  needed. Never log secret values; redact in events. Also reconcile
  `system:image-puller` for the sandbox service account (the cluster-scoped
  discovery in `ensure-image-pull.sh`).
- **Replaces:** `capture-runtime-secret.sh`; the env plumbing in
  `create-sandbox.sh`; `ensure-image-pull.sh`.
- **Exit:** delete the sandbox and let the operator recreate it — the password
  is unchanged across recreates, and `/sandbox/tokens.env` matches the Secret.
- **Note:** this is the cheapest user-visible win (no rotating passwords), and
  it removes a documented footgun.

### S5 — Own egress policy

- **Do:** `EgressPolicy` CR → rendered `network_policies` → gateway
  `policy set`, with `status.loadedVersion`; support per-URL additions
  (`freshnews` today) without editing the repo file.
- **Replaces:** hand-edits to `scripts/k8s-sandbox-policy.yaml` and the
  `policy set` invocation. Policy *read* uses the SDK; live *apply* uses the
  narrow CLI fallback defined in [`operator-policy-fallback.md`](operator-policy-fallback.md).
- **Exit:** adding an endpoint to a CR makes it reachable within one reconcile;
  removing it denies again; a non-listed host stays `000`. Smoke covers
  allow + deny.
- **Risk:** the policy is a single whole-document replace, so concurrent policy
  CRs must be composed deterministically (one renderer, explicit ordering).

### S6 — Own sandbox lifecycle

- **Do:** create when absent (image digest, size, policy, env, project dir,
  seed), adopt when present (label + annotation), finalizer for delete with an
  explicit `joczbox.kieley.io/confirm-delete` annotation; never recreate on
  spec fields that do not require it.
- **Replaces:** `create-sandbox.sh`, `teardown.sh`.
- **Exit:** `kubectl apply` → Ready sandbox; `kubectl delete` → sandbox and its
  exposed service gone, route cleaned; unrelated spec edits cause no recreate.
- **Risk:** **data loss** on delete — verified: deleting the sandbox
  garbage-collects its PVC and Service, while `stop` retains them (see S8).
  Gate recreate-triggering fields behind an admission check, and never treat
  `stop` as deletion.

### S7 — Own bootstrap and seeding

- **Do:** run org bootstrap (AGENTS.md, session, tabs) and repo sync through the
  gateway exec API, idempotently, with `status.conditions[Seeded]`; prefer the
  `/seed` volume path when a seed PVC is declared.
- **Replaces:** `bootstrap-org.sh`, `sync-repo.sh`, the manual `opencode run`
  that registers the project.
- **Exit:** a brand-new sandbox shows the org project and worktree in the UI
  with no `sandbox exec` from a human.
- **Risk:** exec inside a sandbox is the least "Kubernetes-native" operation;
  keep it behind one interface with timeouts and idempotent scripts, and prefer
  the seed hook wherever possible.

### S8 — Own the image pipeline and rollout

- **Do:** `ImageBuild` CR (or BuildConfig watch) → digest in
  `status.imageDigest`; a `Workspace` may pin a digest or follow the stream;
  rollout is an explicit action. **Verified rollout path:** `stop` (agent-sandbox
  `operatingMode: Suspended`), patch `podTemplate.spec.containers[0].image`,
  `start` — the pod is recreated from the patched template on the same PVC, with
  `/sandbox` byte-identical. Prove it with a pod-UID change plus a data checksum.
  **Decided 2026-11-24:** ship this path behind a feature flag
  (`--enable-pod-template-rollout`, off by default), with the pod-UID +
  checksum verification as a precondition and an immediate abort if the gateway
  starts reverting `podTemplate`.
- **Replaces:** `build.sh`, manual digest copying, the "live sandbox is N builds
  behind" drift noted in the review.
- **Exit:** a build promotes to a digest, the operator rolls it out via
  stop/patch/start, data checks pass, and the workspace returns `Ready`.
- **Caveats:** the patch path is tolerated by the gateway but undocumented —
  request first-class support; processes restart, so there is no memory-state
  retention (`suspend` is rejected by the Kubernetes driver).

### S9 — Multi-org, pairing API, and retirement

- **Do:** one `Workspace` per org, quotas, per-org namespaces if required;
  `PairingToken` CR that mints a one-time link through the gateway instead of
  `exec`; retire the remaining scripts to thin wrappers that `kubectl apply` a
  manifest.
- **Replaces:** the rest of `deploy/`.
- **Exit:** onboarding a second org is one manifest + one pairing token; the
  shell tree is documentation, not the interface.

## 7. Parallel-run rules (the strangler discipline)

1. **One owner per object.** An object is either script-owned or
   operator-owned; the switch is the label + a documented freeze, never both.
2. **Adopt, don't recreate.** Adoption is label-driven and idempotent; the
   operator's first reconcile on an existing sandbox must be a no-op diff.
3. **Shadow before act.** Every new reconciler ships with `--dry-run=shadow`
   and runs at least one full smoke cycle before it writes.
4. **Scripts degrade into wrappers,** not deletions: `create-sandbox.sh`
   becomes `kubectl apply -f <(render workspace)`, so runbooks stay valid.
5. **Deletion always needs a second signal** (annotation or CLI flag) while the
   PVC is `reclaim=Delete`.

## 8. Testing strategy

| Layer | What |
|---|---|
| Unit | Renderers (route, policy, create payload) against golden fixtures |
| Envtest | CRD validation/defaulting, conditions, finalizer ordering, SSA adoption |
| Fake gateway | Interface with recorded responses; assert idempotency and error paths (token expiry, metadata corruption) |
| Lab e2e | `smoke.sh` unchanged, run against a throwaway `Workspace` (`example-sandbox-a-*`) on the `okd` gateway |
| Parity | Normalised diff of script-produced vs operator-produced objects, as a CI job until S9 |

## 9. Requirement traceability

| Requirement / finding | Lands in |
|---|---|
| HTTPRoute in gateway namespace, per-sandbox name | S2 |
| `Origin` rewrite for authenticated writes | S2 |
| Cookie pairing as browser auth | S3 (S9 for token issuance API) |
| Service-only exposure; 4096 forward-only | S3 (revisit with T122) |
| Egress per binary and per URL (`freshnews`) | S5 |
| Secrets: stable password + GitHub token | S4 |
| Image-pull RBAC for the sandbox SA | S4 |
| Gateway token refresh without `oc` | S0 infrastructure |
| Project provisioning / org bootstrap | S7 |
| Seed/pre-population (`/seed`) | S7 |
| Image drift, digest pinning, rollout | S8 |
| Persistence, sizing, backups | prerequisite for S6 rollout / S8 |
| Multi-org, quotas, retention | S9 |
| Observability (conditions, events, metrics) | S1, extended per step |

## 10. Risks

1. **Two reconcilers on one resource** — the gateway owns the workload. Treat
   pod churn as reported drift; never manage the pod.
2. **Data loss on recreate** — `reclaim=Delete`; gate aggressively until T110.
3. **External API drift** — the gateway is versioned (`0.1.6-rhaiv.4`); pin the
   client, fail closed on unknown responses.
4. **RBAC breadth** — cluster-scoped reads (namespaces, SAs) are needed for
   image-pull discovery; scope writes to the workspace namespaces.
5. **Policy composition** — whole-document replace; a single renderer must own
   composition or concurrent CRs will flap.
6. **Transition ambiguity** — both script and operator "work", masking a missed
   reconcile. Shadow mode plus parity diffs are the mitigation.
7. **CRD upgrades destroy sandboxes** — the agent-sandbox upgrade to v1.0.12
   removed `v1alpha1` and garbage-collected the live `sandbox-3` sandbox, pod,
   PVC and Service (2026-11-24). The operator must never delete/re-apply those
   CRDs and must document a storage-version/backup procedure.
8. **Undocumented rollout mechanism** — stop/patch-image/start works and is
   verified, but is not a supported API; pin behaviour with tests and fail
   closed if the gateway starts reverting `podTemplate`.

## 11. What stays outside the operator

- Namespace/RBAC bootstrap, the wildcard `server_sans` patch (Helm/upstream
  T124), and gateway installation.
- Host port-forwards, `gh.env`/`session-env.sh`, local Zellij attach.
- The sandbox workload pod and its image contents (the image is this repo's
  product; the operator consumes a digest).

## 12. Discovery tasks before S1

1. ~~**Does OpenShell expose sandbox CRDs?**~~ **Answered 2026-11-24:** no
   sandbox CRD exists for this install. The only OpenShell CRDs were
   `gateway.ogo.aknochow.io` (gateway/policy/provider) from a different,
   controller-less install, and they have been removed. S6 targets the gateway
   API, not a CRD.
2. **What is the gateway's service-to-service auth story?** Confirm a Keycloak
   client-credentials grant usable by an operator SA (replaces `gw-discover`).
3. **Is policy update atomic** for composed multi-CR policies, or does each
   `set` replace the document? (Determines S5's renderer design.)
4. **Does the gateway support a create-time seed volume and project dir** in the
   API (not just via `driver_config`)? Determines S7's shape.

## 13. Questions for the reference-operator review

To keep this operator consistent with the template, the review should answer:

- Scaffold: kubebuilder vs operator-sdk; Go version; controller-runtime version.
- Packaging: OLM bundle vs Helm chart first; CSV/CRD versioning conventions.
- Layout: single group vs multi-group; where external clients live
  (`internal/gateway`?) and how they are faked in tests.
- Conventions: condition helpers, event reasons, finalizer helpers, defaulting
  (webhook vs CEL), validation approach.
- Testing: envtest setup, golden-file style, e2e gating.
- RBAC: marker style, cluster-scope justification, generated vs hand-written.
- Release: versioning, image build pipeline, bundle publishing.

## 14. Suggested first tickets

1. `S0-a` — gateway client + token auth (no operator yet; also usable by
   scripts). Closes the 5-minute-token papercut early.
2. `S0-b` — golden fixtures for `sandbox-3` (objects + gateway state) and the
   parity diff script.
3. `S1-a` — read-only `Workspace` controller with conditions, running in shadow
   mode next to `sandbox-3`.

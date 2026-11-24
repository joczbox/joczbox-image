# Agent Sandbox impact (investigation)

Status: **exploration, nothing implemented.** 2026-11-24. Reviewed
`<workspace>/src/github.com/kubernetes-sigs/agent-sandbox` (HEAD `fff71a2e`,
`v1.0.12-27`) and the live cluster.

Question: how does `kubernetes-sigs/agent-sandbox` relate to the move from shell
scripts to a declarative operator? **It is already the runtime substrate
underneath OpenShell. It should be observed, not owned — and its suspend/resume
semantics may retire the persistence blocker (T110).**

## 1. What agent-sandbox provides

A SIG-Apps "sandbox orchestrator" for isolated, stateful, singleton workloads:

| Resource | Purpose |
|---|---|
| `Sandbox` (`agents.x-k8s.io/v1beta1`) | One stateful pod with stable identity, `volumeClaimTemplates`, `operatingMode` (Running/Suspended), `shutdownPolicy` (Delete/Retain) |
| `SandboxTemplate` (`extensions.agents.x-k8s.io`) | Reusable pod template for many similar Sandboxes |
| `SandboxClaim` | Allocate a Sandbox from a warm pool, abstracting the template |
| `SandboxWarmPool` | Pre-created Sandboxes for fast allocation |
| `sandbox-router` + Go/Python SDKs | Connectivity helpers for its own runtimes (sandboxd/python), not general port exposure |

It delegates isolation to RuntimeClasses (gVisor/Kata); it is not a sandbox
*service* platform.

## 2. It is already our substrate (live evidence)

`Sandbox/sandbox-3` exists in `openshell-example-default`, and the pod
is owned by it (`ownerReferences: Sandbox/sandbox-3`):

```text
labels:      openshell.ai/managed-by=openshell, gateway-id=d9137def5cbe1181,
             sandbox-name=sandbox-3, sandbox-id=<sandbox-id>-…, sandbox-workspace=default
podTemplate: image = joczbox-image@sha256:a8af12f5…
             command = /.openshell/runtime/openshell-sandbox --bootstrap /…/boundary.json
             env     = OPENCODE_PAIR_URL, OPENCODE_WEB_ORIGIN, OPENSHELL_SANDBOX_UID, …
             volumes = openshell-runtime, -state, -bootstrap, -pod-identity, -run
annotations: openshell.ai/sandbox-runtime-main-process-spec, -policy-generation,
             -supervisor-uid, -control-connection=runtime-initiated, …
shutdownPolicy: Retain
operatingMode:  Running
volumeClaimTemplates: workspace (2Gi RWO)  -> PVC workspace-sandbox-3
```

So OpenShell's Kubernetes compute driver creates one `Sandbox` CR per sandbox,
injects its supervisor runtime, and keeps the gateway's own record beside it.
The agent-sandbox controller (`agent-sandbox-system`) does the pod lifecycle;
the gateway talks to the supervisor.

## 3. Semantics that change our plan

From the project's own API documentation:

- **PVCs are owned by the Sandbox.** Each `volumeClaimTemplates` entry creates
  `workspace-<sandbox>`, "kept while the Sandbox is suspended or retained after
  expiry, so a resumed Pod reattaches it with its data. It is garbage collected
  when the Sandbox object is deleted."
- **`operatingMode: Suspended`** terminates the backing pod but keeps the
  Sandbox object and volumes; **resume** creates a new pod from the *current*
  `podTemplate` and reattaches the volumes.
- **`podTemplate` changes do not affect a running pod**; they take effect at the
  next pod creation (pod deletion or resume).
- **`shutdownPolicy: Retain`** keeps the Sandbox (status `Expired`) on expiry;
  it does not survive an explicit `Sandbox` deletion.

## 4. Ownership boundary

OpenShell is the owner (`openshell.ai/managed-by=openshell`) and the sandbox's
supervisor authenticates to a gateway that already knows its sandbox id and
token (`control-connection: runtime-initiated`). A `Sandbox` CR created outside
the gateway would have no gateway record and no bootstrap material, so it would
not become a usable OpenShell sandbox.

**Therefore: our operator must not create, mutate or delete `Sandbox` CRs.** It
observes them. `SandboxTemplate`/`Claim`/`WarmPool` are agent-sandbox features
that OpenShell does not currently use, so they are not a shortcut around the
gateway API either.

## 5. Impact per step

| Step | Impact |
|---|---|
| **S0/S1** status | Positive: watch `Sandbox` CRs for k8s-native conditions/pod identity, correlated by name and the `openshell.ai/*` labels, alongside the authoritative gateway read. Adds a second status source without new RBAC beyond `sandboxes` get/list/watch. |
| **S2/S3** exposure | None. OpenShell exposes ports through its own boundary/supervisor services plus our HTTPRoute; the agent-sandbox router serves its own runtimes, not arbitrary sandbox ports. |
| **S4** secrets | None. |
| **S5** policy | None. |
| **S6** lifecycle | Unchanged: create/delete through the OpenShell API. Deletion garbage-collects the PVC (data loss). `shutdownPolicy: Retain` only affects expiry, so the confirmation gate stays. |
| **S7** bootstrap | Unchanged (gateway exec). |
| **S8/T110** persistence & rollout | **Materially changed.** Suspend/resume retains the PVC and recreates the pod from the current `podTemplate`; a `podTemplate` image change lands on resume. If OpenShell exposes image updates plus suspend/resume safely, rollout stops being "delete and lose `/sandbox`". This is now the first thing to prove instead of accepting recreate-as-only-option. |
| **S9** multi-org | Warm pools could pre-pull images only if OpenShell ever adopts claims; not now. |

## 6. Opportunities and risks

**Opportunities**

1. `Sandbox` conditions (`Ready`, `Suspended`) give a native watch surface; less
   polling, better events, and pod identity for debugging.
2. Suspend/resume + retained volumes is a credible persistence and rollout
   story for T110/S8, without inventing storage.
3. `shutdownPolicy: Retain` gives a "stopped but intact" state for idle
   workspaces (cost control) without deleting data.

**Risks**

1. **Two owners.** Any operator write to a `Sandbox` CR fights the gateway's
   driver. Report drift; never reconcile the CR.
2. **Deletion still destroys data.** The PVC is GC'd with the Sandbox object;
   only suspend/expiry retain it. The delete gate in S6 remains mandatory.
3. **Version drift.** The deployed CRDs date from 2026-07-03 (`v1beta1` +
   `v1alpha1`); the repo is `v1.0.12-27` with newer runtime work (KEP 539.2,
   `sandboxd`). Verify against the cluster, not the checkout.
4. **Name collision.** Hypershell also has an API resource called
   `SandboxTemplate`; agent-sandbox has a CRD of the same name. They are
   different layers and must not be conflated in our model.

## 7. Open questions

1. Does the OpenShell API support changing a sandbox's image and triggering a
   pod recreate on the same `Sandbox` (rollout without delete)? If not, is
   editing the `podTemplate` directly safe, or does the gateway overwrite it?
2. What do `openshell sandbox stop`, `suspend`, and `resume` map to — agent-sandbox
   `operatingMode`, or a gateway-side memory snapshot? The CLI distinguishes
   "preserving workspace" (stop) from "retaining memory state" (suspend).
3. Can OpenShell adopt a pre-existing `Sandbox` CR (self-registration), which
   would make Sandbox CRs a *declarative* interface for our operator?
4. Would OpenShell ever use `SandboxClaim`/`SandboxWarmPool` for fast starts?
5. Which agent-sandbox version is deployed, and are the suspend/resume +
   retention semantics above present in it? (The CRD supports `v1beta1`; the
   fields exist on the live object, but the controller's behaviour needs a live
   suspend/resume test.)

## 8. Recommendation

- Keep `Workspace` as the **user-facing** CRD. agent-sandbox CRs are the
  implementation below it.
- Use the OpenShell API for lifecycle; **add a `Sandbox` informer** for status
  and diagnostics (S0/S1).
- Prove suspend/resume before treating recreate as the only rollout path:
  suspend `sandbox-3`, observe the pod termination and PVC retention, resume,
  and confirm `/sandbox` content. If that works, rewrite the S8/T110 story
  around it.
- Do not add agent-sandbox CRDs to our operator's ownership set; document them
  as "observed, OpenShell-managed".

Housekeeping found during the review: the deleted `uf-phase1` sandbox left an
orphaned `Service/uf-phase1` (ports 4096/15000) in the workload namespace. The
`os-boundary-*`/`os-supervisor-*` services there belong to `sandbox-3`. The
`uf-phase1` Service can be removed.

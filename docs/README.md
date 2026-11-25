# docs index

What each document is, and whether it describes the current system or a
point-in-time record. Updated 2026-11-23.

## Current (read these first)

| Document | Contents |
|---|---|
| [`../README.md`](../README.md) | Repo purpose, layout, current image/sandbox, build and deploy commands |
| [`k8s-openshell-plan.md`](k8s-openshell-plan.md) | Architecture decisions, phase status, outstanding items (refreshed 2026-11-23) |
| [`phase3-breakdown.md`](phase3-breakdown.md) | Phase 3 workstreams, risks, and what of Phase 2 remains (refreshed 2026-11-23) |
| [`openshell-egress-policy.md`](openshell-egress-policy.md) | Egress model, binary identity, per-URL allowlists, live policy updates |
| [`migration-joczbox.md`](migration-joczbox.md) | Migration record plus a "Current state (2026-11-23)" delta table |
| [`operator-migration.md`](operator-migration.md) | Proposal: step-by-step move from these scripts to a Kubernetes operator (S0–S9, nothing implemented) |
| [`operator-s0-requirements.md`](operator-s0-requirements.md) | S0 deep review: measured facts, numbered requirements, CRD draft, and the decision table (Q1, Q2 resolved) |
| [`operator-policy-fallback.md`](operator-policy-fallback.md) | The single permitted CLI use: applying a policy document to a live sandbox (contract, protocol, security, removal criteria) |
| [`operator-hypershell-integration.md`](operator-hypershell-integration.md) | Proposal: use hypershell for gateway discovery and per-gateway credentials (may supersede Q3/Q4); sandbox lifecycle stays with OpenShell |
| [`operator-agent-sandbox-impact.md`](operator-agent-sandbox-impact.md) | Agent Sandbox is already OpenShell's runtime substrate: observe its `Sandbox` CRs, never own them; stop/start plus an image edit is a verified rollout (experiments in §9) |
| [`agent-sandbox-examples-review.md`](agent-sandbox-examples-review.md) | Review of the upstream examples (opencode-sandbox in detail): gap analysis, adoptable patterns, and which examples map to T110/T122/S3/S5/S8/S9 |
| [`reference-operator-review.md`](reference-operator-review.md) | arkmq-org-broker-operator review: reconciliation loop, error taxonomy, three-condition status model, and adopt/adapt/reject guidance for joczbox-operator |
| [`operator-relay-identity.md`](operator-relay-identity.md) | T122 decision: gateway-fronting relay for 15000 with wake-on-connect and server-side cookie; 4096 upstream-blocked; relay requirements included |
| [`../deploy/phase1/README.md`](../deploy/phase1/README.md) | Namespace, BuildConfig, sandbox creation, forwards, secrets |
| [`../deploy/phase2/README.md`](../deploy/phase2/README.md) | Service exposure, per-sandbox HTTPRoute, pairing cookie, `Origin` rewrite |
| [`../deploy/sandbox/README.md`](../deploy/sandbox/README.md) | In-sandbox org workflow, egress allowlisting, host-only gaps |

## Historical records (evidence, not current state)

| Document | Why it is historical |
|---|---|
| [`project-review-2026-11-21.md`](project-review-2026-11-21.md) | Review against the pre-migration cluster (`uf-phase1`); header lists what has since been fixed |
| [`openshell-seccomp-analysis.md`](openshell-seccomp-analysis.md) | Seccomp investigation; conclusion still valid, image names changed |
| [`../specs/002-phase1-cluster-sandbox/`](../specs/002-phase1-cluster-sandbox/README.md) | Phase 1 spec/plan/tasks under the old `uf-*` naming; see its README for the mapping |
| [`k8s-sandbox-test.md`](k8s-sandbox-test.md) | Local podman-driver test procedure; names refreshed, keeps early findings |

## Conventions

- Every credential path is documented, never a credential value.
- Sandbox names in examples are placeholders (`<sandbox>`, or `sandbox-3` for
  the live one); nothing assumes a specific PVC or forward is running.
- When a behaviour is discovered by debugging, record the reproduction command
  next to the fix (see the `Origin` and pairing sections in
  `deploy/phase2/README.md`).

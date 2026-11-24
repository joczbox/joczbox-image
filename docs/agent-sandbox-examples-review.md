# Agent Sandbox examples review (opencode-sandbox focus)

Status: **exploration, nothing implemented.** 2026-11-24. Source:
`<workspace>/src/github.com/kubernetes-sigs/agent-sandbox/examples` (`v1.0.12-27`).

Companion to [`operator-agent-sandbox-impact.md`](operator-agent-sandbox-impact.md).
The examples assume **agent-sandbox owns the `Sandbox`**; in our install
**OpenShell owns it** (`openshell.ai/managed-by=openshell`). That inversion is
the lens for everything below.

## 1. What `opencode-sandbox` actually is

Two paths over one image:

| Path | Resources | Driver |
|---|---|---|
| 1. kubectl | plain `Sandbox` (`sandbox.yaml`) | `kubectl exec … opencode run` or the TUI |
| 2. SDK | `SandboxTemplate` + `SandboxWarmPool` (`template.yaml`, `warmpool.yaml`) | Python SDK claims a warm sandbox and runs `sandbox.commands.run()` |

Image: `python-runtime-sandbox` base + Node 24 + **`opencode-ai@1.19.5` CLI**.
No OpenCode *server*, no web client, no Zellij.

Manifest details worth noting:

- **Two PVCs**: `workspace` (5Gi at `/workspace`) and `opencode-state`
  (1Gi at the XDG data dir) — state survives independently of code.
- **Secrets by reference**: `secretKeyRef` with `optional: true`, so no value
  ever appears in the CR.
- **Resource requests**: 500m CPU, 1Gi memory, 2Gi ephemeral storage.
- **Probes** (template only): readiness/liveness on the runtime's `:8888`.
- `fsGroup: 1000`, `automountServiceAccountToken: false`.
- Template policies: `restartPolicy: OnFailure`, `volumeClaimTemplatesPolicy:
  Overrides`.

## 2. Gap analysis against our requirements

| Our requirement | Covered by the example? |
|---|---|
| OpenCode **service + web client** (15000/4096), pairing | **No** — CLI 1.19.5 only, headless |
| Zellij web, multiple terminals | No |
| Dewey MCP, replicator, UF kit, org AGENTS.md | No |
| Egress policy with binary identity, token grants | No (examples use NetworkPolicy at most) |
| Service exposure + public hostname + cookie pairing | No |
| Org bootstrap, worktrees, seed volumes | No |
| Persistence across suspend/resume | **Partly** — two PVCs and the template pattern, but the suspend/resume behaviour is agent-sandbox's, not the example's |
| Multi-tenant gateway/RBAC | No |
| Declarative workspace lifecycle | **Yes, at the primitives level** — this is the clearest demonstration |

So `opencode-sandbox` is a *runtime demo*, not a workspace platform. Its value
for us is the shape of the resources, not the workload.

## 3. Patterns we can adopt, and their prerequisites

| Pattern | Adoptable now? | Prerequisite |
|---|---|---|
| Split code/workspace from state on separate PVCs | **Not yet** | OpenShell creates `volumeClaimTemplates` (we get one `workspace` claim). Needs driver support for extra claims |
| `secretKeyRef` env instead of literal values | **Not yet** | OpenShell writes env into the `podTemplate`; supporting `valueFrom` is a gateway change |
| Readiness/liveness probes on the app port | **Not yet** | Same — gateway owns the pod template |
| Resource requests/limits in the workspace spec | Partly | `Workspace.spec.size` today; CPU/memory could map to driver config or template |
| Template + warm pool + claim for fast starts | **No** | OpenShell does not claim from pools |
| `operatingMode` suspend/resume | **Yes, via OpenShell** | `sandbox stop/start`/`suspend/resume`; semantics to be proven |
| Stable per-sandbox DNS (`service: true` → `status.serviceFQDN`) | **No** (currently) | OpenShell would have to set `service: true` on the Sandbox |

## 4. Examples that map to our open problems

| Example | What it demonstrates | Our problem |
|---|---|---|
| `hermes-agents-as-a-service` | Per-user claims over a warm pool; **suspend-when-idle with PVC + Service survival**; `service: true` giving `status.serviceFQDN`; a ~250-line **wake-on-connect gateway with per-user bearer tokens**; cascade delete of claim → sandbox + PVC; `envVarsInjectionPolicy`/`volumeClaimTemplatesPolicy: Disallowed` to reject bypasses | The closest match to our product shape. Directly informs **T122** (authenticating relay), stable URLs, and the sleep/wake cost model |
| `openclaw-fleet-gke` | Sub-second warm claims, **stable per-employee URLs**, two-tier sleep/wake, **rolling updates** | S8 rollout and per-workspace URL strategy |
| `claimed-sandbox-service` | One Service fronting multiple claimed sandboxes, excluding the unclaimed warm reserve | S3 exposure if we ever bypass `openshell service expose` |
| `router-scoped-mcp-sandbox` | Router-issued scoped tokens: the agent holds a token bound to one sandbox, never a cluster credential | T122 auth design; principle of least privilege for workspace credentials |
| `network-policy-api-sandbox`, `composing-sandbox-nw-policies`, `demo-cilium-egress` | Default-deny + **FQDN allowlists** via `ClusterNetworkPolicy` / Cilium | S5 comparison: k8s-native egress vs OpenShell's binary-identity policy. Ours is stricter (per-binary), theirs is per-pod/FQDN |
| `podsnapshot-golden-warmpool`, `gpu-l4-snapshot-sandbox` | Snapshot a primed sandbox (memory + filesystem), restore on claim/resume | Fast start; also a persistence mechanism beyond PVCs |
| `hpa-swp-scaling`, `keda-scale-to-zero` | Autoscale warm pools, scale to zero | S9 cost control |
| `hermes-agent`, `recall-memory` | State that outlives a sandbox; token exchange to a memory service | Persistence of conversations beyond the workspace |
| `nemoclaw-sandbox` | Installs the OpenShell Helm chart and runs an agent inside an agent-sandbox that uses OpenShell as its sandbox backend | Evidence of the inverse composition; useful context, not our architecture |

## 5. Implications for the plan

1. **Ownership stays as concluded:** OpenShell creates and owns `Sandbox` CRs;
   our operator observes them. None of the examples change that, because none
   replicate the gateway handshake (`runtime-initiated` control connection,
   bootstrap material, gateway-side record).
2. **T110/S8 gets a concrete reference implementation.** `hermes-agents-as-a-service`
   shows suspend/resume with PVC survival and rolling updates over the same
   volumes. If OpenShell exposes image change + suspend/resume, S8 can follow
   that shape instead of recreate-and-lose.
3. **T122 has a reference design.** The hermes gateway is essentially the
   "authenticating relay" our plan lists: per-user bearer tokens, a path-prefix
   proxy that wakes suspended sandboxes, idle sweeping. Worth reading before we
   design ours.
4. **Exposure could become k8s-native** if OpenShell sets `service: true` on
   Sandboxes: a relay could target `status.serviceFQDN` instead of the
   gateway's expose mechanism. That is an OpenShell-side request, not something
   our operator can set.
5. **Warm pools and snapshots are out of scope until OpenShell adopts claims.**
   Worth raising upstream as the path to sub-second workspace starts.
6. **Egress design is validated, not replaced.** FQDN `ClusterNetworkPolicy` is
   coarser than our per-binary OpenShell policy; keep ours.

## 6. Risks / cautions

- **Do not copy the example image.** It runs OpenCode **CLI 1.19.5** headless,
  without the 2.3.2 service/web client, supervisor, policy or kit.
- **Examples assume controller-owned Sandboxes.** Patching a Sandbox's
  `podTemplate` in our cluster fights the gateway driver; treat with the same
  "observe, don't own" rule.
- **Version skew.** The checkout is `v1.0.12-27`; the cluster is being upgraded
  to v1.0.12 now. Some fields (`volumeClaimTemplatesPolicy`,
  `envVarsInjectionPolicy`, `service: true`) may be newer than the deployed CRDs
  — verify against the cluster before relying on them.
- **Extension vs core.** `SandboxTemplate`/`Claim`/`WarmPool` live in
  `extensions.agents.x-k8s.io`; only the core `Sandbox` is on our path today.

## 7. Open questions to carry forward

1. Does OpenShell v… (the chart Hypershell installs) support setting
   `service: true` and additional `volumeClaimTemplates` per sandbox? If yes,
   both the stable-DNS relay and the state/workspace split become available.
2. Does OpenShell support updating a sandbox's image and recreating its pod on
   the same `Sandbox` (the hermes rolling-update pattern)?
3. Is there an upstream plan for OpenShell to use `SandboxClaim`/warm pools?
4. Should our operator expose a `Workspace.spec.resources` block now (CPU,
   memory, ephemeral storage) even if the gateway ignores it until supported?

## 8. Can the joczbox image be expressed as an agent-sandbox example?

**Yes — it is self-contained.** The entrypoint has no dependency on the
OpenShell runtime (`grep openshell scripts/k8s-entrypoint.sh` is empty); it
starts Zellij web, the OpenCode service and web client, Dewey and Replicator,
and writes `/sandbox/tokens.env`. Everything it needs is the image, a writable
`/sandbox`, and env.

A minimal plain-Sandbox form looks like this (illustrative, not applied):

```yaml
apiVersion: agents.x-k8s.io/v1beta1
kind: Sandbox
metadata:
  name: joczbox
spec:
  service: true                     # optional: stable identity + FQDN
  podTemplate:
    spec:
      securityContext:
        runAsUser: 1000             # image USER dev
        fsGroup: 1000               # makes the PVC writable for dev
      containers:
        - name: workspace
          image: registry.example.com/joczbox/joczbox-image@sha256:a8af12f5…
          env:
            - name: OPENCODE_SERVER_PASSWORD
              valueFrom: { secretKeyRef: { name: joczbox-runtime, key: OPENCODE_SERVER_PASSWORD, optional: true } }
            - name: OPENCODE_PROJECT_DIR
              value: /sandbox/src/github.com/joczbox
          ports:
            - { name: web,    containerPort: 4096 }
            - { name: zellij, containerPort: 8082 }
            - { name: svc,    containerPort: 15000 }
          volumeMounts:
            - { name: workspace, mountPath: /sandbox }
          resources:
            requests: { cpu: 500m, memory: 1Gi, ephemeral-storage: 2Gi }
  volumeClaimTemplates:
    - metadata: { name: workspace }
      spec:
        accessModes: ["ReadWriteOnce"]
        resources: { requests: { storage: 5Gi } }
```

That runs the workspace. What it does **not** give you is the platform around
it, and the deltas are exactly our operator's job:

| Delta | Consequence |
|---|---|
| Only `4096` binds `0.0.0.0`; the OpenCode service (`15000`) and Zellij web (`8082`) bind `127.0.0.1` in the entrypoint | A Service cannot reach them without either making the bind addresses configurable or adding a small forwarder sidecar. `kubectl port-forward` works today |
| `service: true` creates a headless Service on the sandbox runtime port (`5500`), not on our app ports | Stable DNS yes; app exposure needs our own Service/HTTPRoute |
| No OpenShell supervisor / boundary | No binary-identity egress policy, no token grants, no gateway records, no `sandbox exec` API, no service expose/pairing proxy |
| Egress is unrestricted by default | Must add NetworkPolicy (or accept it) — our per-binary OpenShell policy is stronger |
| Secrets arrive as pod env (`secretKeyRef`) | Cleaner than the gateway's literal env injection, but changes how `create-sandbox.sh` supplies them |
| Pairing | `k8s-pair` still works, but `OPENCODE_PAIR_URL` must point at whatever URL actually reaches `15000`; without the OpenShell proxy there is no auth-stripping gateway in front |
| Persistence | Same agent-sandbox semantics: stop retains, delete GCs |

So the image is expressible as an example today, and doing so is useful as a
**reference harness**: it isolates image/entrypoint problems from OpenShell and
gives us a fallback deployment shape if the gateway is unavailable. It is not a
replacement for the platform, and the example would be misleading upstream
unless it includes the NetworkPolicy and an exposure story.

### Adjustment needed if we ever publish it

- Make the bind addresses configurable (`ZELLIJ_WEB_IP`, `OPENCODE_SERVICE_HOST`)
  so `15000`/`8082` can be Service-reachable.
- Provide a Service selecting `status.selector` plus an HTTPRoute for `4096`.
- Ship a default-deny NetworkPolicy with the lab/GitHub allowlists.
- Use `secretKeyRef` for `OPENCODE_SERVER_PASSWORD` and `GH_TOKEN`.

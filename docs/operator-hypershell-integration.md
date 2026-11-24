# Hypershell integration (proposed)

Status: **adopted 2026-11-24.** Hypershell is the source for gateway discovery
and per-gateway credentials; bootstrap is YAML + `oc apply` for phase 1 and an
OLM bundle later. Nothing implemented yet. Reviewed against
`<workspace>/src/github.com/openshift-online/hypershell` (HEAD `c53fb9bc`, 2026-11-24)
and the live deployment in namespace `hypershell`.

Question: can hypershell fulfil the operator's need to interact with OpenShell
instances and their configuration? **Partly — it owns the platform half
(gateway inventory and gateway credentials) and none of the sandbox half.**

## 1. What hypershell is (from source)

A multi-cluster control plane for OpenShell, not a sandbox manager:

| Component | Role |
|---|---|
| `components/api-server` | Source of truth for hypershell resources; REST `/api/hypershell/v1/…` on :8000, gRPC watch/CRUD on :9000, PostgreSQL persistence, RBAC |
| `components/control-plane` | Watcher + reconcilers; Helm-installs the OpenShell gateway per `Gateway`, provisions its namespace, DB, Keycloak client, TLS, RBAC, NetworkPolicies |
| `components/sdk-go` | Separate Go module `github.com/openshift-online/hypershell/components/sdk-go` (Go 1.24): typed clients for gateways, service accounts, templates, runtimes, workspaces, providers |
| `components/cli`, `web-console` | `hsctl` and the UI |
| `charts/openshell` | The per-gateway workload chart |

Key boundary, stated in the architecture docs: *"the control plane owns the
Kubernetes resources; the **Gateway owns sandbox runtime state**."* There is no
`CreateSandbox` call anywhere in hypershell outside generated code; it observes
sandbox pods and exposes `GET /gateways/{id}/sandbox_events`.

Resource model (API): `ManagedCluster`, `Gateway`, `OpenShellGatewayServiceAccount`,
`SandboxTemplate`, `AgentRuntime`, `AgentWorkspace`, `ProviderSpec`,
`ProviderBinding`, `SecretSource`, `Repository`, `InferenceRoute`,
`WorkspaceMembership`, `Role`, `RoleBinding`, `User`, `GatewayAccess`, plus CI
federation resources.

## 2. Verified integration facts

| Fact | Evidence (live, 2026-11-24) |
|---|---|
| API is reachable in-cluster | `svc/hypershell-api-server` — http:8000, grpc:9000, health:8434, metrics:4433 |
| Auth is OIDC JWT, RBAC-enforced | `JWT_ISSUER=https://keycloak.example.com/realms/hypershell`, `API_ENV=development_oidc` |
| A realm token alone is not enough | `GET /api/hypershell/v1/gateways` with a `fullsend-runner` client-credentials token → **401 Unauthorized** |
| Service accounts must be bound | `RBAC_SERVICE_ACCOUNTS` is a bootstrap allowlist, and the source notes it does **not** bypass role bindings on the REST path |
| Gateway record carries discovery data | `Gateway{namespace, phase, route, route_address, server_dns_names, gateway_version, workspace_mode, active_sandbox_count, oidc, tls_mode, …}` |
| Per-gateway credentials are an API | `POST /api/hypershell/v1/gateways/{id}/service_accounts` returns `Credential{client_id, client_secret, issuer, token_endpoint, audience, access_token_lifetime_seconds, gateway_endpoint, grant_type}`; also list/get/delete/role/revoke |
| Built-in roles exist | `platform:admin`, `gateway:creator`, `gateway:owner`, `gateway:admin`, `gateway:viewer`, … — `gateway:admin` = `gateways:[read,update]`, `service_accounts:[create,read,delete,list]`, `role_bindings:[…]` |
| Deployment lags source | Deployed images are `:latest` from a Konflux bundle dated **2026-11-07**; source HEAD is **2026-11-24** |

## 3. Capability matrix against the operator

| Operator need (step) | Hypershell | Use instead |
|---|---|---|
| Gateway discovery: namespace, endpoint, version, phase, DNS names (Q4) | **yes** — `Gateway` resource | — |
| Gateway credentials: client id/secret, issuer, audience, token endpoint, TTL (Q3) | **yes** — `OpenShellGatewayServiceAccount` API, secret returned once | — |
| Gateway lifecycle: Helm, DB, TLS, Keycloak, NetworkPolicies (S9) | **yes, and exclusively** | nothing — our operator must not own it |
| Gateway console exposure | yes (HTTPRoute/GRPCRoute for the console) | — |
| Sandbox create/start/stop/delete (S6) | **no** | OpenShell SDK `Sandboxes()` |
| Sandbox service exposure + `Origin` rewrite (S3/S2) | **no** (hypershell's exposure code is console-only) | OpenShell SDK `Services()` + our HTTPRoute |
| Live sandbox policy apply (S5) | **no** (only `SandboxTemplate.policy` at template granularity) | CLI fallback (`operator-policy-fallback.md`) |
| Sandbox observability | **partial** — read-only `sandbox_events` per gateway | own metrics/status |
| Secrets / provider credentials (S4) | **partial** — `ProviderSpec`/`ProviderBinding`/`SecretSource` are modelled for agent workspaces | own model for now |
| Org bootstrap, seed volumes, worktrees (S7) | **no** | own logic / OpenShell exec |

## 4. Recommended split

Two clients, each owning one domain:

```text
Workspace CR ──> Hypershell API (REST/SDK)
                   • resolve Gateway  -> namespace, endpoint, version, phase (status)
                   • ensure OpenShellGatewayServiceAccount -> OIDC client id/secret
                 ──> OpenShell SDK
                   • sandboxes, services, exec, policy reads
                 ──> OpenShell CLI (narrow)
                   • live policy apply only
```

Concretely, this deletes two of S0's hardest sub-problems:

- **Q3 becomes automated.** Instead of an admin hand-creating a Keycloak client
  and audience mapper, the operator asks hypershell for a gateway service
  account and stores the returned `client_secret` in a Kubernetes Secret. The
  secret comes from an API designed for it, with role/revocation semantics.
- **Q4 becomes API-based.** Discovery reads the `Gateway` record — no
  cluster-wide `grpcroutes` list, no ConfigMap/Secret reads across namespaces.
  The operator needs exactly one namespaced call to the hypershell API.

## 5. Bootstrap requirements (the new Q3)

The operator still needs *one* credential for the hypershell API itself:

1. A confidential Keycloak client in realm `hypershell` with a service account
   (identity `service-account-<client-id>`), or a hypershell-managed service
   account record.
2. A hypershell `RoleBinding` on the target gateway. Least privilege:
   `gateways: [read]` + `service_accounts: [create, read, list]`; the built-in
   `gateway:admin` works but also grants delete and role-binding management.
3. `client-id`/`client-secret` in a Secret in the operator namespace.
4. `baseURL` = `http://hypershell.example.com:8000`
   (in-cluster) with a TLS/HTTP policy decision.
5. A compatibility probe at startup (list gateways) that reports a condition if
   the deployed hypershell version does not answer.

## 6. Risks

1. **Coupling to a fast-moving product.** Source HEAD and the deployment are
   ~2.5 weeks apart and the API is pre-1.0 in practice. Mitigation: thin
   interface, startup probe, pinned expectations, fallback to the direct path.
2. **Two credential layers** (hypershell JWT + gateway OIDC) instead of one.
   Acceptable: the second layer is API-managed and per-gateway.
3. **RBAC scope.** `gateway:admin` is broader than needed; a custom role is
   preferable and should be provisioned by the platform team.
4. **Portability.** This only works where hypershell manages the gateway; a
   standalone OpenShell install needs the direct path. Keep both behind one
   interface with a configuration switch.
5. **Secret handling.** The service-account response returns `client_secret`
   once — write it to a Secret immediately, never log it, and handle rotation by
   re-issuing.

## 6a. Adopted bootstrap (phase 1)

Decisions (2026-11-24):

- The operator authenticates to the hypershell API as a service account and
  requests a per-gateway `OpenShellGatewayServiceAccount` for OpenShell.
- Objects to create **before** installing `joczbox-operator` / `joczbox-relay`:
  Keycloak client `joczbox-operator` (confidential, service account),
  Keycloak public client `joczbox-relay` (authorization-code + PKCE), groups
  `joczbox-users` (relay access) and — only when needed — `joczbox-admins`, and
  the hypershell `RoleBinding` granting the operator's service account
  `gateways:[read]` + `service_accounts:[create,read,list]` on the target
  gateway (or the built-in `gateway:admin` initially).
- Phase 1 ships these as YAML applied with `oc apply`. The OLM bundle will own
  them later. A future `joczbox` Keycloak realm is the long-term target when it
  is worth leaving the shared `hypershell` realm.
- **Constraint:** Keycloak objects can be expressed as a `KeycloakRealmImport`
  (`k8s.keycloak.org/v2beta1` exists, realm `hypershell` is managed by Keycloak),
  but the hypershell `RoleBinding` is **not** a Kubernetes CRD — it must be
  created through the hypershell API, which itself requires a bound identity.
  Phase 1 therefore needs either an existing platform-admin identity or a
  platform-team action for that single binding; everything else can be YAML.

## 7. Open questions

1. Do we accept a dependency on the hypershell API for Q3/Q4, with the direct
   path as fallback? (recommended: yes)
2. Which identity do we use — a Keycloak service account bound by a hypershell
   Role, or a hypershell-managed `serviceAccount` record?
3. Does the platform team provision a custom least-privilege role, or do we
   start on `gateway:admin`?
4. Which gateway do we target — resolve by name (`okd`?) or by namespace
   (`openshell-example`)? The `Gateway` record has both.
5. Is the deployed 2026-11-07 API compatible with the current SDK/source for
   `gateways` and `service_accounts`? (needs a token with a binding to prove)

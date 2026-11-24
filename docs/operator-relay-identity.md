# Relay identity (T122) — options and verified constraints

Status: **decided 2026-11-24.** Proceed with a gateway-fronting relay for the
service (15000); the public web client (4096) is recorded as upstream-blocked.
Nothing implemented yet. Follows the five-minute cluster check in
[`operator-agent-sandbox-impact.md`](operator-agent-sandbox-impact.md).

Question: for an authenticating relay in front of a workspace (T122), what
should the relay **target** — the agent-sandbox Service, the pod IP, or the
OpenShell gateway?

## 1. Verified facts (2026-11-24)

On a throwaway sandbox with the joczbox image:

| Check | Result |
|---|---|
| Patch `podTemplate` with `containerPorts` 4096/8082/15000 + `service: true` | Accepted, not reverted by the gateway |
| Headless Service ports | `web:4096`, `zellij:8082`, `svc:15000` (derived from `containerPorts`) |
| `status.serviceFQDN` | `example-sandbox-b.<gw-ns>-default.svc.cluster.local`; retained while stopped |
| `status.podIPs` | present while Running, **empty while stopped**, new IP after start |
| Reachability from a normal pod in the same namespace | FQDN resolved to the pod IP, but **`:4096`, `:15000`, `:8082` all failed (`000`)** |
| Reachability from inside another sandbox | failed (broker/DNS interception) |

The blocking fact is the NetworkPolicy set OpenShell installs:

```text
openshell-sandbox-workloads  (all workload pods)
  ingress: from supervisor pods only, port 5500
  egress:  (none)

os-control-<pair>            (workload + supervisor pair)
  workload <-> supervisor, port 5500 only

hypershell/openshell-gateway-allow-*
  gateway ingress from the OpenShift ingress namespace (:8080)
  gateway ingress from sandbox pods (:8080)
```

So **sandbox pods accept traffic only from their supervisor on 5500**. The
supported way in is the supervisor/gateway path. agent-sandbox's own
`sandbox-router` works because the *template* carries a NetworkPolicy admitting
the router; OpenShell does not create such an allowance for our sandboxes.

## 2. Options, with the constraint applied

| | Relay target | Viable today? | Why |
|---|---|---|---|
| **1. serviceFQDN** | Headless Service → pod | **No** | Traffic is dropped by `openshell-sandbox-workloads`; would need a supported ingress allowance |
| **2. Gateway expose + relay** | Gateway `--svc` hostname | **Yes** | The gateway is the sanctioned ingress path; serves the service (15000). The web client (4096) is not exposed, and `AUTHORIZATION strip` prevents Basic/credential passthrough, so 4096 cannot be served this way |
| **3. Pod IP** | `status.podIPs` | **No** | Same NetworkPolicy block. The stop signal (`podIPs` empty) is good, but there is no admissible traffic |
| **4. No relay** | — | Yes (status quo) | Pairing on 15000 publicly; 4096 local-forward only |

The five-minute check therefore **eliminates options 1 and 3** as direct data
paths, and narrows the choice to "gateway-fronting relay" versus "status quo".

## 3. What a gateway-fronting relay can do

- Terminate user authentication (OIDC group/role, or a pairing code), then mint
  or redeem a pairing code server-side and set
  `opencode_session_15000` for the browser — replacing the manual "open the
  pairing link" step.
- Wake-on-connect: call `start` through the gateway SDK when the sandbox is
  stopped, then wait for `Ready`.
- Path-based routing for 15000 (`/api`, `/auth`, assets), streaming/SSE and
  websocket pass-through, and stable public TLS.
- Keep the service UI's Origin expectations satisfied (the relay, not the
  gateway, becomes the browser origin, so the `Origin` rewrite can move into the
  relay or stay at the route).

It **cannot** serve 4096 (the OpenCode web client) because:
1. 4096 is not exposed by the gateway (`apply.sh` publishes 15000 only), and
2. even if it were, `AUTHORIZATION strip` removes the Basic credentials that
   4096 requires.

## 4. Recommendation

1. **Build the relay against the gateway `--svc` hostname** (option 2) and let
   it own user auth, pairing-cookie issuance and wake-on-connect. This is
   deliverable without touching OpenShell's security boundary and is a genuine
   improvement over "paste a pairing link".
2. **Keep 4096 local-forward only** for now. The public web client remains
   blocked until OpenShell provides either a supported 4096 exposure mode with
   credential pass-through or a supported relay-ingress allowance.
3. **Raise one upstream ask:** a supported, declarative ingress allowance for a
   relay namespace (the mechanism the sandbox-router uses via template
   NetworkPolicies). That would unlock options 1/3, stable `serviceFQDN`
   routing, and single-origin 4096+15000.
4. **Do not hand-write NetworkPolicy exceptions** to sandbox pods. OpenShell's
   isolation is the product's security boundary; a manual exception is
   unsupported and may be reconciled away. (A stale
   `uf-phase1-router-ingress` policy from an earlier experiment existed in the
   workload namespace and was removed on 2026-11-24.)

## 5. Decision (2026-11-24)

**Option 2 is adopted.** A gateway-fronting authenticating relay serves the
OpenCode service (15000). The public web client (4096) is **upstream-blocked**
until OpenShell provides a supported exposure/credential-pass-through or a
relay-ingress allowance; it stays on local forwards.

## 6. Relay requirements (for the implementation spec)

Target topology:

```text
browser -> relay (public host, own TLS + session) -> gateway --svc hostname -> sandbox service :15000
```

1. **User authentication is the relay's.** The browser never sees the pairing
   link. **Decided 2026-11-24: OIDC against the hypershell realm.** A dedicated
   public client (`joczbox-relay`) with authorization-code + PKCE, `openid
   profile email`, and membership of `joczbox-users` for workspace access
   (`joczbox-admins` when needed); the relay owns its own session cookie. The upstream sandbox credential stays server-side
   (item 2), so user tokens never reach the sandbox.
2. **Upstream credential is server-side.** The relay mints a pairing code by
   executing `k8s-pair` in the sandbox through the gateway SDK (`Exec().Run`),
   redeems it at `/auth/connect/<code>` to obtain
   `opencode_session_15000`, caches it per workspace (~30 day lifetime), and
   injects it as `Cookie` on upstream requests. Refresh on 401 by re-minting.
   (Basic cannot be used: the gateway strips `Authorization`.)
3. **Wake-on-connect.** If the sandbox is `Stopped`/has no pod, call `start` via
   the gateway SDK, wait for `Ready`, then ensure the upstream cookie. Requests
   during wake wait on a bounded queue.
4. **Streaming.** Forward SSE/WebSocket without buffering; no response
   rewriting; idle timeout above the sandbox's own.
5. **Routing.** Path-preserving proxy to the single upstream; the relay's host
   is the browser origin, so the gateway `Origin` rewrite is no longer needed
   for relay traffic (it stays for direct `--svc` consumers).
6. **Failure surfacing.** Distinguish `Unauthenticated`, `SandboxStopped`
   (waking), `GatewayUnavailable`, and upstream `5xx`; never leak the upstream
   cookie or pairing code in logs or errors.
7. **Isolation.** The relay runs as a normal pod; it must not require
   NetworkPolicy exceptions into sandbox pods, and must not be placed inside a
   sandbox.

Deliberately out of scope: serving 4096, single-origin path routing for both
ports, and any direct Service/pod-IP targeting.

## 7. Impact on the plan

- **T122** splits into: (a) gateway-fronting relay — **decided, deliverable**;
  (b) public web client — **upstream-blocked**.
- **S3** keeps the gateway expose path; `status.serviceFQDN` is recorded as
  observed-but-unusable for traffic until a supported ingress allowance exists.
- The relay is a companion deliverable, not an operator reconciler: it consumes
  the same gateway client and sandbox state, and can ship independently.

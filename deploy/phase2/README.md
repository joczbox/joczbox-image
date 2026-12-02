# Phase 2 — Remote Access (OpenShell service exposure + Envoy route)

Phase 1 exposes the workspace through `openshell forward` on the host. Phase 2
publishes the OpenCode **service** (15000) at a stable HTTPS URL under the
cluster gateway domain. The web client (4096) is not published: see
"Why only the service (15000) is routed".

## Why not a Kubernetes Service?

The OpenShell Kubernetes runtime runs the workload in an isolated network
namespace: processes listen on `127.0.0.1`/`0.0.0.0`, but the pod IP is not
reachable — not from the router, and not even from inside the sandbox itself.
A hand-rolled Service/Route therefore returns 503.

The supported path is **`openshell service expose`**: it maps a loopback port
inside the sandbox to a gateway hostname

```text
https://{workspace}--{sandbox}--{service}.{base_domain}/
```

and the Envoy Gateway listener (`openshell-grpc-gateway`, host
`*.gw.example.com`) forwards to the OpenShell gateway.

## One-time: enable the public base domain

The gateway derives service domains from wildcard DNS SANs in `server_sans`.
The Helm/Hypershell config only lists the specific `gw-<id>` host, so exposed
URLs fall back to `*.openshell.localhost`. Run:

```sh
bash deploy/phase2/enable-service-domain.sh
```

It backs up the ConfigMap to `~/.cache/uf-phase2/`, adds
`"*.gw.example.com"`, and restarts the gateway (verified to keep existing
sandboxes Ready). Revert with `--revert`. The ConfigMap is Helm-managed, so a
Helm upgrade may drop the change; re-run the script after an upgrade.

## Create the sandbox with public URLs

```sh
SANDBOX_NAME=sandbox-3 \
OPENCODE_PAIR_URL=https://default--sandbox-3--svc.gw.example.com \
OPENCODE_WEB_ORIGIN=https://default--sandbox-3--web.gw.example.com \
  bash deploy/phase1/create-sandbox.sh
```

`OPENCODE_PAIR_URL` is rewritten into the pairing links; `OPENCODE_WEB_ORIGIN`
is passed to the service as `--cors` (response headers only — it does **not**
extend the service's `Origin` allowlist; see "State-changing requests").

## Expose and route

```sh
SANDBOX_NAME=sandbox-3 bash deploy/phase2/apply.sh
bash deploy/phase2/pair.sh
```

`apply.sh`:

1. (re)exposes loopback 15000 as `svc` with `--authorization-mode strip`
   (`EXPOSE_WEB=1` also publishes 4096 as `web`);
2. renders and applies `HTTPRoute <sandbox>-services` in the **gateway**
   namespace, binding the `--svc` hostname to `openshell-gateway:8080` with a
   `RequestHeaderModifier` that sets `Origin` (see below);
3. applies `BackendTrafficPolicy <sandbox>-streaming` for SSE/WebSocket
   timeouts;
4. prints the app URL.

`pair.sh` prints a one-time link and a QR code when `qrencode` is installed:

```text
https://default--<sandbox>--svc.<base_domain>/auth/connect/<code>
```

Open the pairing link **directly in the browser** (address bar), not in a
login field: it sets the session cookie and lands you on the app.

## Auth model

- **Pairing is the workspace auth.** The app page is public but inert without a
  session; pairing links are one-time and short-lived. The service rejects
  anonymous `/api/*` calls (401).
- The exposure proxy **strips the `Authorization` header** by default
  (`--authorization-mode bearer-passthrough` is bearer-only and rejects Basic
  with 400), so HTTP Basic against the service is not available through the
  route. Use pairing.
- Optional network restriction: put an `HTTPRoute`/Envoy policy or a network
  allowlist in front of the gateway host if the workspace must stay on the lab
  LAN.

## Timeouts and streaming

`timeout-policy.yaml` (a `BackendTrafficPolicy` targeting the HTTPRoute)
disables the Envoy request timeout and sets a 1h connection idle timeout, so
WebSocket/SSE streams stay open.

## Gateway token refresh (T107)

`okd` uses a short-lived runner token. Use:

```sh
bash deploy/phase2/gateway.sh sandbox list
bash deploy/phase2/gateway.sh service list
```

The wrapper refreshes via `gw-discover.sh` when `whoami` fails. For unattended
use, run `gw-discover.sh` from a systemd user timer every ~3 minutes (token
lifetime ~5 minutes).

## Multiple sandboxes

The HTTPRoute and `BackendTrafficPolicy` are named per sandbox
(`<sandbox>-services`, `<sandbox>-streaming`), so several sandboxes can be
exposed at once:

```sh
SANDBOX_NAME=sandbox-1 bash deploy/phase2/apply.sh
SANDBOX_NAME=sandbox-2 bash deploy/phase2/apply.sh
```

Each has its own `--svc` hostname (`default--<sandbox>--svc.<base_domain>`) and
its own route in the gateway namespace. `apply.sh` removes the legacy shared
`joczbox-services` route written by earlier versions, and the now-unused
`<sandbox>-web` hostname is no longer routed.

Exposing a service sets `AUTHORIZATION strip`: the gateway drops the
`Authorization` header, so password/Basic login only works through a local
forward, not through the public hostname.

## Signing in over the public hostnames

OpenCode's service authenticates browsers with a **session cookie**, not an
`Authorization` header. `GET /auth/connect/<code>` with a browser-style
`Accept` header answers `302 -> /` and sets
`opencode_session_<port>=<token>; Path=/; HttpOnly; SameSite=Lax`
(30 day max-age). Cookies are not stripped by the gateway, so this survives
exposure.

Therefore, over the gateway:

- **Open the pairing link directly in the browser.** It sets the cookie and
  drops you on the app at `https://...--svc.<base_domain>/`, which serves the
  same client bundle as the `--web` host. Subsequent `/api/*` calls are
  authenticated by the cookie.
- **Do not paste the link into the `--web` page's pairing dialog.** That dialog
  works locally because `127.0.0.1:4096` and `127.0.0.1:15000` share the cookie
  host (ports are not part of cookie scope), so a session issued by the service
  is also presented to the client. Over the gateway `--web` and `--svc` are
  different hostnames, and a `SameSite=Lax` cookie is not sent on cross-site
  subresource requests, so the dialog fails with "Could not connect".
- `--authorization-mode bearer-passthrough` is **not** a fix: the service
  rejects `Authorization: Bearer <pairing token>` on `/api/info` (401) and
  still expects the cookie. Keep `strip`.

## State-changing requests: the Origin check

Reads work but `POST /api/session/<id>/prompt` (and `/agent`, `/view`,
`/rpc/...`) answer `401 Authentication required` even with a valid session
cookie. The service accepts a request only when its `Origin` header equals the
service's own advertised URL — `http://127.0.0.1:<port>` from `/api/info`'s
`urls`. Same-origin GETs usually omit `Origin`, which is why reads succeed;
POSTs always send it, so every write fails. The `--cors` flag does not extend
this check (it only sets response headers).

`httproute.yaml` therefore rewrites `Origin` to `__SERVICE_ORIGIN__`
(`http://127.0.0.1:15000` by default) with a `RequestHeaderModifier` filter.
Verify:

```sh
curl -sk -b jar -X POST -H 'Origin: https://default--<sandbox>--svc.<base>' \
  -H 'content-type: application/json' -d '{}' \
  https://default--<sandbox>--svc.<base>/api/session/<sid>/agent
# 400 (payload error -> authenticated), not 401
```

The cookie remains the authentication, and with a single routed public origin
CORS is not weakened by the rewrite. Override with `SERVICE_ORIGIN=` if the
service is ever bound to a different loopback URL.

## Why only the service (15000) is routed

`apply.sh` exposes and routes only `svc`. The web client on 4096 pairs by
presenting the service's cookie from a *different* hostname, which
`SameSite=Lax` withholds, so its dialog cannot work through the gateway. Use a
local forward (`http://127.0.0.1:4096/`) for the web client, or set
`EXPOSE_WEB=1` to publish it anyway (it will load but not pair).

## Operator exposure (spec 007)

`joczbox-operator` publishes a workspace's services from
`spec.exposure.services`: `svc:15000` (the OpenCode browser app) and, opt-in,
`zellij:8082` (the zellij page). It does **not** expose 4096, for the SameSite
reason above. Each service gets a scope-qualified route
(`<scope>--<sandbox>--<service>`); the status URL is the browser URL and carries
no internal `:8080`.

The zellij **terminal** is a WebSocket. The OpenShell gateway's service path does
not carry the upgrade (loopback returns `101`; through the route it returns `502
protocol_error`, and `enable_websocket_tunnel` makes no difference). Use the
loopback forward:

```sh
openshell -g <gateway> --workspace <scope> forward service <sandbox> \
  --target-port 8082 --local 8082
# http://127.0.0.1:8082/ and the token from /sandbox/zellij-web-token.txt
```

`svc:15000` is HTTP/SSE and is routable.

## Lifecycle / teardown

- Deleting the sandbox clears its exposed services; re-run `apply.sh` after a
  recreate. The per-sandbox HTTPRoute persists.
- Teardown:

```sh
openshell service delete <sandbox> svc
openshell service delete <sandbox> web      # only if EXPOSE_WEB=1 was used
oc delete httproute -n openshell-example <sandbox>-services
oc delete backendtrafficpolicy -n openshell-example <sandbox>-streaming
```

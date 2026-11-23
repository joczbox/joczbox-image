# Local OpenShell sandbox test (zellij + OpenCode)

Purpose: validate the in-cluster workspace (one sandbox per org) locally,
using the OpenShell gateway with the podman driver. Names below use the
`joczbox` naming; the same steps work for any sandbox name.

Updated 2026-11-23 (image `a8af12f5…`, OpenCode 2.3.2, zellij 0.46.0).

## Prerequisites

- podman rootless, cgroup v2, subuid/subgid ranges
- `openshell` and `openshell-gateway` 0.1.7 (RPM), `podman.socket` active
- `systemctl --user enable --now openshell-gateway`
- Register the local gateway (use an isolated XDG config dir if you also
  use remote gateways):

  ```sh
  openshell gateway add --local https://127.0.0.1:17670
  ```

## Build

```sh
podman build \
  --build-arg BASE_IMAGE=localhost/opencode-dev:latest \
  -t localhost/joczbox-image:test \
  -f Containerfile.k8s .
```

## Run

```sh
export XDG_CONFIG_HOME=${XDG_CONFIG_HOME:-$HOME/.config}
openshell sandbox create \
  --from localhost/joczbox-image:test \
  --name sandbox-local \
  --policy scripts/k8s-sandbox-policy.yaml \
  -- /usr/local/bin/k8s-entrypoint.sh

# --forward is not repeatable in the 0.1.x CLI; start one forward per port:
openshell forward start -d 8082 sandbox-local
openshell forward start -d 4096 sandbox-local
```

## Credentials

Read them inside the sandbox:

```sh
openshell sandbox exec sandbox-local -- cat /sandbox/tokens.env
```

- `ZELLIJ_WEB_TOKEN` → http://127.0.0.1:8082/ (paste token, then attach to the
  session named by `ZELLIJ_SESSION`; default `uf-sandbox`)
- `OPENCODE_SERVER_PASSWORD` → API Basic auth on 4096 (not the web UI pairing prompt)
- `OPENCODE_SERVICE_URL` / `OPENCODE_PAIR_URL` → the OpenCode service the client pairs with

## OpenCode web client pairing (v2.3.2)

The 4096 page is the web client; it pairs with the OpenCode service (default
port 15000 in this test). Forward the service port and print a one-time link:

```sh
openshell forward start -d 15000 sandbox-local
openshell sandbox exec sandbox-local -- /usr/local/bin/k8s-pair
```

Paste the printed `http://127.0.0.1:15000/auth/connect/<code>` link into the
http://127.0.0.1:4096/ pairing page shortly after printing it (codes are
short-lived). Locally this works because both ports share the cookie host
`127.0.0.1`; through the cluster gateway the two ports are different hostnames
and only the service is routed — there, open the link directly in the browser
and use the service origin. See `deploy/phase2/README.md`.

The service UI is also directly reachable at http://127.0.0.1:15000/ with the
service password, which is the simplest local check.

## Findings / workarounds

- **Use the gnu zellij build (no shim).** The OpenShell seccomp runtime is
  default-allow with targeted blocks; `getrandom` is allowed. The earlier
  failure was specific to the static musl zellij build; the gnu 0.46.0 build
  works without the shim (verified). See
  `docs/openshell-seccomp-analysis.md`.
- **The sandbox policy must allow PTY devices** for zellij sessions:
  `/dev/pts`, `/dev/ptmx`, `/dev/tty`, `/dev/shm` (in addition to `/tmp`).
- **The toolchain is relocated to `/usr/local/bin`.** The image copies
  `uf`/`dewey`/`replicator`/`gaze`/`golangci-lint`/`govulncheck` and OpenSpec
  there (and creates the `uf` symlink), so
  `scripts/k8s-sandbox-policy.yaml` no longer grants `/home/dev`.
- **No-shim verification (2026-11-21):** all tools resolve under
  `/usr/local/bin` (`uf`, `dewey`, `replicator`, `gaze`, `opencode`, `zellij`,
  `openspec` 2.1.1, `golangci-lint`, `govulncheck`); OpenCode is v2.3.2 and
  zellij 0.46.0; zellij web (8082), the web client (4096), and the service UI
  (15000) all return 200.
- **`web_server true` conflicts** with the explicitly started web server.
  The entrypoint sets `web_server false`, starts the server, then creates the
  session; the session server must be owned by the entrypoint so it outlives
  CLI execs.
- **OpenCode v2.3.2 uses one-time pairing links for the web client.** The 4096
  page is the web client; it pairs with the OpenCode service. Redeeming the link
  with a browser sets an `opencode_session_15000` cookie (30 days) and redirects
  to the app. The startup `server password` is for API Basic auth, not the web
  UI. The entrypoint pins the service port (`OPENCODE_SERVICE_PORT`, default
  15000) and starts the service; `k8s-pair` prints the one-time link.
- **Non-GET requests carry `Origin`, and the service only accepts its own
  loopback origin** (`http://127.0.0.1:<port>`). Locally that matches; through
  the gateway the route rewrites the header. Reproduce with
  `curl -H 'Origin: https://…--svc…'` and see `deploy/phase2/README.md`.
- **`ripgrep` is installed** (`/usr/bin/rg`) for OpenCode's search tooling and
  for agents that call `rg` directly; `deploy/smoke.sh` asserts it runs.
- **Egress to `models.opencode.ai` is blocked** by the policy (startup logs
  `Failed to fetch models.dev`). Add allowed endpoints or configure providers
  explicitly.
- **`openshell sandbox create --forward` cannot be repeated**; use
  `openshell forward start -d <port> <sandbox>` per port.

## Cleanup

```sh
openshell forward stop 8082 sandbox-local
openshell forward stop 4096 sandbox-local
openshell forward stop 15000 sandbox-local
openshell sandbox delete sandbox-local
```

## Production notes

- Pin zellij, OpenCode, and UF tool versions; zellij and OpenCode are pinned,
  the UF tools currently inherit the dev image's toolchain.
- Tool relocation and the policy `/home/dev` removal are implemented.
- Source `OPENCODE_SERVER_PASSWORD` and `GH_TOKEN` from Secrets.
- No seccomp patch is required; the shim/gcc and `uf-shell` wrapper are removed.
- OpenShell sandbox is required (decision 2026-11-21); a plain pod is only a
  temporary development fallback.

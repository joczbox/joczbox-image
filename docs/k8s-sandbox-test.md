# Local OpenShell sandbox test (zellij + OpenCode)

Purpose: validate the proposed in-cluster workspace (one sandbox per org)
locally, using the OpenShell gateway with the podman driver.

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
  -t localhost/uf-workspace:test \
  -f Containerfile.k8s .
```

## Run

```sh
export XDG_CONFIG_HOME=${XDG_CONFIG_HOME:-$HOME/.config}
openshell sandbox create \
  --from localhost/uf-workspace:test \
  --name uf-workspace-test \
  --policy scripts/k8s-sandbox-policy.yaml \
  -- /usr/local/bin/k8s-entrypoint.sh

# --forward is not repeatable in the 0.1.x CLI; start one forward per port:
openshell forward start -d 8082 uf-workspace-test
openshell forward start -d 4096 uf-workspace-test
```

## Credentials

Read them inside the sandbox:

```sh
openshell sandbox exec uf-workspace-test -- cat /sandbox/tokens.env
```

- `ZELLIJ_WEB_TOKEN` → http://127.0.0.1:8082/ (paste token, attach to `uf-sandbox`)
- `OPENCODE_SERVER_PASSWORD` → API Basic auth (not the web UI pairing prompt)
- `OPENCODE_SERVICE_URL` → the OpenCode service the web client pairs with

## OpenCode web client pairing (v2.3.2)

The 4096 page is the web client; it pairs with the OpenCode service (default
port 15000 in this test). Forward the service port and print a one-time link:

```sh
openshell forward start -d 15000 uf-workspace-test
openshell sandbox exec uf-workspace-test -- /usr/local/bin/k8s-pair
```

Paste the printed `http://127.0.0.1:15000/auth/connect/<code>` link into the
http://127.0.0.1:4096/ pairing page within 5 minutes. The service UI is also
directly reachable at http://127.0.0.1:15000/ for local testing; the pairing
link is the authenticated path for the web client.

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
  page is the web client; it pairs with the OpenCode service. The startup
  `server password` is for API Basic auth, not the web UI. The entrypoint pins
  the service port (`OPENCODE_SERVICE_PORT`, default 15000) and starts the
  service; `k8s-pair` prints the one-time link. In production, use an external
  service URL and source the API password from a Secret.
- **Egress to `models.opencode.ai` is blocked** by the policy (startup logs
  `Failed to fetch models.dev`). Add allowed endpoints or configure providers
  explicitly.
- **`openshell sandbox create --forward` cannot be repeated**; use
  `openshell forward start -d <port> <sandbox>` per port.

## Cleanup

```sh
openshell forward stop 8082 uf-workspace-test
openshell forward stop 4096 uf-workspace-test
openshell forward stop 15000 uf-workspace-test
openshell sandbox delete uf-workspace-test
```

## Production notes

- Pin zellij, OpenCode, and UF tool versions; zellij and OpenCode are pinned,
  the UF tools currently inherit the dev image's toolchain.
- Tool relocation and the policy `/home/dev` removal are implemented.
- Source `OPENCODE_SERVER_PASSWORD` and `GH_TOKEN` from Secrets.
- No seccomp patch is required; the shim/gcc and `uf-shell` wrapper are removed.
- OpenShell sandbox is required (decision 2026-11-21); a plain pod is only a
  temporary development fallback.

# Local two-sandbox smoke test

A local smoke test of the two-sandbox solution (joczbox agent + jumpstarter
devcontainer) without Kubernetes/OpenShift or the `joczbox` operator. It uses a
plain Podman network and a locally-built sshd-enabled variant of the
devcontainer; the agent container is the production `joczbox-image`, unchanged.

## Prerequisites

- Podman, `kubectl` access to the OKD cluster (used to read the
  `joczbox-bootstrap/joczbox-enmaas` Secret and the remote profile in
  `config/site/`), Python 3, `git`, `ssh-keygen`.
- The `devcontainer-openshell` branch checked out at the worktree path
  (default `/wip/worktrees/github.com/jumpstarter-dev/jumpstarter-devcontainer-openshell`;
  override with `JUMPSTARTER_DIR`).
- The `joczbox-image` agent image built/present as `localhost/joczbox-image:path-convention`.

## Run

```sh
deploy/local/two-sandbox.sh
```

The script:

1. Creates the Podman network `two-sandbox` and the key volume
   `local-two-sandbox-keys` (ssh key pair generated inside a container).
2. Builds the devcontainer variant with `openssh-server` if it is not present.
3. Clones the jumpstarter source in `$JUMPSTARTER_DIR` into the devcontainer
   via a git bundle staged in `.opencode/tmp/local-two-sandbox`.
4. Starts the agent with `JOCZBOX_DEVCONTAINER=jumpstarter-dev`,
   `JOCZBOX_INFERENCE=remote` and `ENMAAS_API_KEY`/`HOSTED_LLM_BASE_URL` read
   from the OKD Secret and site profile (values are not printed).
5. Verifies: SSH link, repository head, Zellij two-sandbox session mode, the
   controller `make build` + `go test`, Rust `cargo test --test integration`,
   the agent web surfaces (ports 8082/4096/15000), and the pairing link.

The script prints `two-sandbox: PASS` when all checks succeed.

## Host access

Both sandboxes publish their ports on `127.0.0.1` only:

| Service | URL / port |
|---|---|
| Devcontainer sshd | `ssh -p $DEV_SSH_PORT root@127.0.0.1` (default `2222`) |
| Zellij web | `http://127.0.0.1:$ZELLIJ_PORT/` (default `8082`) |
| OpenCode web | `http://127.0.0.1:$OPENCODE_PORT/` (default `4096`) |
| OpenCode service (pairing) | `http://127.0.0.1:$OPENCODE_SERVICE_PORT/` (default `15000`) |
| Dewey MCP | `http://127.0.0.1:$DEWEY_PORT/mcp/` (default `13333`; host port `3333` is used by a local dewey) |

Override the host ports via the same-named environment variables, e.g.
`DEWEY_PORT=14444 deploy/local/two-sandbox.sh`. Container ports are unchanged.

## Tear down

```sh
deploy/local/two-sandbox.sh --down
```

The named volume `local-two-sandbox-keys` and the bundle/tmp artifacts under
`.opencode/tmp/local-two-sandbox` are kept for reuse. Remove them with

```sh
podman volume rm local-two-sandbox-keys
rm -rf .opencode/tmp/local-two-sandbox
```

## Notes

- The agent image bakes `HOSTED_LLM_BASE_URL_SITE=https://llm.example.com/v1` into its
  ENV and `k8s-entrypoint` prefers the `_SITE` variant. The local harness therefore writes
  `HOSTED_LLM_BASE_URL_SITE` (not only the plain variable); without it the hosted provider
  block points at the placeholder and requests fail with `getaddrinfo ENOTFOUND llm.example.com`.
- On recreating `agent-dev`, the web tokens and pairing links are regenerated. Re-open
  http://127.0.0.1:8082/ with the new `ZELLIJ_WEB_TOKEN` from `/sandbox/tokens.env`, and
  mint a new pairing link with `podman exec agent-dev /usr/local/bin/k8s-pair`.

- The devcontainer variant is for local testing only; it is not used in OKD.
- The agent container runs as root so it can read the bind-mounted identity.
- The remote provider environment is reused from OKD; the agent never sees the
  raw key in logs because the env file is written with mode `600` and never
  printed.

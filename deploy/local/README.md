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

- The devcontainer variant is for local testing only; it is not used in OKD.
- The agent container runs as root so it can read the bind-mounted identity.
- The remote provider environment is reused from OKD; the agent never sees the
  raw key in logs because the env file is written with mode `600` and never
  printed.

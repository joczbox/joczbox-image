# Contract: OpenShell Workspace Sandbox

## Creation

```sh
openshell sandbox create \
  --from registry.example.com/uf-workspaces/uf-workspace:latest \
  --name uf-phase1 \
  --policy scripts/k8s-sandbox-policy.yaml \
  -- /usr/local/bin/k8s-entrypoint.sh
```

## Required state

- `openshell sandbox get uf-phase1` → `Phase: Ready`.
- The sandbox image is the internal registry image.
- The policy grants `/dev/pts`, `/dev/ptmx`, `/dev/tty`, `/dev/shm`, `/tmp`;
  tools are under `/usr/local/bin`; `/home/dev` is not required.
- The entrypoint starts:
  - zellij web on `127.0.0.1:8082` and the `uf-sandbox` session,
  - OpenCode service on `15000` and web client on `4096`,
  - `/sandbox/tokens.env` with the zellij token, OpenCode service URL/password,
  - `/usr/local/bin/k8s-pair` for one-time pairing links.

## Workspace

- OpenShell managed workspace (2 GiB default) or the retained PVC fallback.
- Data-only persistence: workspace, OpenCode data, zellij cache.
- No secrets baked; Kubernetes Secret(s) for `GH_TOKEN` and future tokens.

## Failure modes

- Image pull denied → `ImagePullBackOff`/sandbox `Error`; fix the
  `system:image-puller` rolebinding/pull secret.
- Policy missing a path/PTY → entrypoint/session failure; use the committed
  policy.
- Workspace not writable → entrypoint writes fail; verify the managed mount.

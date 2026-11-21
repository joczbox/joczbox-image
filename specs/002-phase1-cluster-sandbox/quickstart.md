# Quickstart: Phase 1 — In-Cluster OpenShell Workspace Sandbox

Prerequisites: `okd` OpenShell gateway authenticated (admin), `oc` logged in,
the `openshell` 0.1.6 CLI, and the no-shim image/scripts from
`quick/k8s-sandbox-test`.

## 1. Build and publish the image

```sh
cd <workspace>/worktrees/github.com/unbound-force/containerfile-phase1
oc apply -f deploy/phase1/namespace.yaml
oc apply -f deploy/phase1/buildconfig.yaml
oc start-build uf-workspace -n uf-workspaces --from-dir=. --follow
oc get istag -n uf-workspaces uf-workspace:latest
```

## 2. Grant image-pull access

```sh
# Verify the sandbox service account/namespace first.
oc get sa -A | grep -E 'openshell.*sandbox'
oc apply -f deploy/phase1/image-pull-rolebinding.yaml
```

## 3. Create the workspace sandbox

```sh
~/.local/bin/openshell gateway select okd
bash deploy/phase1/create-sandbox.sh
~/.local/bin/openshell sandbox get uf-phase1
```

## 4. Port-forward and pair

```sh
bash deploy/phase1/forward.sh
~/.local/bin/openshell sandbox exec uf-phase1 -- cat /sandbox/tokens.env
~/.local/bin/openshell sandbox exec uf-phase1 -- /usr/local/bin/k8s-pair
```

- zellij: http://127.0.0.1:8082/ (token from `tokens.env`)
- OpenCode: http://127.0.0.1:4096/ (paste the one-time pairing link)
- service UI: http://127.0.0.1:15000/

## 5. Validate the cluster seccomp runtime

```sh
bash deploy/phase1/probe/run-probe.sh
```

## 6. Teardown

```sh
bash deploy/phase1/teardown.sh
```

## Second pass

The deferred investigations (workspace-size knob, Dewey sidecar/egress,
auth refresh, pairing automation, Service/Route, Vault, multi-arch, tool
pinning, restart/persistence) are tracked in `tasks.md` and executed in a
second pass after the first-pass tasks are complete.

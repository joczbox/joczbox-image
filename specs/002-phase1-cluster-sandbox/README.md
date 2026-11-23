# Spec 002 — Phase 1 cluster sandbox (historical)

This directory is the Speckit spec/plan/tasks for **Phase 1 of the pre-migration
work**, written when the project lived in `unbound-force/containerfile` and the
cluster objects were named `uf-*`. It is kept as the requirements and design
record; it is **not** a description of the current cluster.

Read it with this mapping in mind:

| Spec text (2026-11-21) | Current (2026-11-23) |
|---|---|
| namespace `uf-workspaces` | namespace `joczbox` |
| ImageStream/BuildConfig `uf-workspace` | `joczbox-image` |
| sandbox `uf-phase1` | `sandbox-3` (sandboxes are ephemeral) |
| Secrets `uf-phase1-runtime`, `uf-phase1-gh` | `joczbox-runtime`, `joczbox-gh` (neither created yet) |
| org `github.com/RoddieKieley`, `unbound-force` | `github.com/joczbox` |
| route `uf-phase1-services` | `<sandbox>-services`, gateway namespace |
| published ports 4096 + 15000 | 15000 only; 4096 is local-forward only |

Also superseded by later findings:

- the HTTPRoute must live in the **gateway namespace** (the sandbox-namespace
  route resolves no backendRef);
- routes are named **per sandbox** so several sandboxes can be exposed;
- public browser auth is a **cookie** from the pairing link, and writes need
  the route's `Origin` rewrite — `bearer-passthrough` is not a substitute.

Current operational documentation lives in `docs/`, `deploy/phase1/README.md`,
`deploy/phase2/README.md`, and `deploy/sandbox/README.md`.

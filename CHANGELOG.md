# Changelog: joczbox-image

## Unreleased

### Fixed

- The zellij and OpenCode org session bootstrap. The default zellij pane shell
  (`/usr/local/bin/k8s-shell`) renames the web-created session to
  `<git-host>:<org>`, reuses the initial `Tab #1` as `organization`, changes to
  the org root, and runs `oczjflow tabs` so the repository tab is created. A new
  `k8s-session-init` waits for the seed's `AGENTS.md` and creates the single
  OpenCode session at the org root. The outside session watcher and `.bashrc`
  hook are removed; the wrapper is the single owner.
- The `uf init` cleanup in `Containerfile.k8s` is non-fatal, so a local podman
  build does not fail on the transient `/tmp/ufnm` writer.

### Known zellij web behaviour

- zellij 0.46's web UI percent-encodes `:` in session names. The raw
  `<host>:<org>` session is the real one; the `%3A` entry is a web-layer
  duplicate. Delete the encoded entry or use a colon-free session name until
  the upstream web UI decodes it.

## 0.5.1-rc.0 — 2026-12-02

Pairs with `joczbox-operator` 0.5.1-rc.0. The operator is unchanged; the sandbox
image is rebuilt from the task-runner fix. This supersedes the 0.5.0 pairing tag,
which carried no image change.

### Fixed

- `scripts/k8s-entrypoint.sh` now exports the resolved
  `OPENCODE_LLM_BASE_URL`, `OPENCODE_LLM_MODEL`, `OPENCODE_LLM_API_KEY`,
  `HOSTED_LLM_BASE_URL` and `HOSTED_MODEL` before starting
  `/usr/local/bin/k8s-task-run`.
- The task runner is a child of the entrypoint. Without the export it did not
  inherit the site lab model and fell back to `lab/qwen3-coder`, which the
  generated provider block does not define. A fresh task sandbox failed in about
  20 seconds with `ModelUnavailable` before the agent read the change. The
  runner now selects the same provider/model the service config uses.

### Verified

- `bash images/task/test/task-payload-test.sh` passes.
- A local task workspace implemented an OpenSpec change, committed it and
  published PR #4; the merged repository passes `go test`, `go vet` and `gofmt`.
- A remote task workspace ran the hosted model with the `openshell:` credential
  handle; its duplicate-branch publish was refused as `PublishRefused` without
  overwriting the open PR.

### Compatibility

| Component | Version |
|---|---|
| Task payload / result | `joczbox.task/v1` / `joczbox.task-result/v1` |
| Publish result | `joczbox.publish/v1` |
| Seed result | `joczbox.seed/v1` |
| Operator | `joczbox-operator` 0.5.1-rc.0 |

Sandbox `5b863e0c…` replaces `75df33ce…`; publish `e11a03bd…` is unchanged. The
operator manifest is `joczbox-operator/releases/0.5.1-rc.0.yaml`.

## 0.4.0-rc.0 — 2026-12-02

Pairs with `joczbox-operator` 0.4.0-rc.0. No image code changes: this release
records how the operator publishes the surfaces the image already runs.

### Changed

- `deploy/phase2/README.md` documents the operator exposure contract:
  `svc:15000` (OpenCode browser app) and opt-in `zellij:8082` (zellij page).
- The zellij terminal is documented as a local
  `openshell forward service` path; the OpenShell gateway's service route does
  not carry the WebSocket upgrade.
- The OpenCode web client on 4096 remains unexposed: its SameSite session cookie
  cannot pair through the gateway.

### Compatibility

| Component | Version |
|---|---|
| Task payload / result | `joczbox.task/v1` / `joczbox.task-result/v1` |
| Publish result | `joczbox.publish/v1` |
| Seed result | `joczbox.seed/v1` |
| Operator | `joczbox-operator` 0.4.0-rc.0 |

The sandbox (`75df33ce`) and publish (`e11a03bd`) digests are unchanged; the
operator manifest is `joczbox-operator/releases/0.4.0-rc.0.yaml`.

## 0.3.0-rc.0 — 2026-12-02

Pairs with `joczbox-operator` 0.3.0-rc.0: every gateway command in the seed and
publish scripts names the installation's OpenShell workspace scope.

### Changed

- `images/publish/seed.sh` and `images/publish/publish.sh` pass
  `--workspace "$OPENSHELL_WORKSPACE"` to every `openshell … sandbox` command and
  default it to `default` when the operator sets none. The CLI defaults
  `--workspace` to `default`, so an omitted flag would operate on the wrong
  environment's sandbox and succeed silently.
- `hack/test.sh` fails a resource command that omits the scope and asserts the
  default exists.

### Compatibility

| Component | Version |
|---|---|
| Task payload / result | `joczbox.task/v1` / `joczbox.task-result/v1` |
| Publish result | `joczbox.publish/v1` |
| Seed result | `joczbox.seed/v1` |
| Operator | `joczbox-operator` 0.3.0-rc.0 |

Digests in `joczbox-operator/releases/0.3.0-rc.0.yaml`.

## 0.2.0-rc.0 — 2026-12-02

Pairs with `joczbox-operator` 0.2.0-rc.0: the sandbox selects its model from the
inference class the operator declares, and the base policy stops granting the lab.

### Added

- `JOCZBOX_INFERENCE` (`local` | `remote`) selects the provider block and the
  model: `local` uses `lab/$OPENCODE_LLM_MODEL`, `remote` uses
  `hosted/rits/deepseek-ai/DeepSeek-V4.1-Flash-1017` (glm-5-3 remains available in
  the provider block). The task runner derives its `--model` the same way;
  `TASK_MODEL` still overrides both.
- The tracked test runner gained the opencode-config render check, so a broken
  config heredoc fails the suite rather than a sandbox.

### Changed

- `scripts/k8s-sandbox-policy.yaml` no longer grants the lab host: the operator's
  class profiles do. The image copy is kept in parity by a gateway test.
- The remote default model moved from `rits/zai-org/glm-5-3` to
  `rits/deepseek-ai/DeepSeek-V4.1-Flash-1017`. The 0.1.0-rc.0 notes describe what
  that candidate shipped with.

### Compatibility

| Component | Version |
|---|---|
| Task payload / result | `joczbox.task/v1` / `joczbox.task-result/v1` |
| Publish result | `joczbox.publish/v1` |
| Seed result | `joczbox.seed/v1` |
| Operator | `joczbox-operator` 0.2.0-rc.0 |

Tested with operator `sha256:959a53be…`; this image is `sha256:f0335f54…`.

## 0.1.0-rc.0 — 2026-12-02

First release candidate: the sandbox supervisor and the publish/task scripts
that the `joczbox-operator` drives.

### Added

- **Task runner** (`/usr/local/bin/k8s-task-run`): consumes
  `/sandbox/task/payload.json` (`joczbox.task/v1`) and writes
  `/sandbox/task/result.json` (`joczbox.task-result/v1`).
  - Starts at boot and waits for work, so a payload delivered after the sandbox
    is up is picked up without a restart.
  - Resets the checkout to `opsx/<change>` before every attempt; a restart does
    not repeat an attempt whose result is already on disk.
  - Refuses a missing change directory before the agent starts
    (`failureKind: missing-change`).
  - Runs the agent under the declared budget with an explicit hosted model
    (`--model`, default `hosted/rits/zai-org/glm-5-3`).
  - Commits as `joczbox task <task.runner@joczbox.kieley.io>`; keeps tool state
    (`.uf/`) out of the index via a repository-local exclude.
  - Redacts credential-shaped strings and caps the output tail at 1 KiB before
    writing the result, because that tail reaches `status`.
- **Publish push** refuses a second publication over an open pull request:
  identical content republishes with no push, a different commit is refused as
  `existing-pull-request` naming the PR.
- **Hosted provider wiring**: the OpenCode config reads
  `HOSTED_LLM_BASE_URL` (site build) with `{env:ENMAAS_API_KEY}`, so the hosted
  provider works without a runtime patch.

### Verification

```sh
bash hack/test.sh    # every suite below, plus syntax, JSON/YAML and secret shapes
```

| Suite | Covers |
|---|---|
| `images/publish/test/push-test.sh` | push outcomes incl. republish and existing-PR refusal |
| `images/publish/test/publish-test.sh` | gate/Job result contract |
| `images/publish/test/seed-context-test.sh` | seed context staging |
| `images/task/test/task-payload-test.sh` | payload intake, argv, reset, identity, redaction, timeout, restart |

### Compatibility

| Component | Version |
|---|---|
| Task payload / result | `joczbox.task/v1` / `joczbox.task-result/v1` |
| Publish result | `joczbox.publish/v1` |
| Seed result | `joczbox.seed/v1` |
| Operator | `joczbox-operator` `0.1.0-rc.0` |
| Base | `quay.io/unbound-force/opencode-dev` (pinned digest) |

Tested with operator image `sha256:baf4fab5…`.

# Policy-update fallback (narrow CLI use)

Status: **design, nothing implemented.** 2026-11-24. Companion to
[`operator-migration.md`](operator-migration.md) (S5) and
[`operator-s0-requirements.md`](operator-s0-requirements.md) (Q2 decision).

The operator uses `ai-openshell/sdk-go` for everything except applying a
**whole policy document to a live sandbox**, which the SDK does not expose. This
document defines the one place the `openshell` CLI may be used, the contract
around it, and the conditions under which it is removed.

## 1. Why a fallback exists

The SDK's public policy surface is read/draft only:

| Capability | SDK | Needed by |
|---|---|---|
| `GetDraftPolicy`, `ApproveDraftChunk`, `ApproveAllDraftChunks`, `ClearDraftChunks`, `EditDraftChunk`, `UndoDraftChunk` | yes | agent-proposed deltas |
| `GetSandboxPolicyStatus`, `ListSandboxPolicies` (revisions with full document) | yes | status, drift detection |
| `SubmitPolicyAnalysis` | proto only, not exported | server-side analysis |
| **Set/replace the policy document on a live sandbox** | **no** | S5 (`EgressPolicy` reconcile) |
| `SandboxSpec.Policy` at create | yes | new sandboxes |

Evidence: the SDK proto has 80 methods and none of them set a policy; the CLI
binary exposes the same method set. Gateway logs show no `SetPolicy`-style RPC —
policy writes appear to ride `RelayStream` to the sandbox supervisor, which the
SDK does not model. The CLI, however, demonstrably does it (`policy set` has
been our only apply path for v1→v2).

So the fallback is not "we didn't look hard enough": it is a real API gap, and
it is narrow by construction.

## 2. Verified mechanics (2026-11-24)

The CLI cannot authenticate non-interactively on its own:

- `openshell gateway add --oidc-issuer … --oidc-client-id …` immediately starts
  a **browser** flow; with `OPENSHELL_NO_BROWSER=1` it still waited ~120 s, then
  failed and **removed the registration**.
- `OPENSHELL_OIDC_CLIENT_SECRET` alone does not switch it to client credentials.

It authenticates happily from seeded files, which is how this fallback works.
Verified end to end in an isolated `XDG_CONFIG_HOME`:

```text
1. SDK:  oidc.ClientCredentials(ctx, issuer, clientID, secret, audience)
         -> oauth2.Token
2. write <XDG>/openshell/gateways/<name>/metadata.json
         {name, gateway_endpoint, is_remote:true, gateway_port:0,
          auth_mode:"oidc", oidc_issuer, oidc_client_id:<audience>}
   write <XDG>/openshell/gateways/<name>/oidc_token.json (0600)
         {access_token, issuer, client_id:<audience>}
3. CLI:  openshell sandbox get sandbox-3 -g <name> -o json
         -> name=sandbox-3 phase=Ready current_policy_version=2
   CLI:  openshell policy get sandbox-3 -g <name> --full -o json
         -> version 2
```

The CLI needs only `XDG_CONFIG_HOME` (no `HOME`, no kubeconfig, no `oc`). The
binary is 26 MB and the host CLI is `0.1.7`, which works against server
`0.1.6-rhaiv.4`.

**Not yet verified (S5 acceptance):** an actual `policy set` through this
seeded path, including whether re-applying identical content increments the
policy version, and the CLI's exit codes for an invalid document.

## 3. Contract

The fallback is **not** part of the `Gateway` interface. It lives in its own
package so that:

- no reconciler can call it by accident through the SDK abstraction;
- it can be disabled with one flag and one dependency removed;
- tests can fake the process runner without touching gateway fakes.

```go
// package policyapply
type Applier interface {
    // Apply replaces the sandbox policy with doc and waits for it to load.
    Apply(ctx context.Context, sandbox string, doc PolicyDocument) (Result, error)
}

type Result struct {
    Applied     bool   // false when the live policy already matched
    VersionFrom uint32
    VersionTo   uint32
}
```

Invariants:

- Only the S5 `EgressPolicy` reconciler constructs an `Applier`; it is not
  reachable from status/read paths.
- `Apply` is single-flight per sandbox (whole-document replace; concurrent
  applies would fight).
- `Apply` returns `Applied=false` when the desired document already matches, so
  a steady-state reconcile performs no write and no version churn.
- It never takes `--global`; every apply names one sandbox.

## 4. Execution protocol

1. **Read current state via the SDK** — `Policy().GetStatus` +
   `Policy().ListAll` (the revision carries the full document). Fail if the
   sandbox is not found or not Ready; do not push policy at a sandbox that is
   still provisioning.
2. **Canonicalise and compare** — normalise the desired document (map ordering,
   default fields) and compare with the current revision's document. Equal →
   return `Applied=false`.
3. **Ensure a fresh token** — re-use the operator's client-credentials source;
   if the cached token has <60 s left, mint one. (The CLI parses expiry from the
   JWT; a stale file yields `invalid token: ExpiredSignature`.)
4. **Seed the CLI config** into an `emptyDir` (`XDG_CONFIG_HOME`), mode 0700 for
   the gateway dir, 0600 for the token. `metadata.json` is written once per
   process start; the token file is rewritten on each mint.
5. **Materialise the document** — write YAML to a 0600 temp file in the same
   `emptyDir`, `fsync`, then `rename` into place. No shell, no heredoc.
6. **Invoke** with an argv slice (never `sh -c`):

   ```text
   openshell policy set --policy <file> --wait --timeout <n> \
     --color never -g <gateway> --workspace <ws> <sandbox>
   ```

   Bound by `context.WithTimeout` (CLI `--timeout` plus a small margin); on
   expiry kill the process group.
7. **Verify by read-back** — re-read `Policy().GetStatus`. Success requires
   `ActiveVersion` to advance and the stored revision to match the desired
   document. Do not trust the exit code alone.
8. **Clean up** — remove the temp document in a defer; the token file stays for
   the next apply.

## 5. Failure classification

| Symptom | Class | Action |
|---|---|---|
| exit 0, but read-back shows old version | `VerifyFailed` | retry once, then condition `PolicyApplyFailed` |
| `ExpiredSignature` / auth error | `Unauthenticated` | mint a token, retry once, then fail closed |
| connection refused / timeout / 5xx | `Unavailable` | backoff and retry (bounded) |
| document rejected (parse/validation) | `Invalid` | terminal; surface a **bounded, redacted** message; event |
| sandbox not Ready | `Precondition` | requeue without applying |

The CLI's human-formatted output is never parsed for success; only exit code
plus the SDK read-back decide the outcome. If a message must be surfaced,
truncate and strip host/path details.

## 6. Security requirements

- argv-only invocation; the policy path is generated by us, never interpolated
  from a CR.
- Token never appears in argv, logs, events, or status — only in the 0600 file
  inside an `emptyDir`.
- `--gateway-insecure` is forbidden; TLS uses system roots (public gateway host)
  or a mounted CA.
- No `--global`; no other CLI subcommand is permitted by the `Applier`
  implementation (allowlist, enforced in code review and a unit test).
- Manager image: non-root, read-only rootfs, pinned CLI version
  (`0.1.7`, checksum-verified at build), writable `emptyDir` only.
- Policy documents are treated as internal config (hostnames, binaries) even
  though they contain no credentials.

## 7. Observability

- `policyapply_total{result="applied|unchanged|failed"}`,
  `policyapply_duration_seconds`.
- Events: `PolicyApplied` with `from`/`to` versions; `PolicyApplyFailed` with
  reason class only.
- Condition `PolicyLoaded` on the workspace reflects the read-back version, not
  the CLI's claim.

## 8. Testing

| Layer | Test |
|---|---|
| Unit | argv construction; canonical-equality (equal documents → `Applied=false`); token refresh threshold; error classification |
| Process fake | injectable runner asserts timeout, no-shell invocation, temp-file permissions |
| Seeding | replicate the verified experiment: mint via SDK, seed files, run `policy get` — a test that fails if the CLI's file format changes |
| Integration (S5) | throwaway sandbox: apply a doc that adds a host, verify reachable; remove it, verify denied; apply unchanged doc, assert version does **not** increment |
| Guard | a test asserting no other CLI subcommand is referenced in the package |

## 9. Removal criteria

Delete this package when **any** of the following lands:

1. the SDK exports a set/replace-policy method backed by a gateway RPC;
2. the gateway documents a supported policy-apply RPC we can call directly;
3. `SubmitPolicyAnalysis`-based declarative apply becomes the supported path.

Until then it is a deliberate, documented exception — one subcommand, one
package, one flag (`--enable-policy-fallback`, default on for S5, off in tests).

## 10. Known unknowns to close in S5

- Does re-applying an identical document bump the version? (If yes, the
  equality check is mandatory, not an optimisation.)
- Exact CLI exit codes for invalid YAML versus server rejection.
- Whether `policy set` accepts a file path only, or `-` for stdin (help says
  path; assume file).
- Whether the CLI needs the gateway's CA file when reached by its in-cluster
  service URL, or whether the public hostname plus system roots is preferred
  from a pod.

# OpenShell sandbox seccomp analysis (2026-11-21)

> **Conclusion still current (2026-11-23).** The runtime remains default-allow
> with targeted blocks; no seccomp patch or shim is needed. The image ships the
> **gnu** zellij 0.46.0 build and the shim/gcc are gone. Only the image name in
> the probe transcripts changed: `localhost/uf-workspace:test` is now
> `localhost/joczbox-image:test`, and `scripts/k8s-sandbox-policy.yaml` is the
> same policy (now with extra network rules). Keep this document for the
> evidence and the contingency (patching `crates/openshell-sandbox`).


## Executive summary

- The OpenShell sandbox seccomp filter is **default-allow with targeted blocks**
  (source: `ai-openshell/openshell`, `crates/openshell-sandbox/src/sandbox/linux/seccomp.rs`).
  Neither the main rules, the child hardening program, nor the notification
  filter blocks `getrandom`, and the **v0.1.6/v0.1.7 tags** are the same.
- A live probe in the local 0.1.7 runtime shows `getrandom`, `/dev/urandom`,
  `/dev/ptmx`, `TIOCSPTLCK`/`TIOCGPTN`, `posix_openpt`, `AF_UNIX`/`AF_INET`
  sockets, and `fork` all **succeed**. Only the designed blocks are visible:
  `clone3` → `ENOSYS` (compatibility fallback) and `execveat+AT_EMPTY` → `EPERM`.
- The earlier zellij panic (“could not retrieve random bytes for uuid:
  Permission denied”) is specific to the **static musl zellij build**. The
  **gnu** zellij 0.46.0 works **without the getrandom shim**: web server
  online, `create-token` succeeds, and a session is created.
- **Conclusion: no seccomp patch is required.** Use the gnu zellij build,
  remove the shim (and its gcc build), keep the PTY policy, and relocate the
  toolchain. Validate the cluster 0.1.6-rhaiv.4 runtime with the same probe once
  the `okd` OIDC token is refreshed.
- **Implemented (2026-11-21):** gnu zellij with no shim/gcc, toolchain in
  `/usr/local/bin`, policy without `/home/dev`, `default_shell "bash"`.
  Verified locally: zellij web + session, OpenCode v2.3.2, and all three web
  surfaces return 200.

## 1. Filter design (upstream source)

Source repo: `https://github.com/ai-openshell/openshell` (redirect from
`NVIDIA/OpenShell`), tags `v0.1.6` and `v0.1.7`.

- `crates/openshell-sandbox/src/sandbox/linux/seccomp.rs`
  - `SeccompFilter::new(rules, SeccompAction::Allow, Errno(EPERM), arch)` —
    default allow, targeted blocks only.
  - Socket-domain allowlist (`AF_UNIX`, `AF_NETLINK`; `AF_INET`/`AF_INET6` when
    networking mode is Proxy/Allow), netlink route-only.
  - Unconditional blocks: `memfd_create`, `ptrace`, `bpf`, `process_vm_readv`,
    `process_vm_writev`, `pidfd_getfd`, `pidfd_send_signal`, `io_uring_setup`,
    `mount` and the new mount API, `setns`, `umount2`, `pivot_root`,
    `userfaultfd`, `perf_event_open`.
  - Conditional: `execveat+AT_EMPTY_PATH`, `unshare/clone+CLONE_NEWUSER`,
    `seccomp+SET_MODE_FILTER`.
  - Compatibility filter: `clone3`/`pidfd_open` → `ENOSYS`.
- `crates/openshell-sandbox/src/linux/child_seccomp.rs`
  - Hand-built BPF with unconditional denies for cross-process, namespace,
    mount, capability/identity, io_uring, and related primitives; signal,
    scheduling, `fcntl` F_SETOWN, and `ioctl` FIOSETOWN/SIOCSPGRP restrictions;
    default allow.
- `crates/openshell-sandbox/src/linux/seccomp_notify.rs`
  - `USER_NOTIF` only for network (`socket`, `connect`, `bind`, `listen`,
    `sendto`, `sendmsg`, `sendmmsg`, `setsockopt`), `openat`/`openat2`/`open`,
    signals, and mediated scheduling syscalls; default `ALLOW`.
  - The network broker mediates egress; this is the policy enforcement point.
- `grep getrandom` returns **nothing** in the main, child, or notify sources
  for `v0.1.6` and `v0.1.7`.

## 2. Live probe (local 0.1.7, podman driver)

Sandbox image `localhost/uf-workspace:test`, policy
`scripts/k8s-sandbox-policy.yaml` (PTY devices + `/home/dev` read).

| Probe | Result |
|---|---|
| `getrandom(16)` | `ret=16 errno=0` |
| `open /dev/urandom` + `read` | success |
| `open /dev/ptmx` | success |
| `ioctl TIOCSPTLCK` / `TIOCGPTN` | success |
| `posix_openpt` | success |
| `socket AF_UNIX` / `AF_INET` | success |
| `fork` | success |
| `clone3` | `ENOSYS` (designed compatibility fallback) |
| `execveat+AT_EMPTY_PATH` | `EPERM` (designed block) |

Zellij gnu 0.46.0, **without LD_PRELOAD**: web server online, `create-token`
succeeds, and `attach --create-background` creates a live session.

## 3. Root cause correction

- The earlier failure was the **static musl** zellij binary. The getrandom shim
  cannot affect a statically linked binary (LD_PRELOAD is not applied); the
  shim was paired with the gnu build by coincidence, and the gnu build works
  without it.
- The seccomp runtime does not block `getrandom`; a future seccomp patch is
  unnecessary for the current stack.
- The real sandbox requirements are policy-level:
  - PTY devices: `/dev/pts`, `/dev/ptmx`, `/dev/tty`, `/dev/shm` (plus `/tmp`).
  - Landlock: `/home/dev` is hidden unless granted; relocate tools to
    `/usr/local/bin` or `/opt` and include the path instead.

## 4. Remediation options

### A. Use the gnu zellij build (recommended, no seccomp change)

- Keep zellij 0.46.0 gnu x86_64 (dynamic); remove `getrandom-shim.c`, the
  compiled `.so`, the `LD_PRELOAD` wrapper, and the gcc install from the image.
- Keep the PTY policy; relocate the toolchain; drop `/home/dev` from the
  policy once relocation is done.
- Rebuild and re-run the local sandbox to confirm zellij web + OpenCode 2.3.2.

### B. Contingency: patch the sandbox runtime (only if a future runtime blocks a needed syscall)

- Source: `ai-openshell/openshell` at the tag matching the gateway
  (`v0.1.6`/`v0.1.7`; the cluster image is
  `quay.io/opendatahub/odh-openshell-sandbox:v0.1.6-rhaiv.4`).
- Change the relevant rule list:
  - `seccomp.rs` / `child_seccomp.rs`: remove the syscall from the block list
    (or add an explicit allow rule where the default is not allow).
  - `seccomp_notify.rs`: do not add the syscall to the `USER_NOTIF` set unless
    the broker handles it.
- Build the sandbox runtime image (`openshell-sandbox`) and publish to the
  internal registry or quay.
- Point the Hypershell controller at it (the deployment env is the source of
  truth for the FullSend gateway):
  - `hypershell-controller` (namespace `hypershell`) env
    `GATEWAY_SANDBOX_RUNTIME_IMAGE` currently
    `quay.io/opendatahub/odh-openshell-sandbox:v0.1.6-rhaiv.4`.
  - The controller renders `openshell-gateway-config` (ConfigMap) with
    `[openshell.drivers.kubernetes].sandbox_runtime_image`; patching the
    ConfigMap alone may be reconciled away.
  - Restart/reconcile the controller; the gateway reprovisions sandboxes with
    the new runtime image.
- Requirements: Rust toolchain, reproducible build, registry/pull access,
  version compatibility with gateway `v0.1.6-rhaiv.4` (protocol), policy
  `fail_closed`, image pull policy, test matrix (zellij web, OpenCode 2.3.2,
  PTY, egress), security review, upstream contribution.
- The community `OpenShellGateway` CR (`openshell` in `ogo`) is a different
  operator; it exposes `spec.sandbox.workspaceStorageSize` (2Gi) but not the
  runtime image. Use the Hypershell controller env for the FullSend gateway.

### C. Not recommended

- Static musl zellij + shim: the shim cannot hook a static binary; the static
  build is not the supported path.
- Plain pod: decision 1 requires the OpenShell sandbox; a plain pod is only a
  development fallback.
- Different isolation backend (kata/gVisor): out of scope.

## 5. Cluster validation (pending)

- The local probe above used the **0.1.7** runtime. The cluster gateway is
  **0.1.6-rhaiv.4** with
  `sandbox_runtime_image=quay.io/opendatahub/odh-openshell-sandbox:v0.1.6-rhaiv.4`.
  The `v0.1.6` source has the same default-allow design (no getrandom block),
  but run the probe on the cluster runtime to confirm the downstream build.
- Current blocker: the `okd` gateway OIDC token is expired
  (`invalid_grant: Token is not active`). After refresh, create a short-lived
  sandbox with the default image and run a static probe
  (`getrandom`, PTY, `clone3`, `execveat+AT_EMPTY`).
- If the cluster probe shows a needed syscall blocked, use option B.

## 6. Findings for the gateway/workspace configuration

- Cluster gateway config (`openshell-gateway-config`,
  namespace `openshell-example`):
  - `compute_driver=kubernetes`, `workspace_mode=managed`,
    `sandbox_runtime_image=quay.io/opendatahub/odh-openshell-sandbox:v0.1.6-rhaiv.4`,
    `supervisor_image=quay.io/opendatahub/odh-openshell-supervisor:v0.1.6-rhaiv.4`,
    `policy_validation_failure_mode=fail_closed`,
    `allow_driver_config=false`, `resource_admission.enabled=true`,
    `enable_loopback_service_http=true`, `enable_websocket_tunnel=false`.
  - Vault credential driver is configured
    (`openshell-vault.svc:8200`, kubernetes auth, kv v2).
- Hypershell controller (`hypershell-controller`) env:
  - `GATEWAY_IMAGE=quay.io/opendatahub/odh-openshell-gateway:v0.1.6-rhaiv.4`
  - `GATEWAY_SUPERVISOR_IMAGE=quay.io/opendatahub/odh-openshell-supervisor:v0.1.6-rhaiv.4`
  - `GATEWAY_SANDBOX_RUNTIME_IMAGE=quay.io/opendatahub/odh-openshell-sandbox:v0.1.6-rhaiv.4`
- Community operator CR (`openshell` in `ogo`):
  - `spec.sandbox.workspaceStorageSize: "2Gi"` — a native, configurable
    workspace size (good reference for decision 2).
  - `spec.image` (gateway digest), `spec.supervisorImage`,
    `spec.sandbox.defaultImage`, `spec.auth.openshift`, `spec.route`.
- The Hypershell-provisioned gateway uses `workspace_mode=managed`; the size
  knob for that path is not exposed in the controller env inspected here. This
  is an open item for decision 2 (StatefulSet PVC vs native managed size).

## 7. Recommendations

1. Remove the shim and use the gnu zellij build; no seccomp patch.
2. Keep the PTY policy; relocate tools to `/usr/local/bin`/`/opt`; drop
   `/home/dev` from the policy.
3. Run the cluster probe after OIDC refresh; if needed, use option B.
4. Add the contingency patch path to the Phase 2/3 backlog, not the critical
   path.
5. Keep `policy_validation_failure_mode=fail_closed` and the egress broker;
   the seccomp design is sound for the workload.

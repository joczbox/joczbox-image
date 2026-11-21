# Contract: Cluster Seccomp Probe

## Inputs

- `okd` gateway authenticated (admin), `openshell` 0.1.6 CLI.
- A minimal sandbox from the gateway default image
  (`nvcr.io/nvidia/base/ubuntu:24.04`) or an already-cached image.
- A static probe binary (`CGO_ENABLED=0 go build -o probe-static`).

## Procedure

```sh
openshell sandbox create --from nvcr.io/nvidia/base/ubuntu:24.04 \
  --name uf-seccomp-probe -- sleep 600
openshell sandbox upload uf-seccomp-probe ./probe-static /tmp/probe --no-git-ignore
openshell sandbox exec uf-seccomp-probe -- /tmp/probe
openshell sandbox delete uf-seccomp-probe
```

## Expected results (0.1.6-rhaiv.4)

| Probe | Expected |
|---|---|
| `getrandom(16)` | success |
| `open/read /dev/urandom` | success |
| `open /dev/ptmx` | success |
| `ioctl TIOCSPTLCK` / `TIOCGPTN` | success |
| `socket AF_UNIX` / `AF_INET` | success |
| `fork` | success |
| `clone3` | `ENOSYS` |
| `execveat+AT_EMPTY_PATH` | `EPERM` |

## Outcome

- Matching results: no seccomp patch required; continue Phase 1.
- Different results: record the syscall/errno; use the contingency runtime-patch
  path in `docs/openshell-seccomp-analysis.md` (build/publish a patched
  `odh-openshell-sandbox`; set `hypershell-controller`
  `GATEWAY_SANDBOX_RUNTIME_IMAGE`).

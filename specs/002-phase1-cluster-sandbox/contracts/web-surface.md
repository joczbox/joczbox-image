# Contract: Web Surfaces and Pairing (Phase 1)

## Port-forward

```sh
openshell forward start -d 8082 uf-phase1
openshell forward start -d 4096 uf-phase1
openshell forward start -d 15000 uf-phase1
```

- Local `127.0.0.1:8082` → zellij web.
- Local `127.0.0.1:4096` → OpenCode web client.
- Local `127.0.0.1:15000` → OpenCode service.

`openshell forward start` uses the active `okd` gateway; the ports are
forwarded to the sandbox loopback.

## Zellij

- `GET /` → 200 (Zellij Web Client).
- Login token from `/sandbox/tokens.env` (`ZELLIJ_WEB_TOKEN`); attach to
  `uf-sandbox`.

## OpenCode

- `GET /` on 4096 → web client pairing page.
- Pairing: run `/usr/local/bin/k8s-pair` in the sandbox and paste the printed
  `http://127.0.0.1:15000/auth/connect/<code>` link within 5 minutes.
- API: unauthenticated calls → 401; Basic auth (`opencode:<server password>`)
  → 200. The password is in `/sandbox/tokens.env`.
- The service UI at 15000 is directly reachable for local testing; it is not
  the authenticated remote path.

## Phase 2

A Service and Route replace the port-forwards; the pairing link must use the
externally reachable service URL. The service UI must not be exposed without
authentication.

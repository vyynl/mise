# ADR 0013 — One container, one public URL, no networking in the app

**Status:** Accepted (2026-11-25)
**Context:** Mise runs on a private host. The operator may expose it through a
reverse proxy, a tunnel, a LAN address, or `localhost` only. Earlier scaffolding
assumed a specific tunnel and hard-coded `https`/`PHX_HOST` into links, WebAuthn
and OAuth callbacks. That makes a local HTTP deployment fail and couples the app
to one networking vendor.

## Decision

### 1. `PUBLIC_URL` is the only external address the app knows

```
PUBLIC_URL=https://mise.example.com
PUBLIC_URL=http://192.168.1.20:4000
PUBLIC_URL=http://localhost:4000
```

`Mise.PublicUrl` validates it as a bare HTTP(S) origin and derives:

- Phoenix's endpoint `url` (which feeds `MiseWeb.Endpoint.url()`: JSON-LD
  canonical URLs, admin setup links);
- the WebAuthn origin (RP ID is `:auto` from that origin);
- GitHub/Google OAuth redirect URIs (`PUBLIC_URL/auth/<provider>/callback`);
- the session cookie's `Secure` flag (`https` → true).

It is required in a production release and defaults to
`http://localhost:4000` in dev/test. No other host variable exists.

### 2. Networking stays outside the image

Mise binds HTTP on `PORT` inside the container. It does not:

- terminate TLS, obtain certificates, or serve HTTPS itself;
- redirect HTTP→HTTPS (it sends HSTS when `PUBLIC_URL` is `https://`, derived
  from the declared origin, not from a request header);
- manage DNS, tunnels, or reverse-proxy configuration;
- trust `X-Forwarded-*` or client-IP headers for URL generation, access control
  or rate limiting.

TLS termination and redirect policy belong to the operator's proxy. The
previous compile-time `force_ssl` config was removed because it made a local or
plain-HTTP deployment unusable and encoded a networking assumption into the
build.

`check_origin` remains Phoenix's same-origin default. The browser's
`Origin`/`Host` pair must reach the app unchanged for the LiveView socket;
`docs/DEPLOYMENT.md` covers the proxy requirement.

### 3. Cookie security is runtime, not build-time

`MiseWeb.Plugs.Session` wraps `Plug.Session` and sets `Secure` from
`PUBLIC_URL`'s scheme at request time. A production release served over
`http://` can sign in; `https://` gets secure cookies. Deciding from
`MIX_ENV` would break the first case, and deciding from the request scheme would
trust a proxy header.

### 4. The deployment is one container and one volume

- `/data/mise.db` (SQLite, ADR 0011) and `/data/backups/` live on the volume.
- Migrations run when the release starts (`skip_migrations?` is false under a
  release); no separate migration job is required.
- `GET /health` checks the database and returns no household data. The image
  and the Portainer stack use it for health checks.
- A nightly Oban job snapshots with `VACUUM INTO`, verifies integrity, writes
  `0600`, and prunes by `BACKUP_RETENTION_DAYS`. Restore is offline.
- `bin/create-admin` provisions the first account from the same release, using
  `PUBLIC_URL` for the setup link.

### 5. Portainer stack, no tunnel labels

`deploy/portainer-stack.yml` declares the service, volume, environment
interpolation, restart policy and health check. It deliberately contains no
proxy/tunnel sidecar, labels, DNS or certificate settings.

## Alternatives considered

- **Bundle a tunnel/proxy** — couples the app to a vendor, expands the security
  surface and prevents local-only use.
- **Keep compile-time `force_ssl`/`PHX_HOST`** — breaks HTTP/local deployments
  and makes the public origin a build-time decision.
- **Derive the origin from the request `Host`/`X-Forwarded-*`** — spoofable and
  produces inconsistent links/WebAuthn origins behind a proxy.
- **Compile the Secure flag from `MIX_ENV`** — a production release cannot then
  run over plain HTTP, which is a supported local mode.
- **External database/queue** — unnecessary at household scale (ADR 0011).

## Consequences

- The operator must set `PUBLIC_URL` correctly; wrong values show up as wrong
  links or failed passkeys, not silent fallbacks.
- TLS termination and HTTP→HTTPS redirects are the proxy's job; the app sends
  HSTS for an `https://` public origin. `SECURITY.md` states this explicitly.
- A LAN deployment over plain HTTP supports TOTP but not passkeys; WebAuthn's
  secure-context requirement is documented rather than worked around.
- Backups remain local to `/data` unless the operator copies them; the app does
  not assume a backup target.
- The app has no vendor-specific networking code and can move between proxy,
  tunnel and local-only setups without a rebuild.

# Deployment

Mise ships as one Docker image. It does **not** manage TLS, DNS, tunnels or
reverse proxies: point traffic at its HTTP port however you prefer (a proxy, a
tunnel, a LAN address, or nothing at all) and tell it the address users type via
`PUBLIC_URL`. Everything else in this document is about the container, its
volume, and its data.

## Requirements

- Docker (or a compatible runtime) and a persistent volume.
- A generated `SECRET_KEY_BASE` (`mix phx.gen.secret` or `openssl rand -hex 32`).
- `PUBLIC_URL`: the external origin, `http://` or `https://`, no path.
- Optional: an image registry if you do not build on the host.

## Quick start

```bash
docker build -t mise:latest .

docker volume create mise_data

docker run -d --name mise \
  -p 127.0.0.1:4000:4000 \
  -e PUBLIC_URL=http://localhost:4000 \
  -e SECRET_KEY_BASE="$(openssl rand -hex 32)" \
  -e DATABASE_PATH=/data/mise.db \
  -v mise_data:/data \
  mise:latest

curl -fsS http://127.0.0.1:4000/health
```

Create the first administrator after the container is healthy:

```bash
docker exec \
  -e MISE_ADMIN_EMAIL=you@example.com \
  -e MISE_ADMIN_NAME="Your Name" \
  mise /app/bin/create-admin
```

Open the printed single-use link (24 hours) from the device that will hold the
passkey. Accounts are admin-provisioned; there is no self-registration.

## Configuration

| Variable | Required | Meaning |
|---|---|---|
| `PUBLIC_URL` | prod | The origin users type. Drives generated links (JSON-LD, setup links), WebAuthn origin, OAuth callbacks and the `Secure` cookie flag. |
| `SECRET_KEY_BASE` | prod | Cookie/session signing secret. 64+ random bytes. Rotating it signs everyone out. |
| `DATABASE_PATH` | prod | SQLite file; default in the image is `/data/mise.db`. |
| `PORT` | no | HTTP port inside the container (default `4000`). |
| `POOL_SIZE` | no | Database pool size (default `5`). |
| `BACKUP_PATH` | no | Snapshot directory (default `dirname(DATABASE_PATH)/backups`). |
| `BACKUP_RETENTION_DAYS` | no | Delete snapshots older than this after a successful nightly run (default `14`). |
| `DNS_CLUSTER_QUERY` | no | Erlang clustering; leave unset for one container. |
| `LLM_API_KEY` | no | Enables the LLM arm and cookbook-photo import. Any OpenAI-compatible provider. |
| `LLM_BASE_URL` | no | Provider base URL (default `https://api.deepseek.com`). |
| `LLM_MODEL` | no | Text model (default `deepseek-chat`). |
| `LLM_VISION_MODEL` | no | Image model (default `deepseek-flash`). |
| `LLM_TIMEOUT_MS` | no | Per-call transport timeout (default `30000`). |
| `LLM_CACHE_TTL_DAYS` | no | LLM cache retention in days (default `14`). |
| `GITHUB_*` / `GOOGLE_*` | no | Optional linked OAuth identities. |
| `USDA_FDC_API_KEY` | no | Barcode fallback after Open Food Facts. |

Existing `DEEPSEEK_*` and `PHOTO_IMPORT_*` names are still read as fallbacks so
older `.env` files keep working; `LLM_*` is the supported set.

### `PUBLIC_URL`

It must be a bare origin:

```
PUBLIC_URL=https://mise.example.com
PUBLIC_URL=http://192.168.1.20:4000
PUBLIC_URL=http://localhost:4000
```

A path, query, fragment or userinfo is rejected at boot. The scheme matters:
`https` marks session cookies `Secure` and sends HSTS; `http` does neither. Mise
does not redirect HTTP→HTTPS; set that at your proxy if you want it.

Passkeys need a secure browser context. `https://…` or `http://localhost` work;
a LAN IP over plain HTTP can sign in with TOTP but cannot register or use a
passkey. This is a WebAuthn platform rule, not a Mise setting.

## Portainer

Build/publish the image first (or set `MISE_IMAGE` to a registry tag), then
import [`deploy/portainer-stack.yml`](../deploy/portainer-stack.yml) as a stack.
Set `PUBLIC_URL`, `SECRET_KEY_BASE`, and any optional provider keys in the
stack's environment. The stack declares one service, a `/data` volume, a
restart policy and the image's health check; it contains no proxy or tunnel
configuration.

To reach it from another machine, set `MISE_BIND=0.0.0.0` (the stack defaults
to `127.0.0.1`) or let your proxy remain the only listener. The stack itself
does not configure any proxy or tunnel.

## Networking

Only one rule matters to Mise: `PUBLIC_URL` must match the origin a browser
uses to reach it. That keeps generated links, WebAuthn and OAuth callbacks
consistent. If you use a reverse proxy:

- forward HTTP to the container's `PORT`;
- forward WebSocket upgrades for `/live` (LiveView reconnects);
- terminate TLS there and decide your own redirect policy. Mise sends
  `Strict-Transport-Security` when `PUBLIC_URL` is `https://`, but it does not
  redirect HTTP to HTTPS;
- preserve the `Host`/`Origin` pair the browser uses (LiveView checks the
  socket origin).

No DNS, certificate, Cloudflare, or tunnel settings exist in this repository.

## Data and backups

Everything durable lives under the `/data` volume:

```
/data/mise.db          SQLite database (WAL)
/data/mise.db-wal      WAL sidecar while running
/data/mise.db-shm
/data/backups/         nightly `mise-<timestamp>.db` snapshots
```

The `maintenance` Oban queue runs a snapshot at **03:00 UTC** every day. Each
snapshot is a `VACUUM INTO` copy (WAL-safe while the app is serving), verified
with `PRAGMA integrity_check`, written with mode `0600`, and pruned by
`BACKUP_RETENTION_DAYS`.

Manual snapshot:

```bash
docker exec mise /app/bin/backup
```

Copy snapshots to another disk or host yourself; the app does not assume a
backup destination beyond `/data`. Treat them exactly like the database: they
contain household data, credentials metadata and planning history.

Restore (offline):

```bash
docker stop mise
docker run --rm -v mise_data:/data \
  -e PUBLIC_URL=https://mise.example.com \
  -e SECRET_KEY_BASE="$(openssl rand -hex 32)" \
  -e DATABASE_PATH=/data/mise.db \
  -e MISE_RESTORE_SOURCE=/data/backups/mise-20261125T030000Z-123.db \
  mise:latest /app/bin/restore
docker start mise
```

`SECRET_KEY_BASE` is required because a release always evaluates the production
runtime config; any 64+ byte random value works for restore (the database is not
encrypted with it). `restore` verifies the snapshot, replaces the database
atomically, removes stale `-wal`/`-shm` sidecars and sets `0600`. Never restore
while the app is running.

## Upgrades

```bash
docker exec mise /app/bin/backup
docker pull your-registry/mise:latest      # or docker build -t mise:latest .
docker compose up -d                        # or docker restart mise
```

Migrations run automatically when the release starts. Back up first; migrations
are forward-only in normal use.

## Operations

- **Health:** `GET /health` runs SQLite's `PRAGMA quick_check` and returns
  `{"status":"ok"}` with 200 when it passes, 503 otherwise. It exposes no
  household data.
- **Logs:** `docker logs -f mise`. The one-time admin setup link is printed to
  the invoking console, not the server log.
- **Admin recovery:** run `/app/bin/create-admin` again for an existing account
  to mint a fresh setup link.
- **Runtime routes:** development-only dashboards are not compiled into a
  production release.

## Troubleshooting

| Symptom | Check |
|---|---|
| Generated links point at the wrong host | `PUBLIC_URL`; it is required in production and must be the browser origin. |
| Login succeeds then immediately signs out over HTTPS | `PUBLIC_URL` scheme; a `http://` value means cookies are not `Secure`, but a proxy that rewrites the origin can still confuse WebAuthn. |
| Passkey registration fails on a LAN | Use `https://` or `http://localhost`, or sign in with TOTP. |
| LiveView disconnects or never connects behind a proxy | WebSocket upgrade for `/live` and the `Origin`/`Host` pair. |
| `/health` is 503 | Database path/volume permissions; `docker logs mise`. |
| Backups are missing | `BACKUP_PATH` exists and is writable by the container user; check `maintenance` queue logs. |

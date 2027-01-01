# Deployment

Mise runs as one Docker container. Everything durable lives in a single `/data` volume: the database and nightly backups. The app speaks plain HTTP on one port; you point whatever you use (a reverse proxy, a tunnel, or your local network) at that port and tell Mise the address users type in `PUBLIC_URL`.

## What you need

- A machine with Docker (or a compatible container runtime) and a persistent volume.
- One free port, usually `4000`.
- A random `SECRET_KEY_BASE`; the command below generates one.
- The exact address users will open, as `PUBLIC_URL` (for example `http://localhost:4000` or `https://mise.example.com`).

## Quick start (Docker)

The minimal path is the tracked [`compose.yaml`](../compose.yaml): edit its
`PUBLIC_URL` and `SECRET_KEY_BASE` values, then run `docker compose up -d`. It
pulls the published `vyynl/mise:latest` image from Docker Hub. For the full
stack with every optional environment setting and Portainer defaults, copy
`.env.example` to `.env`, fill in the two required values, and use
[`deploy/portainer-stack.yml`](../deploy/portainer-stack.yml). The plain Docker
equivalent is below.

```bash
docker pull vyynl/mise:latest
# Or build from a checkout: docker build -t vyynl/mise:latest .

docker run -d --name mise \
  -p 127.0.0.1:4000:4000 \
  -e PUBLIC_URL=http://localhost:4000 \
  -e SECRET_KEY_BASE="$(openssl rand -hex 64)" \
  -e DATABASE_PATH=/data/mise.db \
  -v mise_data:/data \
  vyynl/mise:latest

curl -fsS http://127.0.0.1:4000/health
```

On first start, Mise creates the first administrator from `MISE_ADMIN_EMAIL` and `MISE_ADMIN_NAME` and prints the one-time setup link in the container logs:

```bash
docker logs mise
```

Open that link on the device that will hold the passkey. The link expires after 24 hours. There is no self-registration; add other household members from `/admin/users`. To print a fresh link later, run `/app/bin/create-admin` with `MISE_ADMIN_EMAIL`/`MISE_ADMIN_NAME` in the environment.

## Portainer

1. Use the published `vyynl/mise:latest` image, or build/push your own image and set `MISE_IMAGE` to that tag.
2. In Portainer, create a stack from [`deploy/portainer-stack.yml`](../deploy/portainer-stack.yml). It is the full Compose stack; the minimal [`compose.yaml`](../compose.yaml) is also valid for a quick local run.
3. Fill in `PUBLIC_URL` and `SECRET_KEY_BASE` (and any optional keys you want). Deploy.
4. Open the stack's console and run `/app/bin/create-admin` with `MISE_ADMIN_EMAIL` and `MISE_ADMIN_NAME` set to create the first account.

The stack creates one service, a `/data` volume, a restart policy and a health check. It binds to `127.0.0.1` by default. To reach it from another machine, either set `MISE_BIND=0.0.0.0` or leave the port on loopback and put a proxy in front.

## TrueNAS SCALE

For a TrueNAS SCALE Custom App / Install via YAML deployment:

- Pull `vyynl/mise:latest` (no local build required).
- Create a dataset such as `/mnt/tank/apps/mise` and mount it at `/data`.
- The image runs as `nobody` (`65534:65534`), so make the dataset writable by that user. The TrueNAS `apps` user (`568:568`) is not the container user.
- Remove `build:` from the compose and set `pull_policy: never` only if you are using a locally built image instead of Docker Hub.
- Set `PUBLIC_URL` to the exact LAN or reverse-proxy origin, and set `SECRET_KEY_BASE` to `openssl rand -hex 64` output.
- Use a TrueNAS snapshot/replication job for the dataset, plus the app's nightly backups under `/data/backups`.
- On plain HTTP LAN origins, use email + TOTP sign-in; passkeys require HTTPS (or localhost). Put HTTPS termination and WebSocket forwarding for `/live` in a reverse proxy in front of port `4000`.
- Set `MISE_ADMIN_EMAIL` and `MISE_ADMIN_NAME` in the stack environment. On first start, the setup link is printed in the container logs; open it on the device that will hold the passkey, then register a passkey or enrol TOTP on the Security page. Later restarts leave existing users alone.

## Addresses, passkeys and HTTPS

`PUBLIC_URL` must match the exact address a browser uses, including the scheme. That keeps links, passkeys, OAuth callbacks and cookies consistent. Browsers HSTS-preload `.dev` domains, so a `.dev` origin must be `https://...` even if a reverse proxy also listens on HTTP.

- Passkeys require a secure context: `https://…` or `http://localhost`.
- On a plain-HTTP LAN address, users can sign in with an authenticator app (TOTP) instead.
- If you use a reverse proxy, forward HTTP to the container's `PORT`, allow WebSocket upgrades for `/live`, and terminate TLS there. Mise does not redirect HTTP to HTTPS; set that at your proxy if you want it.
- The app sends `Strict-Transport-Security` when `PUBLIC_URL` is `https://`.

There are no DNS, certificate, tunnel or Cloudflare settings in this repository.

## Configuration

| Variable | Required | What it does |
|---|---|---|
| `PUBLIC_URL` | production | The address users open. Drives links, passkey origin, OAuth callbacks and secure cookies. |
| `SECRET_KEY_BASE` | production | Signs session cookies. Use 64+ random bytes; changing it signs everyone out. |
| `MISE_ADMIN_EMAIL` / `MISE_ADMIN_NAME` | no | First administrator created on first start when no users exist; the setup link is printed in the logs. |
| `DATABASE_PATH` | production | SQLite file path; default `/data/mise.db`. |
| `PORT` | no | HTTP port inside the container; default `4000`. |
| `POOL_SIZE` | no | Database connection pool size; default `5`. |
| `BACKUP_PATH` | no | Snapshot folder; default next to the database in `/data/backups`. |
| `BACKUP_RETENTION_DAYS` | no | Delete nightly snapshots older than this; default `14`. |
| `LLM_API_KEY` | no | Enables AI-assisted chat answers, planner pool/narrative, web recipe discovery and cookbook-photo import. Works with any OpenAI-compatible provider; defaults to DeepSeek. Get a key at https://platform.deepseek.com/api_keys. |
| `LLM_BASE_URL` | no | Provider address; default `https://api.deepseek.com`. |
| `LLM_MODEL` | no | Text model; default `deepseek-chat`. |
| `LLM_VISION_MODEL` | no | Image model; default `deepseek-flash`. |
| `LLM_VISION_API_KEY` | no | Optional vision key override; defaults to `LLM_API_KEY`. |
| `LLM_VISION_BASE_URL` | no | Optional vision provider address; defaults to `LLM_BASE_URL`. |
| `LLM_TIMEOUT_MS` | no | Per-call timeout; default `30000`. |
| `LLM_CACHE_TTL_DAYS` | no | How long model answers are cached; default `14`. |
| `OPEN_FOOD_FACTS_BASE_URL` | no | Open Food Facts base URL; default `https://world.openfoodfacts.org`. Used first for barcode scans with no API key. |
| `USDA_FDC_BASE_URL` | no | USDA FDC base URL; default `https://api.nal.usda.gov`. |
| `USDA_FDC_API_KEY` | no | Optional USDA FoodData Central API key; enables the fallback after Open Food Facts. Skipped when unset. Get a key at https://fdc.nal.usda.gov/api-key-signup. |
| `GITHUB_*` / `GOOGLE_*` | no | Optional linked sign-in identities. |
| `DEMO_MODE` | no | Enables the isolated demo sign-in and demo seed guard (`true` only for disposable demo instances). |

The minimal `.env.example` lists only the required values and the common
optional feature keys. Every override in this table is supported by the full
stack in [`deploy/portainer-stack.yml`](../deploy/portainer-stack.yml); add the
ones you need to `.env`. Do not enable `DEMO_MODE` on a household instance: it
adds the public demo sign-in route and allows the demo seed task to reset data.

Barcode scans try Open Food Facts first with no key configured. If it misses or
is unreachable, USDA FoodData Central is tried only when `USDA_FDC_API_KEY` is
set, then the scan falls back to manual entry. URL and photo recipe imports do
not fetch nutrition from these providers automatically; macros come from the
ingredient catalog or label entry.

### `PUBLIC_URL` examples

It must be a bare origin, with no path, query or fragment:

```
PUBLIC_URL=https://mise.example.com
PUBLIC_URL=http://192.168.1.20:4000
PUBLIC_URL=http://localhost:4000
```

An invalid value is rejected at startup.

## Backups and restore

The app takes a daily snapshot at **03:00 UTC** into `/data/backups/`. Each snapshot is verified before it is kept, has owner-only permissions, and old snapshots are trimmed by `BACKUP_RETENTION_DAYS`.

Take a snapshot by hand:

```bash
docker exec mise /app/bin/backup
```

Copy snapshots to another disk or machine yourself. They contain household data, account metadata and planning history, so treat them like the database.

To restore, stop the app first, then run the restore command against the volume:

```bash
docker stop mise
docker run --rm -v mise_data:/data \
  -e PUBLIC_URL=https://mise.example.com \
  -e SECRET_KEY_BASE="$(openssl rand -hex 64)" \
  -e DATABASE_PATH=/data/mise.db \
  -e MISE_RESTORE_SOURCE=/data/backups/mise-20261125T030000Z-123.db \
  vyynl/mise:latest /app/bin/restore
docker start mise
```

Any 64+ byte random `SECRET_KEY_BASE` works for the restore run; the database itself is not encrypted with it. Never restore while the app is running.

## Upgrades

```bash
docker exec mise /app/bin/backup
docker compose pull && docker compose up -d
# or: docker pull vyynl/mise:latest && docker restart mise
```

Migrations run automatically when the container starts. Back up first; migrations are forward-only in normal use.

On every push to `main`, GitHub Actions publishes `vyynl/mise:latest` and an
immutable `vyynl/mise:sha-<commit>` tag after the quality checks and container
smoke test pass. The publish step needs the repository secrets
`DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN` (a Docker Hub access token with
Read & Write permission). If the step was skipped because the secrets were not
set yet, add them under GitHub → Settings → Secrets and variables → Actions and
re-run the CI workflow (or start it with the Workflow dispatch button).

## Day to day

- **Health check:** `GET /health` returns `{"status":"ok"}` when the database responds, or `503` otherwise.
- **Logs:** `docker logs -f mise`.
- **Forgot your passkey or authenticator:** run `/app/bin/create-admin` again for an existing email to print a fresh one-time setup link.
- **Development tools:** dashboards are only available in development and are not compiled into the release.

## Troubleshooting

| What you see | What to check |
|---|---|
| Links point at the wrong address | `PUBLIC_URL` must be the address in the browser, including scheme and port. |
| Passkey registration fails on a LAN | Use `https://` or `http://localhost`, or sign in with TOTP. |
| Login works, then you are signed out | `PUBLIC_URL` scheme and any proxy that rewrites the host or origin. |
| LiveView keeps reconnecting behind a proxy | Allow WebSocket upgrades for `/live` and preserve the browser's `Host`/`Origin`. |
| `/health` returns 503 | The database path and `/data` volume permissions; then `docker logs mise`. |
| Backups are missing | `BACKUP_PATH` exists and is writable by the container user; check the `maintenance` queue in the logs. |

### Decision model (`DECISION_MODEL_*`)

Configured like the main LLM connection so any compatible Decisions API endpoint
can be selected. Defaults are OpenRouter and the stable Perplexity Decider v1.2
(v1.3 is currently on a short-term promo). For Flash use
`~perplexity/pplx-decider-flash-latest` or pin a Flash version.

| Variable | Default | Notes |
|---|---|---|
| `DECISION_MODEL_API_KEY` | unset | Enables the decision model for chat intent and recipe tagging. |
| `DECISION_MODEL_BASE_URL` | `https://openrouter.ai/api/v1` | Base URL; `/decisions` is appended unless the URL already ends with it. |
| `DECISION_MODEL_MODEL` | `perplexity/pplx-decider-v1.2` | Stable default. Use `~perplexity/pplx-decider-flash-latest` for Flash or `~perplexity/pplx-decider-latest` for the normal latest alias. |
| `DECISION_MODEL_TIMEOUT_MS` | `30000` | Request timeout; a timeout falls back to the rule classifier. |

Without a key, chat intent and recipe tagging use the deterministic rule and
tagger fallbacks. Run `mix mise.decider.eval` against real chat messages and
recipes before switching models.

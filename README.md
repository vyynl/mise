# Mise

> *mise en place*: "everything in its place."

Mise is a self-hosted recipe, pantry, and shopping-list app for a small household. It plans the week around how you cook, minimizes wasted perishables, and turns the approved plan into a shopping list your household can edit together, online or offline.

It runs on your own machine in one Docker container. Recipes, plans and the shopping list live in one SQLite file on your volume.

**Status.** MVP complete: authentication, ingredients, recipes and import, weekly planning with a waste gate, shared offline shopping list, chat, and the deployment set.

## Screenshots

| Recipes | Weekly plan |
|---|---|
| ![Recipe list](docs/screenshots/recipes.png) | ![Weekly plan](docs/screenshots/plan.png) |
| **Chat** | **Shopping list on a phone** |
| ![Chat with a scaled recipe card](docs/screenshots/chat.png) | ![Mobile shopping list](docs/screenshots/shopping-mobile.png) |

## Run it

You need Docker. The full guide, including Portainer, backups, restores and upgrades, is in [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md).

```bash
docker build -t mise .

docker run -d --name mise \
  -p 127.0.0.1:4000:4000 \
  -v mise_data:/data \
  -e PUBLIC_URL=http://localhost:4000 \
  -e SECRET_KEY_BASE="$(openssl rand -hex 32)" \
  mise

docker exec -e MISE_ADMIN_EMAIL=you@example.com \
  -e MISE_ADMIN_NAME="Your Name" mise /app/bin/create-admin
```

Open the printed one-time link on the device that will hold the passkey. That is the only account setup step; extra household members are added from `/admin/users`.

`PUBLIC_URL` is the address a browser uses to reach Mise. Set it to that exact origin; passkeys need `https://` or `http://localhost`. The app does not configure TLS, DNS, tunnels or reverse proxies. Prefer a web UI? Import [`deploy/portainer-stack.yml`](deploy/portainer-stack.yml) in Portainer. For local development, see [`CONTRIBUTING.md`](CONTRIBUTING.md).

## What it does

- **Recipes without retyping.** Import from a public URL or one or more cookbook photos from your camera, photo library, or computer. Pages with several recipes are split into a chooser so you can review and import one or more as separate recipes, then share any recipe as a read-only public page. Organize recipes into public or private cookbooks with chapters and notes.
- **A week that wastes less.** The planner weighs who cooks, their time and their preferences, then blocks approval until leftover perishables in the waste panel are resolved. Editing a plan clears approval and refreshes the shopping list.
- **One shared shopping list.** Two people can edit it live, and a Master checklist keeps every ingredient ever logged with editable default quantities for quick reuse. On a phone it installs as an app and keeps working offline, replaying queued changes safely when the connection returns.
- **Chat that confirms.** Ask in plain language. The model proposes; typed validators commit; every change comes back as a card. No model writes to the database.
- **Nutrition stays hidden unless you opt in.** Users who have not turned it on never see calories, macros, targets or judgmental food language anywhere, including chat. Every model output is filtered.

## How it fits together

```mermaid
flowchart LR
  You["Household browser or phone"] --> App["Mise app (Phoenix LiveView)"]
  App --> DB[("SQLite file on /data")]
  App -. optional .-> LLM["Your LLM provider"]
  App -. optional .-> Food["Open Food Facts / USDA"]
```

One container serves the app and stores everything in `/data`. Optional integrations (LLM chat and photo import, barcode lookups, OAuth) stay off until configured.

## Learn more

- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md): how the parts fit and where to find them.
- [`docs/DATA_MODEL.md`](docs/DATA_MODEL.md): tables and invariants.
- [`docs/API.md`](docs/API.md): public recipe pages and auth boundaries.
- [`docs/PLANNER.md`](docs/PLANNER.md): how the week is chosen and the waste gate works.
- [`docs/NUTRITION_SAFETY.md`](docs/NUTRITION_SAFETY.md): how the nutrition boundary is enforced and tested.
- [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md): Docker, Portainer, configuration, backups and restore.
- [`docs/ADRs/`](docs/ADRs/): design decisions and trade-offs.
- [`CONTRIBUTING.md`](CONTRIBUTING.md) and [`SECURITY.md`](SECURITY.md): development setup, release checks and security policy.
- [`mise-spec.md`](mise-spec.md): the full product specification.

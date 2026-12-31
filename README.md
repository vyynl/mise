# Mise

> *mise en place*: "everything in its place."

Mise is a self-hosted recipe, cookbook, pantry-lite, and shopping-list app for a
small household. It plans the week around how you actually cook, minimizes wasted
perishables, and turns the approved plan into a shopping list your household can
edit together, online or offline.

It runs on your own machine in one Docker container. Recipes, cookbooks, plans
and the shopping list live in one SQLite file on your volume.

**Status.** The MVP in [`mise-spec.md`](mise-spec.md) §7 is complete: passkeys and
TOTP auth, recipe and cookbook management, import from URLs and cookbook photos,
weekly planning with a waste gate, ratings and cook mode, a shared offline
shopping list, chat, and the deployment set. The verification gate covers the
Elixir suite (762 tests), Credo, formatting, assets and documentation links.

## Showcase

| Home: macro bars and today's meals | Recipe catalog |
|---|---|
| ![Home dashboard with macro progress bars and today's meals](docs/screenshots/home.webp) | ![Recipe catalog grid with photos](docs/screenshots/recipes.webp) |
| **Cookbooks with covers, authors and nested contents** | **Planner waste gate** |
| ![Cookbook page with cover, introduction, author and contents](docs/screenshots/cookbook.webp) | ![Planner waste panel blocking approval](docs/screenshots/plan-waste.webp) |

| Planner: resolve waste and approve | Offline shopping outbox |
|---|---|
| ![Planner waste rows accepted, plan approved, shopping list filled](docs/media/planner-waste-gate.gif) | ![Mobile shopping list queued offline and synced on reconnect](docs/media/offline-shopping.gif) |
| **Live Markdown editor with tables and lists** | **Theme wave** |
| ![Markdown block editor switching to raw Markdown, list and editable table](docs/media/markdown-editor.gif) | ![Light to dark View Transitions theme wave](docs/media/theme-wave.gif) |

The full set, including mobile, dark mode, ratings, the cookbook editor and the
public recipe page, is in [`docs/GALLERY.md`](docs/GALLERY.md).

## Live preview

[Open Mise in GitHub Codespaces](https://codespaces.new/vyynl/mise)

The development container starts Mise with a seeded demo household. Open the
forwarded port 4000 and click **Explore demo** on the sign-in page. To share the
preview with other people, set port 4000 to public in the Codespaces Ports panel
(or run `gh codespace ports visibility 4000:public -c <codespace>`). The demo
workspace sleeps after inactivity and resets its demo database when it restarts.

## Run it

You need Docker. The prebuilt image is published on Docker Hub as
[`vyynl/mise:latest`](https://hub.docker.com/r/vyynl/mise). This minimal
`compose.yaml` is all you need to start Mise on your machine. Generate a random
`SECRET_KEY_BASE` from the shell with `openssl rand -hex 64` (or
`head -c 64 /dev/urandom | base64`), and change `PUBLIC_URL` to the exact origin
users open:

```yaml
services:
  mise:
    image: vyynl/mise:latest
    restart: unless-stopped
    ports:
      - "127.0.0.1:4000:4000"
    environment:
      PUBLIC_URL: http://localhost:4000
      SECRET_KEY_BASE: replace-with-output-of-openssl-rand-hex-64
      # First administrator created on first start when the database has no users.
      MISE_ADMIN_EMAIL: ${MISE_ADMIN_EMAIL:-admin@example.com}
      MISE_ADMIN_NAME: ${MISE_ADMIN_NAME:-Administrator}
      # Optional AI features. Get a key at https://platform.deepseek.com/api_keys
      LLM_API_KEY: ${LLM_API_KEY:-}
      LLM_BASE_URL: ${LLM_BASE_URL:-https://api.deepseek.com}
      LLM_MODEL: ${LLM_MODEL:-deepseek-chat}
      LLM_VISION_MODEL: ${LLM_VISION_MODEL:-deepseek-flash}
      # Optional USDA FDC fallback after Open Food Facts (which needs no key).
      # Get a USDA key at https://fdc.nal.usda.gov/api-key-signup
      USDA_FDC_API_KEY: ${USDA_FDC_API_KEY:-}
      USDA_FDC_BASE_URL: ${USDA_FDC_BASE_URL:-https://api.nal.usda.gov}
      OPEN_FOOD_FACTS_BASE_URL: ${OPEN_FOOD_FACTS_BASE_URL:-https://world.openfoodfacts.org}
    volumes:
      - mise_data:/data

volumes:
  mise_data:
```

Save it over the tracked [`compose.yaml`](compose.yaml) (or edit that file's two
values directly), then start Mise:

```bash
docker compose up -d
```

### First sign-in

Mise has no self-registration and no default password. On the first start, it
creates the first administrator from `MISE_ADMIN_EMAIL` and `MISE_ADMIN_NAME`
and prints a single-use setup link in the container logs:

```bash
docker compose logs mise
```

Open that `/setup/<token>` link on the device that will hold the passkey. It
signs you in once and lands on Settings, Security, where you register a passkey
and/or enrol TOTP. The link expires after 24 hours. After setup, sign in at
`/login` with a passkey or email plus an authenticator code; extra household
members are added from `/admin/users`. On a plain HTTP origin, passkeys are
unavailable, so enrol TOTP and sign in with email plus code.

### Enable the AI integration (optional)

Mise works without an AI key, but one key unlocks model-assisted chat answers,
the planner pool and narrative, web recipe discovery, and cookbook-photo import.
The default provider is DeepSeek's OpenAI-compatible API
(`https://api.deepseek.com`), and the same key covers both text (`deepseek-chat`)
and image (`deepseek-flash`) calls. Get a key at
https://platform.deepseek.com/api_keys. Open Food Facts barcode lookup needs no
key; the optional USDA FDC fallback uses a free key from
https://fdc.nal.usda.gov/api-key-signup.

Put the key in a `.env` file next to `compose.yaml` (Compose reads it for the
`LLM_API_KEY` line) or edit that line directly, then restart:

```dotenv
LLM_API_KEY=sk-your-key
```

```bash
docker compose up -d
```

Without a key, URL import, manual entry, rule-based chat, deterministic planning
with catalog-only candidates, shopping, ratings, cookbooks and the public pages
all still work. Model output is schema-validated, never writes directly, and
passes through `Mise.Nutrition.filter/2`. Provider and model overrides
(`LLM_BASE_URL`, `LLM_MODEL`, `LLM_VISION_*`, timeouts and cache TTL) are listed
in [`docs/DEPLOYMENT.md#configuration`](docs/DEPLOYMENT.md#configuration).

In the Codespaces demo, add `LLM_API_KEY` as a Codespaces secret if you want the
preview to use AI; leave it unset on a shared public demo or use a dedicated
low-budget key. The demo start script keeps the key unset by default.

`PUBLIC_URL` is the address a browser uses to reach Mise; passkeys need
`https://` or `http://localhost`. The app does not configure TLS, DNS, tunnels
or reverse proxies. The full stack, including every optional environment setting
and Portainer defaults, is in
[`deploy/portainer-stack.yml`](deploy/portainer-stack.yml). For backups, restores,
upgrades and every env variable, see [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md).
For local development, see [`CONTRIBUTING.md`](CONTRIBUTING.md).

## What it does

- **Recipes without retyping.** Import from a public URL or up to five cookbook
  photos from a camera, photo library or computer. Pages with several recipes
  open a chooser so you can review and import more than one as separate recipes.
  Edit with a live Markdown block editor: formatted blocks when unfocused,
  formatting toolbar and raw Markdown when focused, list continuation and
  increment, and editable pipe tables. Every recipe has a read-only public page
  with schema.org JSON-LD.
- **Cookbooks that feel like books.** Public or private collections with optional
  authors, cover images, Markdown introductions, ordered chapters (including
  text-only notes), a nested table of contents with recipe anchors, per-chapter
  add-recipe drawers and drag reordering. Publishing a cookbook publishes its
  member recipes; private cookbooks stay household-only.
- **Ratings and cook mode.** Rate a recipe in half stars with an optional
  comment, set the **Eaten on** date, and browse or remove ratings in the **All
  ratings** drawer. The focused cook page pairs step checklists and timers with
  the same rating controls. Good ratings shorten the planner's repeat window;
  your filtered comments can inform chat and preference drafts.
- **A week that wastes less.** The planner weighs who cooks, skill, weekday
  active-minute budgets, availability, meal tags, variety and assumed meals.
  The deterministic solver then minimizes perishable waste first. Approval is
  blocked until leftover perishables and batch surplus in the waste panel are
  fixed or explicitly acknowledged. Editing a plan clears approval and refreshes
  the derived shopping list.
- **One shared shopping list that works offline.** Two people can edit it live.
  The Master List keeps every ingredient ever logged with editable default
  quantities. On a phone it installs as a PWA; while offline, checks, additions
  and edits queue in IndexedDB and replay idempotently through a typed LiveView
  boundary when the connection returns. **Clear bought** tidies the active list.
- **Chat that confirms.** Ask in plain language. Deterministic rules handle the
  common cases; the model proposes actions and prose, typed validators and
  handlers commit, and every write comes back as a card. No model writes to the
  database, and plan approval still goes through the waste gate.
- **Nutrition stays hidden unless you opt in.** Users who have not enabled
  nutrition never see calories, macros, targets or judgmental food language
  anywhere, including chat. Goals and assumed meals still guide planning
  silently, and every model output passes through `Mise.Nutrition.filter/2`.

## How it fits together

```mermaid
flowchart LR
  You["Household browser or phone"] --> App["Mise app (Phoenix LiveView)"]
  App --> DB[("SQLite file on /data")]
  App -. optional .-> LLM["Your LLM provider"]
  App -. barcode lookup .-> Food["Open Food Facts (default) / USDA (optional key)"]
```

One container serves the app and stores everything in `/data`. Barcode lookup
queries Open Food Facts out of the box with no key, with manual entry as the
fallback. Optional integrations (LLM chat and photo import, the USDA FDC
fallback, OAuth) stay off until configured.

## Scope and limits

Mise is built for one trusted household on one node, not as a multi-tenant
service. TLS, DNS, tunnels and reverse proxies belong to the operator. Public
`/r/:slug`, `/browse` and cookbook pages are read-only; there is no public write
API and no self-registration. Offline support covers an already-open shopping list
rather than caching authenticated HTML. Deferred work (push notifications,
smart scales, CRDT sync, multi-household sharing, an MIP solver) is recorded in
[`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md#known-limitations--follow-ups) and
[`mise-spec.md`](mise-spec.md) §7.

## Learn more

- [`docs/GALLERY.md`](docs/GALLERY.md): the full screenshot and GIF gallery.
- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md): how the parts fit and where to find them.
- [`docs/DATA_MODEL.md`](docs/DATA_MODEL.md): tables and invariants.
- [`docs/API.md`](docs/API.md): public recipe pages, routes and auth boundaries.
- [`docs/PLANNER.md`](docs/PLANNER.md): how the week is chosen and the waste gate works.
- [`docs/NUTRITION_SAFETY.md`](docs/NUTRITION_SAFETY.md): how the nutrition boundary is enforced and tested.
- [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md): Docker, Portainer, configuration, backups and restore.
- [`docs/ADRs/`](docs/ADRs/): design decisions and trade-offs.
- [`CONTRIBUTING.md`](CONTRIBUTING.md) and [`SECURITY.md`](SECURITY.md): development setup, release checks and security policy.
- [`mise-spec.md`](mise-spec.md): the full product specification.

## Food-first upgrades

- Imports decode HTML entities, accept decimal quantities (`.5c sugar`), and
  assign import purchase defaults (count first, spice volume, grams otherwise).
- Recipes carry editable cuisine, main protein, dish type, meal, skill and time
  tags; manual edits win over model suggestions. Existing lunch defaults are
  reviewed in bulk at `/recipes/meal-tags`.
- Pending imported ingredients can prefill nutrition from USDA FoodData Central
  by name while staying marked needs review; missing nutrition displays as
  unknown, never zero.
- The planner uses goal ranges with strictness, multi-dish slots (main, sides,
  sauces), reusable `pairing`/`served_with` links (with `substitute` as swaps),
  component sub-recipes in the shopping list, frying-oil absorption, non-penalizing
  fiber/vegetable bonuses, and waste tie bands. Freezer portions live at
  `/freezer` and are deducted on approval and returned on revocation.
- Chat can draft recipes from a description, handle open-ended requests,
  Discover Weekly is on the dashboard, and cookbooks can be generated from tags.
- The decision-model connection uses Perplexity Decider through OpenRouter's
  Decisions API-compatible endpoint configured through `DECISION_MODEL_*`
  variables (`DECISION_MODEL_API_KEY`, `DECISION_MODEL_BASE_URL`,
  `DECISION_MODEL_MODEL`, `DECISION_MODEL_TIMEOUT_MS`); defaults are OpenRouter
  + stable Perplexity Decider v1.2, with deterministic rule/tag fallbacks. Use
  `DECISION_MODEL_MODEL=~perplexity/pplx-decider-flash-latest` for Flash. Run
  `mix mise.decider.eval` (optionally with `--model <slug>`) before switching
  models.

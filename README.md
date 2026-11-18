# Mise

> *mise en place* — "everything in its place."

Mise is a self-hosted recipe, pantry, and shopping-list manager for a small household. It treats meal planning as a craft: the week's plan is selected by a deterministic solver that minimizes perishable waste, then rolled into a shopping list that two people can edit live — online or offline.

It is also a portfolio artifact: typed action boundaries, deterministic optimization under real constraints, a probabilistic front end with guarded writes, and an offline-first mobile experience.

**Status.** Foundation. The Phoenix application, SQLite persistence, Oban job runtime, Docker release, and CI scaffolding are in place. Domain subsystems are being built; see [`mise-spec.md`](mise-spec.md) for the full design and phase plan.

## Stack

| Layer | Choice |
|---|---|
| Application | Elixir 1.20 / Phoenix 1.8 / LiveView 1.2 |
| Persistence | Ecto + SQLite3 (WAL mode) |
| Background jobs | Oban 2.24 (`Oban.Engines.Lite`) |
| HTTP client | Req |
| Scraping | Floki |
| Deployment | Single Docker image, persistent `/data` volume |

## Quickstart

```bash
mix setup
mix phx.server
```

Visit [`localhost:4000`](http://localhost:4000).

`mix setup` installs dependencies, creates and migrates the SQLite database, and builds assets. Tests run with `mix test`; CI also enforces formatting, warnings-as-errors, Credo, and secret scanning.

### Docker

```bash
docker build -t mise .

docker run --rm -p 4000:4000 \
  -e SECRET_KEY_BASE="$(mix phx.gen.secret)" \
  -e PHX_HOST=localhost \
  -v mise_data:/data \
  mise
```

## Design at a glance

- **Typed writes, probabilistic reads.** LLMs propose typed actions; deterministic validators commit. No model writes directly to the database.
- **Waste is a bug.** The planner minimizes leftover perishable partials and blocks approval until a waste panel is resolved.
- **No surprise nutrition.** Users who have not opted in never see calories, macros, or nutrition commentary — in UI or chat.
- **Optimistic UI.** Every interaction paints immediately; the server reconciles asynchronously.
- **Offline-first shopping.** An IndexedDB outbox with client-generated IDs replays idempotently on reconnect.

The full specification — domain model, planner pipeline, router contracts, subsystem ownership, documentation standards, and repository hygiene policy — lives in [`mise-spec.md`](mise-spec.md).

## Repository layout

```
lib/mise/          domain contexts (Accounts, Recipes, ShoppingList, ...)
lib/mise_web/      Phoenix endpoint, router, LiveViews, components
priv/repo/         Ecto migrations and seeds
assets/            esbuild + Tailwind sources
rel/               release overlays (server, migrate)
config/            compile-time and runtime configuration
```

# Mise

> *mise en place* — "everything in its place."

Mise is a self-hosted recipe, pantry, and shopping-list manager for a small household. It treats meal planning as a craft: the week's plan is selected by a deterministic solver that minimizes perishable waste, then rolled into a shopping list that two people can edit live — online or offline.

It is also a portfolio artifact: typed action boundaries, deterministic optimization under real constraints, a probabilistic front end with guarded writes, and an offline-first mobile experience.

**Status.** Authentication, ingredients, recipes, planning profiles, household
week plans, the meal planner (pool, deterministic solver, waste audit, approval
gate, narrative), the planner UI with persisted approval, the shopping list, the
nutrition-safety filter, the LLM boundary, the router/action pipeline with its
production typed handlers, the chat surface, and the installable PWA with an
offline shopping outbox are implemented. Deployment hardening is next (see
[`mise-spec.md`](mise-spec.md) §7 for the phase plan and
[`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) for what exists today).

## Stack

| Layer | Choice |
|---|---|
| Application | Elixir 1.20 / Phoenix 1.8 / LiveView 1.2 |
| Persistence | Ecto + SQLite3 (WAL mode) |
| Passkeys / TOTP | `wax_` (WebAuthn) + `nimble_totp` |
| OAuth | `assent` (GitHub, Google) |
| Background jobs | Oban 2.24 (`Oban.Engines.Lite`) |
| Offline | Service worker (static shell only) + IndexedDB outbox |
| HTTP client | Req |
| Scraping | Floki |
| Deployment | Single Docker image, persistent `/data` volume |

Auth is plain Ecto, not Ash or Pow; the reasoning and dependency evidence are
in [`docs/ADRs/0001-auth-stack.md`](docs/ADRs/0001-auth-stack.md).

## Quickstart

```bash
MISE_ADMIN_EMAIL=you@example.com MISE_ADMIN_NAME="Your Name" mix setup
mix phx.server
```

`mix setup` installs dependencies, creates and migrates the SQLite database,
seeds purchase-unit defaults, and prints a **single-use setup link** for the
first administrator. Open it at
[`localhost:4000`](http://localhost:4000): it signs you in for onboarding, where
you register a passkey (and optionally an authenticator app).

There is no self-registration. Additional users are provisioned from
`/admin/users`; each gets their own one-time setup link.

```bash
mix mise.admin --email you@example.com --name "Your Name"
```

re-issues a setup link for an existing administrator.

Tests run with `mix test`; CI also enforces formatting, warnings-as-errors,
Credo, and secret scanning.

### Docker

```bash
docker build -t mise .

docker run --rm -p 4000:4000 \
  -e SECRET_KEY_BASE="$(mix phx.gen.secret)" \
  -e PHX_HOST=localhost \
  -e WEBAUTHN_ORIGIN=http://localhost:4000 \
  -v mise_data:/data \
  mise
```

WebAuthn binds credentials to `WEBAUTHN_ORIGIN` (default
`https://$PHX_HOST`); a mismatch makes every passkey ceremony fail.

## Design at a glance

- **Typed writes, probabilistic reads.** LLMs propose typed actions through
  `Mise.Llm.propose/2`; changeset validators and injected handlers commit. No
  model writes directly to the database, and no context builds its own provider
  call.
- **Chat that confirms, not surprises.** One catch-all box routes to typed
  handlers. A proposed plan is a preview held server-side; applying it is an
  explicit action, and approval still passes the planner's waste gate. Every
  turn re-authorizes, every commit returns a typed card, and intents without a
  handler clarify instead of guessing.
- **Waste is a bug.** The planner minimizes leftover perishable partials and blocks approval until a waste panel is resolved. Any plan edit revokes approval and refreshes the derived shopping list.
- **No surprise nutrition.** Users who have not opted in never see calories, macros, targets, or nutrition commentary. Goals are opt-in and applied silently, so hiding nutrition never degrades a plan. Every model output and stored statement passes through `Nutrition.filter/2`; the partner-facing golden-path suite is the ship gate.
- **A shopping list that follows the plan.** Approval generates the selected recipes' core ingredients in whole purchase units; unapproval removes the unchecked ones. Rolling and manual items are never touched.
- **Optimistic UI.** Online, checkbox state changes in the socket before the write, is a compare-and-set on the stored state, and restores the previous view when a co-editor won the race. Offline, a hook paints the checkbox immediately and queues an explicit operation.
- **Offline-first shopping.** The PWA installs from a manifest and service worker that cache only the static shell. Offline adds, checks, category moves and deletes queue in IndexedDB with client UUIDs, replay in order through one re-authorized context boundary on reconnect, and converge without duplicates. Signed-in HTML is never cached, and sign-out clears the cache and the queue.

The full specification — domain model, planner pipeline, router contracts, subsystem ownership, documentation standards, and repository hygiene policy — lives in [`mise-spec.md`](mise-spec.md).

## Repository layout

```
lib/mise/          domain contexts (Accounts, Ingredients, Recipes, Planning, WeekPlans, Planner, ShoppingList, Llm, Router, Nutrition)
lib/mise_web/      Phoenix endpoint, router, LiveViews, components
priv/repo/         Ecto migrations and seeds
assets/            esbuild + Tailwind sources
rel/               release overlays (server, migrate)
config/            compile-time and runtime configuration
docs/              ARCHITECTURE, DATA_MODEL, API, NUTRITION_SAFETY, PLANNER, ADRs
```

- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) — context map and data flow.
- [`docs/DATA_MODEL.md`](docs/DATA_MODEL.md) — tables and invariants.
- [`docs/API.md`](docs/API.md) — public JSON-LD contract and auth boundaries.
- [`docs/NUTRITION_SAFETY.md`](docs/NUTRITION_SAFETY.md) — enforcement layers and the golden-path suite.
- [`docs/PLANNER.md`](docs/PLANNER.md) — pool, solver, portion/batch math, waste gate, narrative.
- [`docs/ADRs/`](docs/ADRs/) — design decisions: auth stack, planning profiles,
  LLM boundary, nutrition safety, router/actions, meal planner, planner
  approval, shopping list, chat surface, offline replay.

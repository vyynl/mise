# API and public surface

Mise's public surface is read-only and unauthenticated by design. Everything
else requires a session. There is no token API and no write endpoint for
unauthenticated clients. See [`DEPLOYMENT.md`](DEPLOYMENT.md) for how the
container is exposed.

## Health: `GET /health`

Unauthenticated probe for the container and orchestrator. It runs a cheap
database read (`SELECT 1`) and returns no household data:

```json
{"status": "ok"}
```

`200` when the database is reachable; `503` with `{"status":"unavailable"}`
otherwise. Responses are `Cache-Control: no-store`. The Docker image and the
Portainer stack use this endpoint.

## Public home and recipes: `GET /`, `GET /recipes`

Unauthenticated visitors get a read-only public home with a recipe spotlight at
`/` and a published-only recipe catalog at `/recipes`. Signed-in visitors get
the household dashboard and full recipe catalog at the same paths. Public
responses never include unpublished recipes or household data.

## Public cookbooks: `GET /cookbooks`, `GET /cookbooks/:slug`

`/cookbooks` lists cookbooks marked public. `/cookbooks/:slug` shows one public
cookbook with its optional cover, author byline, Markdown introduction, nested
contents list, ordered chapters and chapter notes, and recipe grid/list view.
Anonymous access is read-only; signed-in visitors keep the household cookbook
catalog and editor links.

## Public recipe page: `GET /r/:slug`

Returns HTML containing schema.org `Recipe` JSON-LD plus the shared cook
interface: compact clickable steps, progress, ingredients, and a kitchen timer.
Every recipe has a URL, whether or not it is listed in the public catalog.

**Access:** unauthenticated, GET only. Rate limited to 120 requests/minute per
client by socket peer address. Forwarded headers are not trusted. Step and timer
events only update session-local LiveView state and never write database rows.
Non-GET requests to this URL return 404; no cookie or header changes that.

### JSON-LD contract

```json
{
  "@context": "https://schema.org",
  "@type": "Recipe",
  "name": "Chicken Tikka Masala",
  "recipeIngredient": [
    "500 g chicken breast",
    "1 cup yogurt",
    "Cabbage Slaw"
  ],
  "recipeInstructions": [
    { "@type": "HowToStep", "text": "Marinate the chicken." },
    { "@type": "HowToStep", "text": "Cook until tender." }
  ],
  "recipeYield": "4 servings",
  "totalTime": "PT45M",
  "prepTime": "PT15M",
  "cookTime": "PT30M",
  "image": "https://example.com/tikka.jpg",
  "author": { "@type": "Person", "name": "Chef Ada" },
  "cuisine": "Indian",
  "url": "https://mise.example.com/r/chicken-tikka-masala"
}
```

| Field | Source | Notes |
|---|---|---|
| `name` | `recipes.title` | Always present. |
| `recipeIngredient` | core `recipe_ingredients.raw_text` + `component_of` child **titles** | `pairing` / `served_with` / `substitute` links are **excluded**, so an importer sees only the core dish. |
| `recipeInstructions` | `recipes.instructions` split on blank lines | List of `HowToStep`. Empty list when no instructions. |
| `recipeYield` | `"%{servings} servings"` | Omitted only if servings is invalid (cannot happen through validated writes). |
| `prepTime` / `cookTime` | minutes → ISO 8601 duration | Omitted when unknown. |
| `totalTime` | prep + cook | Omitted when both are unknown. |
| `image` | `image_url` | Omitted when absent. |
| `author` | `chef_or_origin` | Omitted when absent. |
| `cuisine` | `cuisine` | Omitted when absent. |
| `url` | canonical `/r/:slug` | Built from the endpoint URL. |

`</script>` sequences inside user content are escaped before embedding, so
recipe titles and instructions cannot break out of the JSON-LD block.

### Built With Science acceptance

Paste a deployed `/r/:slug` URL into Built With Science's recipe importer. The
core ingredient list and instructions should populate; paired sides should not
appear. This is a manual acceptance check (schema.org has no offline linter
that BWS trusts), documented in the spec as a release gate.

## Public browse: `GET /browse`

Unauthenticated, GET only, rate limited like `/r/:slug`.

| Query param | Behaviour |
|---|---|
| `q` | Case-insensitive substring match on recipe title. |
| `cuisine` | Exact, case-insensitive cuisine match. |
| `role` | One of `entree`, `side`, `snack`, `breakfast`, `dessert`, `sauce`, `bread`, `drink`, `component`. |

Only recipes with `public: true` are listed. Unknown filters are ignored.

## Planner and approval (internal, no HTTP API)

There is no planner HTTP endpoint. The in-app boundary is `Mise.Planner`:

- `Planner.propose/2` builds a candidate pool and a deterministic selection;
  the pool is internal data and is never returned to a renderer.
- `Planner.apply/3` writes the selection through the week-plan boundary. It is
  plan-scoped and actor-bearing.
- `Planner.audit/1` returns waste rows; `Planner.acknowledge_waste/4` accepts a
  currently blocking row with a non-empty reason.
- `Planner.approve/2` refuses unless `WeekPlans.readiness_blockers/1` and
  `Planner.approval_blockers/1` are both empty, then persists
  `week_plans.approved_at`/`approved_by_id`. `Planner.unapprove/2` clears it.
  Any slot write, an edit, a planner apply, or newly generated slots, revokes
  approval automatically.
- `Planner.Narrative.render/2` is the only rendered model output; it requires
  `show_nutrition:` and passes through `Mise.Nutrition.filter/2`.

The user-facing surface is `/plans/:week_start` (authenticated, LiveView). The
same functions back the chat handlers: `plan.propose` previews and
`plan.approve` calls `Planner.approve/2`, so approval cannot be granted from chat
without the two gates.

## Shopping list (internal, no HTTP API)

`Mise.ShoppingList` owns the list. The authenticated surface is `/shopping`
(LiveView): add a manual item, check/uncheck, move category, delete, filter by
to-buy/bought/all, and receive live updates over PubSub.

- `ShoppingList.sync_for_plan/1` is called after approval, unapproval, any slot
  edit, and when opening a week that generates new slots. An approved plan
  contributes every planned recipe's core ingredients (pairings excluded) in
  whole purchase units; an unapproved plan removes unchecked plan-generated
  items and keeps checked ones.
- Plan-generated items are tagged `plan_generated`; manual, rolling and chat
  items coexist in the same list and are never touched by reconciliation.
- Item writes require a signed-in household member and re-authorize on every
  LiveView event. A checkbox write is a compare-and-set; a concurrent change
  returns `:stale` and the client state is reverted/reloaded.
- Every item has a client-generatable UUID. Offline writes replay through
  `ShoppingList.replay_operation/2` / `replay_batch/2` over the LiveView socket;
  there is still no HTTP write endpoint. See *Offline replay* below.

## Offline replay (internal, LiveView transport)

There is no JSON write API. The PWA outbox posts an ordered batch of operations
to the authenticated LiveView event `replay_outbox`; the handler re-authorizes
and calls the context's typed replay boundary. Nothing in a controller or
LiveView writes around it.

```elixir
%{
  op: "add" | "check" | "update" | "delete",
  uuid: "client-generated shopping item UUID",
  fields: %{"name" => "oat milk", "quantity" => "2", "unit" => "carton"},
  client_ts: "2026-11-25T10:00:00.000Z"   # advisory ISO-8601
}
```

| Op | Fields | Rule |
|---|---|---|
| `add` | `name` (required), `quantity`, `unit`, `category`, `notes`, `display_order` | Idempotent by UUID; an existing row is unchanged |
| `check` | `checked` (required boolean) | Explicit state, last-write-wins per field; never a toggle |
| `update` | at least one of the `add` fields | Last-write-wins for each supplied field |
| `delete` | none | Manual/rolling rows only |

- `source`, `week_plan_id`, `key`, `checked_by_id` and the integer id are never
  accepted from the client.
- A missing UUID returns `superseded` for `check`/`update`/`delete`: a row
  removed by reconciliation is settled, not an error.
- Plan-generated rows accept `check` only; `delete` and `update` are rejected.
- A batch applies up to 100 operations in order and broadcasts once. The reply
  contains per-op `status` (`applied`, `unchanged`, `superseded`, `rejected`,
  `forbidden`) and `reason`.
- Every call re-authorizes; a revoked session writes nothing.

## PWA shell (static, unauthenticated)

| Path | Purpose |
|---|---|
| `GET /manifest.webmanifest` | Installable app metadata and icons |
| `GET /sw.js` | Service worker; caches static shell only |
| `GET /offline.html` | Data-free offline fallback |
| `GET /images/icon-*.png` | Launcher icons (192, 512, maskable, Apple touch) |

The worker never caches authenticated HTML, plan pages, chat or the shopping
list. Navigations are network-only and fall back to `offline.html`. Sign-out
clears Cache Storage and the user's IndexedDB outbox. No new write endpoint is
introduced by the PWA.

## Chat surface: `GET /chat`

Authenticated LiveView. There is no chat HTTP/JSON endpoint and no public chat
route; `/r/:slug` and `/browse` remain read-only and carry no write endpoint.

One text box routes a turn through `Mise.Router.handle/2`:
`{:commit, action}` (a typed handler wrote something), `{:reply, text}` (filtered
prose), `{:clarify, reason}` (needs more detail, or blocked) or
`{:reject, reason}` (not allowed). Every turn re-authorizes the signed-in user
against the database; every write also re-reads the live row.

| Intent | Handler behaviour |
|---|---|
| `recipe.discover` | Local search by default over titles, cuisines, and raw ingredient text. When the message says "online", "web" or "internet", it asks the model for up to three recipe URLs, validates them as public http(s) links, and links each to the import review. Read-only: nothing is fetched or saved from chat. |
| `recipe.adapt` | Scales a recipe's ingredient amounts to a requested serving count. Read-only: returns a card and writes nothing. |
| `recipe.import_url` | Validates the URL and returns a link into the import review. Nothing is fetched from chat; a multi-recipe page shows a chooser on the import page. |
| `recipe.import_photo` | Returns a link to the import page's photo section. Up to five photos are chosen and reviewed there. |
| `recipe.edit` | Renames or changes servings for one resolved recipe through `Recipes.update_recipe/2`. Ambiguous names clarify. |
| `recipe.split` | Creates component recipes and `component_of` links in one transaction. |
| `recipe.pair` | Adds a pairing, served-with, or substitute link to a recipe or catalog ingredient. |
| `profile.prefs_capture` | Drafts a frozen-statement candidate from the message and current settings. Freezing needs the card's explicit approval. |
| `profile.goals_set` | Sets the profile goal and opts into planner targets when the profile already has body metrics or all four manual targets. Otherwise clarifies and points at the planning page. Refused for hidden nutrition. |
| `plan.propose` | Loads or starts the week, returns a `Planner.propose/2` preview. **Assigns no slots** (opening a new week creates the plan row and its slots). |
| `plan.propose` (`apply: true`) | Applies the server-held proposal through `Planner.apply/3`. Only a rule-classified confirmation may set the flag; a model-classified turn clarifies. |
| `plan.approve` | `Planner.approve/2` only; blocked plans clarify with the readiness/waste rows, then `ShoppingList.sync_for_plan/1`. |
| `plan.edit_slot` | Re-checks `authorize_slot_edit/2`, updates the slot (which clears approval), then reconciles the list. |
| `plan.waste_resolve` | Accepts a blocking row by slot/ingredient; an untargeted accept applies only when one row remains. |
| `availability.set` | Adds the named meals to the current week's plan for the actor. Never edits profile defaults, never prunes existing slots. |
| `availability.override_week` | Marks the actor's matching slot as `skip` in the named week. A missing plan or slot clarifies; approval is cleared by the write. |
| `shopping.add` | Manual item (`source: :manual`), never reconciled away. |
| `shopping.check` | Idempotent check through the `toggle_item/3` compare-and-set. |
| `shopping.remove` / `shopping.move_category` | Manual rows only; plan-generated rows clarify. |

Every chat intent has a production handler; `admin.*` is UI-only by spec and
not a chat intent. An unmapped intent still clarifies with
`:handler_unavailable`. See [`ADRs/0009-chat-surface.md`](ADRs/0009-chat-surface.md).

The transcript lives in socket assigns only, newest first, capped at 40 messages,
and the `router_turns` table records intent/path/latency/cost/outcome without
message text. `qa.general` prose passes through `Mise.Nutrition.filter/2`; card
text is filtered again with the viewer's `show_nutrition`. A display-flag change
clears model prose in the open conversation (cards already on screen are not
recomposed). Turns are rate limited per user
(`config :mise, :router, chat_turns_per_minute`, default 30, over
`chat_turn_window_ms`, default 60_000; `<= 0` turns means no budget). A turn can
make at most two model calls, so the rate is the flow's cost budget. The window
is fixed, so a boundary can admit up to one extra window's worth.

A plan shown in chat is never approved by being shown: *Apply* writes draft slots
and approval is a separate turn through `Planner.approve/2` and the waste panel.

## Authentication endpoints

| Route | Method | Auth | Purpose |
|---|---|---|---|
| `/login` | GET | anonymous | Passkey button, authenticator-code form, configured OAuth providers. |
| `/login` | POST | anonymous | Email + TOTP sign-in. Rate limited. |
| `/login/two-factor` | POST | pending OAuth | Completes an OAuth sign-in with TOTP. |
| `/setup/:token` | GET | anonymous | Redeems a single-use admin-issued setup link. |
| `/auth/passkey/options` | POST | anonymous | Discoverable-credential challenge. |
| `/auth/passkey/login` | POST | anonymous | Verifies an assertion, issues a session. |
| `/auth/:provider` | GET | anonymous or signed-in | Starts OAuth sign-in (anonymous) or identity linking (signed-in). |
| `/auth/:provider/callback` | GET | provider | Completes OAuth. Unknown identities are refused. |
| `/settings/passkeys/options` | POST | session | Registration challenge. |
| `/settings/passkeys` | POST | session | Stores a verified passkey. |
| `/logout` | DELETE | session | Revokes the session token server-side. |

Auth rate limit: 20 requests/minute per client on login/setup/OAuth/passkey
options. Failed sign-ins return the same message whether or not the email
exists.

## Authenticated surfaces

| Route | Purpose |
|---|---|
| `/` | Signed-in landing page. |
| `/pantry`, `/pantry/scan` | Pantry ingredient curation and barcode confirmation. Multi-select checkboxes support bulk delete and a review queue that steps through selected ingredients in the editor (`Skip`, `Save & next`, queue progress). The old `/ingredients` paths remain aliases. The scan page offers optional camera scanning when the browser supports it; manual entry is the fallback. |
| `/recipes`, `/recipes/import` | Recipe catalog, manual creation, URL import and cookbook-photo import (up to five photos per recipe, including mobile camera/photo library). The catalog has list and grid views, whole-card links to open a recipe, public new-tab links, and clickable meal, role, and cuisine chips that apply filters. Multi-recipe pages show a chooser and can import selected recipes as separate recipes in one transaction. The import review groups ingredients and steps by editable section title. Every import is reviewed before saving. |
| `/recipes/:id` | Recipe preview with photo, safe Markdown description, rating summary and **All ratings** drawer, last-cooked date, combined and sectioned ingredients, steps, cookbook links, *Cook* and *Edit* links, *Add to meal plan* (today or later, overwrites the slot and locks it), *Add to shopping list* (core ingredients at master default quantities), and delete. |
| `/recipes/:id/edit` | Sectioned recipe editor: edit the title, Markdown description, image, times, meal tags and publishing, and add, remove, or drag-reorder sections and ingredient rows. Each section has a title, structured ingredient rows (quantity, measure, ingredient, notes, ranked existing match or new ingredient) with weak saved matches flagged, steps, and a live per-section step preview. Markdown fields use the live block editor with formatting toolbar, list helpers and editable tables. Advanced raw text remains available. |
| `/recipes/:id/cook` | Cook mode using the shared full-width cook layout also used by `/r/:slug`: click any step row to toggle it, with compact step rows, cooking progress, section ingredients, and a timer panel with suggested durations from recipe times and step text plus custom timers. The signed-in view includes the rating form at the bottom with **Eaten on**, comments and previous ratings; the public route keeps the same checklist and timer without rating controls. |
| `/cookbooks`, `/cookbooks/:slug` | Signed-in cookbook catalog and public/private cookbook pages with optional cover, author section, Markdown introduction, nested **Contents** with recipe anchors, chapter notes (including text-only chapters), recipe grid/list views, copyable public links, and hidden per-recipe public/private badges inside cards. Publishing a cookbook publishes its member recipes. |
| `/cookbooks/:slug/edit` | Cookbook editor: title, author, cover image URL or upload, Markdown introduction, public toggle, chapter create/rename/delete/drag reorder, per-chapter Markdown notes and Add recipe drawer, and a top add-recipe form. Drag any recipe row to reorder or drop it into another chapter; chapter order is saved. New recipes start newest-first. |
| `/plans` | Week-plan list and "start a week". |
| `/plans/:week_start` | Calendar preview with manual schedule blocks (one-off or repeating every 1 to 4 weeks), agenda, prep sessions, planner propose/apply, waste panel with per-row acknowledgement, approval gate, week summary (any date resolves to its Sunday). Schedule blocks reduce the cook's dinner active-minute budget on blocked days. |
| `/shopping` | Rolling + plan-generated shopping list with live co-edit, **Master List**, **Clear bought**, category drag ordering, and the offline outbox. |
| `/chat` | Household chat: typed plan/shopping actions, filtered Q&A, clarifications. |
| `/settings/planning` | **Configure** planning profile, defaults, variety, opt-in goals, assumed meals and preference-statement capture. |
| `/settings/security` | **Configure** security tab: passkeys, TOTP enrolment, OAuth identities, profile (`show_nutrition`). |
| `/admin/users` | Admin-only provisioning, roles, nutrition flag, setup links. |

Nutrition fields are hidden throughout the UI when the signed-in user has
`show_nutrition: false`. Imported provider macros are still stored for planning;
they are never rendered to that user. Model prose and stored statement text pass
through `Mise.Nutrition.filter/2`, which rewrites or blocks nutrition language;
see [`NUTRITION_SAFETY.md`](NUTRITION_SAFETY.md).

### Planning and week plans

- Profile fields: skill (1-5), per-weekday meal availability, per-weekday
  dinner active cooking time budget, leftover preference, and per-meal-type
  variety tunables (repeat window, protein variety, cuisine caps, soup cap,
  batch cooking). An admin can select any household member on `/settings/planning`
  to configure their cooking and availability defaults; members edit their own.
- Goals are opt-in per user and applied silently. The goals block is only
  rendered for `show_nutrition: true`, but `Planning.macro_targets/1` keeps
  producing targets after the flag is turned off, so hiding nutrition never
  degrades the plan.
- Composing a preference statement writes nothing. The statement is frozen only
  by the owning user's explicit *Approve & freeze*, and the previous statement
  is superseded in the same transaction. Statements describe food preferences
  only; goal language is never composed into them, and a stored clause from an
  earlier version is filtered out at read time if nutrition display is off.
- Week plans are Sunday-start weeks. Starting a week generates slots from each profile's
  availability; cooks are assigned per slot. A slot is editable by its eater,
  its cook, or an admin, and every submit re-authorizes.
- Slot readiness is reported for planned slots without a cook or recipe, and
  leftover slots whose producer has no recipe. Readiness is necessary but not
  sufficient: `Mise.Planner.approval_blockers/1` adds the perishable-waste audit
  and refuses approval until every blocking row is fixed or acknowledged with a
  reason.
- The planner is deterministic. It selects from an LLM-tagged pool with greedy +
  local search, never an LLM. Perishable waste is the primary objective; batch
  surplus must be claimed by leftover consumers. See
  [`PLANNER.md`](PLANNER.md).
- `/plans/:week_start` runs the planner: *Plan this week*, preview, apply, the
  live waste panel, *Approve plan*, and an on-demand week summary. Approval
  persists on the plan and is cleared by any slot edit.
- Approval generates the plan's core ingredients on `/shopping` with
  `source: plan_generated`; pairings are excluded, spices included, and
  quantities use whole purchase units. Unapproval removes unchecked plan items
  and keeps bought ones. Manual and rolling items are never touched.

## Shopping list

- The list is one household store with two views: **Shopping List** (all items,
  checked and unchecked) and **Master List**, grouped by category. Tapping a
  shopping row toggles its check state; **Clear bought** removes checked rows
  from the active list. Every category is rendered, including empty sections,
  and categories can be dragged to a per-member order. *Master List* lists every
  catalog ingredient and manual item name ever logged with an editable default
  quantity and unit; checking a master row adds a rolling item with those
  defaults and unchecking removes it (plan-only rows refuse). A manual or
  rolling item can be added, checked, moved between categories by drag, or
  removed. Plan-generated rows can be checked; they are removed by unapproving
  or editing the plan, not by a per-row delete or category override
  (reconciliation is authoritative).
- Plan-generated items carry a small "from plan" badge. The list is co-edited
  live: every committed write broadcasts, and other open lists reload.
- Checkbox writes are a compare-and-set on the state the viewer saw. A
  concurrent edit returns `:stale`; the LiveView restores its previous state and
  reloads rather than silently overwriting the other person.
- Every item has a client-generatable UUID. Offline writes queue in IndexedDB
  and replay through the typed context boundary on reconnect; the server socket
  is the only writer. Offline master-list moves stay disabled because the outbox
  has no master-move operation.

## Food-first routes

- `/freezer` — signed-in freezer portion inventory with manual items and +/-.
- `/recipes/meal-tags` — signed-in bulk review of legacy lunch defaults.
- `/cookbooks` — auto-generated tag cookbooks with the existing public share
  link; public `/cookbooks/:slug`, `/r/:slug` and `/browse` remain read-only.
- Chat intents add `recipe.create` (description → draft card → explicit save)
  and open-ended discovery requests; no model writes directly.

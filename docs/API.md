# API and public surface

Mise's public surface is read-only and unauthenticated by design. Everything
else requires a session. There is no token API and no write endpoint for
unauthenticated clients.

## Public recipe page — `GET /r/:slug`

Returns HTML containing schema.org `Recipe` JSON-LD plus a human-readable page.
Every recipe has a URL, whether or not it is listed in `/browse`.

**Access:** unauthenticated, GET only. Rate limited to 120 requests/minute per
client (`CF-Connecting-IP`, falling back to the peer address). Writes to this
URL return 404; no cookie or header changes that.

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

## Public browse — `GET /browse`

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
  Any slot write — an edit, a planner apply, or newly generated slots — revokes
  approval automatically.
- `Planner.Narrative.render/2` is the only rendered model output; it requires
  `show_nutrition:` and passes through `Mise.Nutrition.filter/2`.

The user-facing surface is `/plans/:week_start` (authenticated, LiveView). A
future chat `plan.approve` handler must call the same `Planner.approve/2` and
authorize its actor.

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
- Every item has a client-generatable UUID. The offline outbox and replay
  handler are not implemented in this wave.

## Chat/router (internal, no HTTP endpoint)

There is no chat HTTP endpoint in this wave. `Mise.Router.handle/2` is an
in-app boundary: it classifies a turn, validates a typed action and returns
`{:commit, action}`, `{:reply, text}`, `{:clarify, reason}` or
`{:reject, reason}`. It never exposes a write route, and the production handler
map is empty until the remaining contexts add authorized handlers.

The planner and shopping boundaries are now callable, so a future chat wave can
map `plan.propose`, `plan.approve`, `plan.edit_slot`, `plan.waste_resolve` and
`shopping.*` to the same functions. Each handler must authorize its actor and
re-read live state; a validated action is "could be executed", not "is
allowed".

If a chat surface is added, it must sit behind `:require_authenticated` and
re-authorize every turn; the public `/r/:slug` and `/browse` surfaces remain
read-only and carry no chat or action endpoint.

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
| `/ingredients`, `/ingredients/scan` | Catalog curation and barcode confirmation. |
| `/recipes`, `/recipes/import` | Recipe catalog, manual creation, URL import review. |
| `/plans` | Week-plan list and "start a week". |
| `/plans/:week_start` | Slot grid, planner propose/apply, waste panel, approval, week summary (any date resolves to its Monday). |
| `/shopping` | Rolling + plan-generated shopping list with live co-edit. |
| `/settings/planning` | Planning profile and preference-statement capture. |
| `/settings/security` | Passkeys, TOTP enrolment, OAuth identities, profile (`show_nutrition`). |
| `/admin/users` | Admin-only provisioning, roles, nutrition flag, setup links. |

Nutrition fields are hidden throughout the UI when the signed-in user has
`show_nutrition: false`. Imported provider macros are still stored for planning;
they are never rendered to that user. Model prose and stored statement text pass
through `Mise.Nutrition.filter/2`, which rewrites or blocks nutrition language;
see [`NUTRITION_SAFETY.md`](NUTRITION_SAFETY.md).

### Planning and week plans

- Profile fields: skill (1–5), per-weekday meal availability, per-weekday
  cooking time budget, leftover preference, and per-meal-type variety tunables
  (repeat window, protein variety, cuisine caps, soup cap, batch cooking).
- Goals are opt-in per user and applied silently. The goals block is only
  rendered for `show_nutrition: true`, but `Planning.macro_targets/1` keeps
  producing targets after the flag is turned off, so hiding nutrition never
  degrades the plan.
- Composing a preference statement writes nothing. The statement is frozen only
  by the owning user's explicit *Approve & freeze*, and the previous statement
  is superseded in the same transaction. Statements describe food preferences
  only; goal language is never composed into them, and a stored clause from an
  earlier version is filtered out at read time if nutrition display is off.
- Week plans are ISO weeks. Starting a week generates slots from each profile's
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

- The list is one household store with *To buy*, *Bought* and *All* views,
  grouped by category. A manual item can be added, checked, moved between
  categories, or removed. Plan-generated rows can be checked; they are removed
  by unapproving or editing the plan, not by a per-row delete or category
  override (reconciliation is authoritative).
- Plan-generated items carry a small "from plan" badge. The list is co-edited
  live: every committed write broadcasts, and other open lists reload.
- Checkbox writes are a compare-and-set on the state the viewer saw. A
  concurrent edit returns `:stale`; the LiveView restores its previous state and
  reloads rather than silently overwriting the other person.
- Every item has a client-generatable UUID, ready for the offline outbox wave.
  No offline write path exists yet.

# Mise

> *mise en place*: "everything in its place."

A kitchen runs on preparation. The chef who stages ingredients, sharpens tools, and plans the service before the first ticket arrives doesn't work harder than the one who improvises. They work *quieter*. The same principle governs a household: the week goes smoother when the pantry is known, the meals are chosen, and the list is ready before anyone walks into a store.

**Mise** is the software embodiment of that principle for a small household. It is a self-hosted recipe, pantry, and shopping-list manager that treats planning as a craft: minimizing waste, honoring the cook's time and skill, and letting the shopping list emerge from the plan rather than from memory. It is a tool for people who cook, not a tracker for people who count.

It is also, deliberately, a **portfolio artifact**: a demonstration of macro-level system design. It covers typed action boundaries, deterministic optimization under real constraints, a probabilistic front-end with guarded writes, and an offline-first mobile experience, presented as cleanly as the kitchen it serves.

**Family resemblance.** Mise joins [Cadence](https://github.com/vyynl/cadence) and [Bookstroke](https://github.com/vyynl/bookstroke), projects named not for what they store, but for the quality of the experience they cultivate.

---

## 1. Product Brief

**What.** A self-hosted recipe, pantry-lite, and shopping-list manager for a small household that replaces a Tandoor deployment and a manually maintained Keep shopping list. It is a **recipe + shopping tool first**; personalized macro-targeted planning is an *opt-in* capability available to users who explicitly enable it. It is not a nutrition/health app and must never feel like one to users who haven't opted in.

**Who.** Primary user (advanced cook, macro-tuned, weighs portions for external tracking in Built With Science) + partner (full household access, no nutrition visibility, prefers variety and low-effort cooking). Admin-managed only; no self-registration.

**Non-goals.** No in-app food tracking, no stock/expiry tracking, no push notifications (phase 2+), no Tandoor migration, no email 2FA (phase 2+), no Cloudflare Access (own auth only).

**Success criteria (one sentence).** A week of meals can be planned, approved, and rolled into a co-edited shopping list in under 5 minutes with minimal food waste, on mobile via PWA, and any recipe can be imported into Built With Science by pasting its public URL.

**Guiding principles.**
1. **No shame, no surprise nutrition.** Users without `show_nutrition: true` never see calories, macros, or nutrition commentary in the UI or in chat. This is a hard safety constraint enforced at multiple layers (§6).
2. **Optimistic UI at 60fps.** Any user input produces an immediate local response (<16.7ms), with server reconciliation async.
3. **Waste is a bug.** Meal plans that leave perishable partials (half an onion, quarter head of cabbage) are treated as failures, not acceptable tradeoffs (§5).
4. **Typed writes, probabilistic reads.** LLMs propose; deterministic validators commit. No LLM writes directly to the database.
5. **Showcase-grade infrastructure.** Clean module boundaries, documented contracts, deployment simplicity, and portfolio-legible design decisions. Documentation is a first-class deliverable, not an afterthought (§9).

---

## 2. Architecture Overview

**Deployment.** Single Docker image (Portainer or plain Docker). It binds HTTP on
a configurable port; TLS, DNS, tunnels and reverse proxies are the operator's
responsibility and are not configured by the app. `PUBLIC_URL` is the only
externally meaningful address and drives generated links, WebAuthn origin, OAuth
callbacks and cookie security. SQLite (fine for 4–10 concurrent users) with a
persistent volume, a database-backed health probe, and a nightly verified
logical backup to a mounted volume.

**Stack (defaults; override permitted with justification).**
- Elixir / Phoenix 1.7+ / LiveView
- Ecto + `ecto_sqlite3`
- `ash_authentication` (or Pow + `wax`) for WebAuthn/TOTP/OAuth
- `Oban` for background jobs (recipe fetch/parse, backup, LLM jobs)
- `Req` + `Floki` for scraping; `NimbleOptions` + `Jason` for action validation
- LLM: DeepSeek-chat as default, with a provider adapter so models are swappable. ~$5/mo budget → aggressive caching, batching, and strict output schemas.
- Barcode: Open Food Facts → USDA FoodData Central → manual entry, with confirmation screen.

**Decision model (B+C hybrid).**
- **Router layer.** Deterministic intent classifier first (rules + conversation state), LLM router fallback only when rules don't match. Emits a typed `%Intent{kind, entities, confidence, raw}`.
- **Operator layer.** Every state mutation is a typed action (`AddShoppingItem`, `CheckShoppingItem`, `ImportRecipeFromURL`, `ApproveMealPlan`, `SetAvailability`, `AssignCook`, `UpdateTargets`, `SplitRecipe`, …). LLM may propose an action; a validator decides **execute / clarify / reject**. Validators are Ecto changesets and JSON-schema-checked payloads.
- **LLM arm.** Used for: freeform Q&A, recipe-search synthesis, cookbook-photo OCR parsing, preference-capture conversation, meal-plan pool generation + narrative. All outputs are JSON-schema-constrained and cached.
- **Deterministic arm.** Nutrition math, shopping-list diffs, meal-plan *selection* (§5), pairings graph, pantry tags.

**Offline + live co-edit.**
- **Online:** LiveView handles real-time shopping-list co-edit via PubSub. All user interactions use optimistic client-side updates; server reconciliation is async.
- **Offline:** Service-worker cache of the **static app shell only**: signed-in
  lists, recipes, plans and chat are never cached, so a shared device cannot
  show one user's data (or a nutrition-rendered summary) after logout. Writes go
  to an **IndexedDB outbox** with client-generated UUIDs (idempotent replay). On
  reconnect: replay outbox → LiveView resync. Conflict resolution is
  last-write-wins per item field (adequate for checkboxes and text items at
  2-user scale); the live checkbox keeps its compare-and-set.
- **Perf target:** every interaction paints <16.7ms; server round-trip is invisible to the user.

**Auth.**
- Multi-passkey per user (WebAuthn discoverable credentials; hardware Yubikey and synced/password-manager passkeys both supported natively).
- TOTP authenticator as alternate 2nd factor.
- Optional GitHub / Google OAuth per user (for partner/friends).
- Admin-only user creation and management. No self-registration.
- Read-only public surface (recipes) is unauthenticated by design. All writes require auth.

---

## 3. Domain Model

### Users & planning profiles
`User`: `id, email, display_name, role (admin|member), show_nutrition (default false), auth_methods[], created_at`.

`PlanningProfile` (1:1 with User, optional, a user without one simply has no planning participation):
- `skill_level` (1–5)
- `default_availability`: per weekday, which slots (breakfast/lunch/dinner) they'll eat
- `time_budget_minutes` per weekday
- `variety_tunables` per meal-type: `non_repeat_window_days`, `cuisine_max_per_week` (map), `protein_variety_min`, `soup_max_per_month`, `batch_ok` (bool)
- `goals` (opt-in): `maintain | bulk | cut`; baseline targets derivable from `height, weight, sex, age`; user-editable near-weekly overrides
- `preference_statement`: frozen text block approved by the user via conversational capture (see §4)
- `leftover_preference`: `cook_own | eat_leftovers` (partner defaults to `eat_leftovers`)

### Household schedule
`WeekPlan`: `week_start_date, notes`.

`Slot` (per WeekPlan, per day, per meal-type): `{week_plan_id, date, slot_type, user_id, cook_user_id, source (planned|leftover|skip), leftover_of_meal_id | meal_id, batch_size, override_notes}`.
- `override_notes` lets the week deviate from a user's default availability without changing defaults.
- `cook_user_id` determines which user's `skill_level` and `time_budget_minutes` filter candidate recipes for that slot.

### Recipes
`Recipe`: `id, slug, title, role (entree|side|snack|breakfast|dessert|sauce|bread|drink|component), source_url, cuisine, chef_or_origin, servings, prep_minutes, cook_minutes, instructions (markdown), image, notes, parent_recipe_id (nullable, for sub-recipes split from a composite), raw_ingredients[], yield_multiplier_cooked (nullable), cooked_weight_per_serving_g (nullable), raw_weight_per_serving_g (nullable), public (bool), created_by, created_at`.

- **Weight model (base: raw + yield; manual override: cooked weight).** `raw_weight_per_serving_g` + `yield_multiplier_cooked` is the primary path (semi-automatic from ingredient weights). `cooked_weight_per_serving_g` is a manual override the user can set the first time they cook it. If both present, override wins. If both absent, planner skips the weight output for that recipe and flags "weight unknown" in the meal-plan detail view. Portion-weight outputs are for the external tracking app to consume; true portion weights are logged there.
- **Composition / pairings graph.** `RecipeLink {from_recipe_id, to_type (recipe|ingredient), to_id, link_type (component_of | pairing | served_with | substitute), display_order}`.
  - **`component_of`** = genuine part of the dish (slaw for koftas). Composite parent references the component recipe; the component is importable standalone via its own URL. Parent's public JSON-LD `recipeIngredient` includes `component_of` children as components (not their raw ingredients).
  - **`pairing` / `served_with`** = recommended accompaniment (rice/naan for tikka masala). Rendered as hyperlinks on the recipe page but **excluded from the parent's `recipeIngredient`** so BWS import picks up only the core dish. These also accept `to_type: ingredient` for single-item links (e.g., "steamed basmati rice" as an ingredient, no recipe needed).
  - Rendering: associations are auto-hyperlinked to the right target (recipe page or ingredient page); user can reorder or edit link_type.
  - **Planner rule:** `role` gates slot compatibility (planner never puts 6 flatbreads in a dinner slot). Sides/snacks only appear when explicitly paired.
- **Decomposition on import.** When importing a recipe that describes multiple dishes (koftas + slaw + sauce), the importer proposes a split: each sub-dish becomes its own Recipe with `parent_recipe_id` set and a `component_of` link back. User approves in a confirmation UI before the split commits. Composite parent's instruction text retains the parent narrative.
- **Public JSON-LD.** Every recipe has a public URL at `/r/:slug` (auth-free) serving schema.org `Recipe` JSON-LD (`name, recipeIngredient, recipeInstructions, recipeYield, totalTime, image, author, cuisine`), plus a human-readable HTML page. Public browse dashboard at `/browse` for unauthenticated visitors with the standard recipe-catalog UX (search, filter by cuisine/role, cards). No writes from unauthenticated sessions by default (no API token; worst-case BWS import fallback is manual entry, which is acceptable).

### Ingredients
`Ingredient`: `id, canonical_name, aliases[], category (produce|meat|cold|freezer|dry_goods|health_beauty|drinks|snacks|spices|baking|misc), is_perishable (bool), per_100g {kcal, protein_g, carbs_g, fat_g, saturated_fat_g, trans_fat_g, cholesterol_mg, sodium_mg, fiber_g, sugars_g, added_sugars_g}, serving_size_g (nullable), serving_units (nullable), servings_per_container (nullable), density_g_per_ml (nullable), source (off|usda|manual), default_unit, default_grams_per_unit (nullable), barcode (nullable), created_at`. Label nutrients and serving metadata are label entry/display data; core macros remain per 100g.
- **Spices** are Ingredients with `category: spices` and **zero macro contribution**: excluded from planner math.
- **Generic seeding:** for ingredients referenced in recipes with no barcode/record yet, the app seeds a generic per-100g record from Open Food Facts / USDA best-match, marked `source: generic_pending_review`. User can confirm/edit later; the planner uses the generic record in the meantime. This is what makes planning possible before every ingredient is scanned.

### Barcode ingestion
Flow: scan (PWA `@zxing/browser` or `html5-qrcode`, no native deps) → OFF lookup → USDA fallback → manual entry fallback. **Confirmation screen** shows matched product name/brand/portion/per-100g and offers edit-before-save. If user edits, mark `source: manual_over_off`. Every scan writes/updates the `Ingredient` record with `barcode`.

### Shopping list
`ShoppingList` (household-scoped, one active at a time per household): rolling + per-week.

`ShoppingItem`: `id (client-generatable UUID for offline idempotency), shopping_list_id, name, ingredient_id (nullable), category, quantity, unit, checked (bool), source (plan_generated|rolling|manual|chat), week_plan_id (nullable), created_by, checked_by, checked_at, notes, display_order`.
- **Two lists, one store:** a "to buy" view (unchecked) and a "checked" view (button to switch). The rolling list and the plan-generated items coexist in the same list; plan-generated items are tagged but not visually dominant.
- **Plan application:** when a WeekPlan is approved, every ingredient in every selected recipe's **core** ingredient list (excluding `pairing` links; spices included as pantry items, quantity rendered but macros excluded) is added with `source: plan_generated`. On unapprove or edit, plan-generated items are diffed and adjusted; rolling and manual items are untouched.
- **Live co-edit:** LiveView + PubSub. Every change broadcasts; both clients update in <100ms typically.
- **Category grouping:** always grouped by `category`; within group ordered by `display_order` then name.

### Pantry (deliberately minimal)
`PantryItem`: `{ingredient_id, status (has_it|need_it|staple), updated_by, updated_at}`. No counts, no expiry. "Adaptive" = auto-flips `need_it` when a plan-generated ingredient isn't `has_it`, and `has_it`/`staple` are user-toggled while scrolling the list. Friction-free by design.

### LLM cache & prompt registry
`LlmCache {cache_key, model, prompt_hash, response_json, created_at, ttl}`, keyed by intent + input fingerprint.

`PromptTemplate {name, version, template, schema}`, versioned so spec changes are traceable. All LLM calls route through this.

---

## 4. Sub-Agent Flow Contracts

The chat is a **catch-all router**; the user never picks a flow. Every flow has a typed entry, typed exit, and a hard rate/cost budget.

| Flow | Trigger | Deterministic core | LLM arm | Exit |
|---|---|---|---|---|
| `shopping` | "add X", "check off Y", "we need Z for Sunday" | Parse item name; category lookup; commit `AddShoppingItem`/`CheckShoppingItem` | Only if category or ambiguity requires clarification | Item committed + short confirmation |
| `import_recipe` | URL pasted | Fetch + parse (JSON-LD first, then readability + Floki); build Recipe + Ingredient stubs; propose splits for multi-dish | Cookbook photo OCR, ambiguous instruction parsing | Recipe(s) committed after confirm; user sees "imported" card |
| `recipe_discovery` | "find me something for Tuesday", "Thai curry but faster" | Search local catalog; if insufficient, fetch via LLM-suggested URLs | LLM proposes 3–5 recipes with chef/origin tuning (authentic-first for non-American cuisines; time/ingredient optimizations offered separately) | User selects → `import_recipe` |
| `meal_plan` | "plan next week", "swap Tuesday dinner" | Constraint solver (§5) + ingredient-overlap optimization + waste audit | Pool generation from user preferences; narrative final plan | WeekPlan proposed → user approves → shopping list updated |
| `availability` | "I'm cooking Tue/Thu", "skip breakfast Fri" | Update WeekPlan slots | None | Confirmed slots |
| `preference_capture` | "let's set my dinner style", user profile → "start conversation" | Conversational scaffold; on completion emit `PreferenceStatement` | LLM runs the dialogue, synthesizes a compact statement, presents for **explicit user approval**, freezes into `preference_statement` | Frozen statement; editable later |
| `general_qa` | Anything else food/cooking-related | None | LLM, schema-constrained, **nutrition-safe filtered** | Prose answer |
| `admin` | User management, auth config | UI only, not in chat | None | UI |

**Nutritional safety (hard constraint).** For any user with `show_nutrition: false`, the router injects a strict system constraint into every LLM call: no mention of calories, macros, deficits, targets, or value judgments about food. A post-generation **output filter** scans for a denylist (`calorie, macro, protein target, deficit, cut, bulk, healthier choice` in judgmental framing) and rewrites/blocks before display. This applies even in `general_qa` and `recipe_discovery`. The planner still uses targets silently for users who opted in; the partner's plan is macro-neutral.

---

## 5. Meal Planner Specification

The planner is the highest-value subsystem. It runs in three stages.

### Stage 1: Candidate pool (LLM arm, cached)
Inputs: `PlanningProfile` (per user), `preference_statement`, the week's `Slot` set with cooks and time budgets, available tools, local catalog. Output: a candidate pool of recipes (local + newly discovered) partitioned by role and slot compatibility, tagged with `est_skill_required`, `est_time_minutes`, `cuisines`, `core_proteins`, `perishable_ingredients` (with expected unit + quantity). LLM is used here because fine preference control is required; caching per (profile hash, week shape hash) keeps cost down.

### Stage 2: Selection (deterministic constraint solver)
Variables: `x[slot, recipe] ∈ {0,1}` for each eligible slot/recipe pair (plus `skip` and `leftover_of` for partner lunches).

Hard constraints:
- Slot role compatibility.
- Per-slot cook's skill ≥ recipe `est_skill_required`; per-slot time budget ≥ `est_time_minutes`.
- Global tool prerequisites satisfied.
- Non-repeat window honored.
- Cuisine caps, soup/month caps, batch_ok.
- Protein variety minimum per user per meal-type.
- Macro targets (only for slots belonging to users with `goals`): protein hit **first**, then calories within band.

Objective (this is where **waste minimization** lives):
- **Primary:** minimize total **perishable ingredient waste** = Σ over perishable ingredients of `ceil(required_qty / purchase_unit) * purchase_unit - required_qty`. **A non-zero waste on onion/cabbage-type items is a soft fail and triggers a solver re-run with a wider candidate pool.**
- **Secondary:** maximize distinct-ingredient overlap across the week (shared produce/meat reduces total units purchased).
- **Tertiary:** maximize variety (rotate proteins, cuisines, textures).
- **Quaternary:** minimize total cook time.

Solver implementation: custom greedy + local search (simulated annealing or hill-climb with a seed) is adequate at this scale (≤ ~30 slot-recipe pairs). A small MIP is a phase-2 optimization if needed. **Do not use an LLM for selection**: the waste constraint must be enforceable and testable.

### Stage 3: Narrative (LLM arm)
Input: selected plan + per-slot context. Output: a friendly, per-day summary. For users with `show_nutrition: false`, narrative omits all nutrition. For users with `show_nutrition: true`, includes macro bars and portion estimates:
- **Portion output:** each meal yields per-component **cooked weights** (e.g., "220g cooked basmati, 85g naan (1 piece), 340g curry"). Computed from `cooked_weight_per_serving_g` if set, else `raw_weight_per_serving_g * yield_multiplier_cooked`. If neither, weight is flagged `unknown` rather than guessed.

### Waste audit (must ship in MVP)
Before approval, the plan UI shows a **waste panel**: perishable items where the plan uses a fraction of a purchase unit, with one-click remedies (auto-add second recipe using the remainder, drop a recipe, or accept with explicit acknowledgment). Approval is blocked until the panel is clean or the user opts to accept with reason. This directly encodes the "half an onion is a fail" requirement.

### Planner tunables (per user, per meal-type)
Exposed in UI as sliders/toggles, and to the LLM as structured fields: `non_repeat_window_days, cuisine_max_per_week, protein_variety_min, soup_max_per_month, batch_ok, max_complexity_override, week_override_notes`. Defaults from `PlanningProfile`.

---

## 6. Router & Action Contract

**Intent taxonomy (stable IDs):** `shopping.add`, `shopping.check`, `shopping.remove`, `shopping.move_category`, `recipe.import_url`, `recipe.import_photo`, `recipe.discover`, `recipe.adapt`, `recipe.edit`, `recipe.split`, `recipe.pair`, `plan.propose`, `plan.approve`, `plan.edit_slot`, `plan.waste_resolve`, `availability.set`, `availability.override_week`, `profile.prefs_capture`, `profile.goals_set`, `qa.general`, `admin.*`.

**Action schema (excerpt).** Every action is a `%{intent, payload, confidence, source (rule|llm), trace_id}`. Examples:
- `shopping.add`: `%{name, category?, quantity?, unit?, week_plan_id?}`.
- `plan.propose`: `%{week_start, slot_overrides[]}`.
- `recipe.adapt`: `%{recipe_id? | query, servings}`. Read-only: returns scaled amounts and writes nothing.
- `recipe.split`: `%{parent_recipe_id, components: [%{title, role, instructions, raw_ingredients[]}]}`.

**Validation pipeline.** `parse → classify → propose action → validate (schema + business rules) → either commit or emit a clarifying turn`. Any action with `confidence < threshold` short-circuits to clarification.

**Observability.** Every routed turn logs `{intent, path (rule|llm|fallback), latency, token_cost, cache_hit, commit|clarify|reject}` to a bounded local table for debugging and cost tracking.

---

## 7. Phase Plan

**MVP (ship gate).**
1. Auth stack (WebAuthn multi-passkey, TOTP, admin user management).
2. Ingredient model + generic seeding + barcode ingestion (OFF → USDA → manual + confirmation screen).
3. Recipe domain (CRUD, roles, links, public JSON-LD, public browse dashboard, URL import, photo import optional, decomposition UI).
4. PlanningProfile + preference-capture conversation + household WeekPlan + per-slot cook/time/budget.
5. Meal planner (LLM pool + deterministic solver + waste audit + narrative).
6. Shopping list (rolling + plan-generated + categories + live co-edit + optimistic UI).
7. Offline: service worker + IndexedDB outbox + replay on reconnect.
8. Chat router + action operator + LLM arm (OpenAI-compatible, DeepSeek default, cached).
9. Nutrition safety filter (denylist + prompt constraint) tested against a suite.
10. Deployment: single Docker image, Portainer template, nightly backup job.
11. Documentation set (§9) complete and readable end-to-end.

**Phase 2+ (explicitly deferred).**
- Push notifications (PWA).
- Smart-scale integration.
- Email 2FA (requires SMTP).
- Tandoor migration (out of scope per user).
- Full CRDT offline (only if outbox replay proves insufficient).
- MIP-based solver (only if local search misses targets).
- Multi-household / friend-sharing beyond public recipe pages.

---

## 8. Handoff Packet: Supervisor Agent Brief

### Bootstrap sequence
1. `@phx-init` creates the baseline Phoenix app, SQLite, Oban, LiveView, asset pipeline, Dockerfile, `.env.example`, `.gitignore` (§10), and a minimal supervision tree.
2. Supervisor agent confirms build artifacts (Docker build, Portainer template, `.gitignore` audit clean) before spawning sub-agents.
3. Sub-agents are spawned **in dependency order**; each owns its context, works only through its module boundaries, and returns a merge-ready PR with tests and documentation updates.

### Subsystem ownership (each a sub-agent)

| Sub-agent | Owns | DoD |
|---|---|---|
| **Auth** | `Accounts` context, WebAuthn/TOTP/OAuth adapters, admin UI | Multi-passkey per user; TOTP; admin-only creation; no self-registration; all writes gated. |
| **Ingredients** | `Ingredients` context, OFF/USDA clients, generic seeder, barcode confirmation UI | Barcode scan → confirm → saved; generic seed fallback path tested; spices zeroed from macro math. |
| **Recipes** | `Recipes` context, importer (JSON-LD + readability fallback + photo), decomposition UI, pairings graph, public JSON-LD + `/browse` dashboard | URL paste imports correctly; multi-dish split proposed + committable; public pages serve valid schema.org JSON-LD verified against a linter; pairings excluded from core ingredients. |
| **Planning profiles** | `PlanningProfile` context, preference-capture flow, per-user tunables UI | Conversation ends in frozen statement with explicit approval; tunables persist and are read by planner. |
| **Week plan & slots** | `WeekPlan` context, household schedule UI, per-week overrides | Cook assignment + time budgets correct per slot; overrides do not mutate defaults. |
| **Meal planner** | Pool generator (LLM adapter), solver, waste audit, narrative renderer | Half-onion case fails test suite; waste panel blocks approval until resolved; macro targets met for opt-in users; nutrition never shown for `show_nutrition: false`. |
| **Shopping list** | `ShoppingList` context, LiveView live co-edit, optimistic UI hooks, offline outbox + replay | Two-client co-edit under 100ms; checkbox paints <16.7ms; offline check → reconnect → state preserved; idempotent replays. |
| **Router & LLM arm** | Intent classifier, action validators, OpenAI-compatible adapter (DeepSeek default), prompt registry, cache | Every action validated before commit; LLM output schema-constrained; ambiguous inputs produce clarification, not silent commits; `$5/mo` burn rate validated under simulated load. |
| **Nutrition safety** | Prompt constraints, output filter, test suite | Denylist + prompt test suite green; partner-facing chat never emits nutrition commentary in golden path tests. |
| **PWA shell** | Manifest, service worker, add-to-home-screen, offline indicator, cache strategy | Installs cleanly on iOS and Android; offline shell renders; sync indicator accurate. |
| **Deployment** | Dockerfile, Portainer template, `.env.example`, backup job, health checks, `.gitignore` (§10) | One `docker run` under Portainer works end-to-end against a fresh volume; nightly backup restored in test; `.gitignore` audit passes. |
| **Docs** | README, ARCHITECTURE, CONTRIBUTING, ADRs, API/JSON-LD contract docs (§9) | Every doc passes the "understood by an outsider in 5 minutes" test; no agent-facing process docs in the repo. |

### Cross-cutting contracts
- **Action boundary.** No sub-agent writes to the DB outside its context. Cross-context writes go through `InternalApi` modules with typed functions.
- **LLM boundary.** Only the Router & LLM arm sub-agent calls the configured provider. All other contexts request LLM work via `Llm.propose(action, ctx)`.
- **Nutrition boundary.** Any context that would emit nutrition passes through `Nutrition.filter/2`. Tests are mandatory.
- **Offline boundary.** Any new write path must register an outbox handler; the PWA sub-agent owns replay.
- **Documentation boundary.** Any new public module, endpoint, or subsystem must ship with a corresponding doc update in the same PR (§9). Undocumented public surfaces fail review.
- **Hygiene boundary.** Any new file must be classified as repo-tracked or ignored (§10). Ambiguous cases escalate to the supervisor, defaulting to ignore.

### Risks & watch items (for the supervisor)
- **Solver quality.** Waste-audit test suite must include adversarial cases (recipes sharing only half an onion, cabbage, bunch of herbs). If local search underperforms, escalate to MIP before shipping.
- **Recipe decomposition accuracy.** Splitting composite recipes is heuristic; require user confirmation, never auto-commit.
- **JSON-LD compatibility with BWS.** Validate against schema.org linter + a manual paste of the URL into BWS as an explicit test in the acceptance suite.
- **Nutrition safety drift.** Any new prompt template must pass the nutrition safety suite before merge.
- **Cost creep.** Cache hit-rate dashboard required; alert if projected burn exceeds $5/mo.
- **LiveView optimistic correctness.** Any optimistic update must have a revert path; test server-reject scenarios.
- **Public surface abuse.** Unauthenticated reads only; rate-limit `/r/:slug` and `/browse` per IP at the tunnel layer or via a Plug; no writes regardless of cookies.
- **Documentation rot.** Docs must be updated in the same PR as the code; drift is a defect.
- **Secrets leakage.** §10 is enforced at CI; any committed secret is a blocker, not a follow-up.

### Open items (low priority, deferrable)
- Which OAuth providers beyond GitHub/Google, if any: default to those two.
- DeepSeek fallback provider when rate-limited: default to a cheaper same-family model, configurable.
- Exact purchase-unit defaults per ingredient category (onion → 1 each, cabbage → 1 head, etc.): ship with a sensible seed and let user tune.

---

## 9. Documentation Standards

This project is a **public portfolio artifact**. Every doc is written for a human reader: hiring managers, engineers skimming, and future contributors. It is not written for the agents that build it. Agent-focused process docs, prompt logs, and internal scaffolding stay out of the repo (§10).

**Voice & format principles.**
- **Understandable-first.** Lead with *what it is* and *why it exists*, then *how*. A reader who stops after the first paragraph should still know what the thing does.
- **Compact.** No padding, no restated obviousness, no marketing tone. Prefer tables, lists, and diagrams over prose walls.
- **Human-presentable.** Assume a reader evaluating engineering judgment: clean structure, consistent terminology, correct grammar, sensible headings, no dead links, no `TODO` left in the shipped docs.
- **Design-decision forward.** Where a nontrivial choice was made, note it and link to an ADR. The portfolio value is in the reasoning, not just the result.

**Required documents (MVP).**

| Doc | Purpose | Bar |
|---|---|---|
| `README.md` | Elevator pitch, feature screenshots/GIFs, one-command quickstart, architecture diagram, links to deeper docs | A visitor understands the product and can run it in under 5 minutes. |
| `docs/ARCHITECTURE.md` | System diagram, module boundaries, data flow, decision-model explanation, offline model, planner pipeline | An engineer can navigate the codebase from this doc alone. |
| `docs/DATA_MODEL.md` | Domain model with ERD, key invariants (e.g., spice macros zeroed, pairings excluded from core ingredients) | Every entity and invariant is documented. |
| `docs/API.md` | Public endpoints, especially `/r/:slug` JSON-LD contract, `/browse` behavior, auth boundaries | BWS integration and public surface are self-explanatory. |
| `docs/PLANNER.md` | Candidate pool → solver → waste audit → narrative; tunables; failure modes | The "why" of the planner is legible to a non-author. |
| `docs/NUTRITION_SAFETY.md` | Hard constraint, enforcement layers, test coverage | Reviewers can verify the safety claim. |
| `docs/DEPLOYMENT.md` | Docker, Portainer, `PUBLIC_URL`, backup/restore, env vars, operator-routed networking | One reader can deploy from a clean host. |
| `docs/ADRs/NNNN-*.md` | One per significant decision (auth stack, SQLite, offline model, planner approach, LLM boundary, public surface) | Each ADR states context, decision, alternatives, consequences. |
| `CONTRIBUTING.md` | Local dev setup, branch/PR conventions, test commands, doc-update expectation | A stranger can make a clean first PR. |
| `SECURITY.md` | Threat model summary, secret-handling policy, disclosure contact | Secrets policy is explicit and matches §10. |

**Enforcement.**
- Docs ship in the same PR as the code they describe.
- CI checks: no broken internal links, no committed `TODO`/`FIXME` in user-facing docs, Markdown lint clean.
- The Supervisor includes a "readability pass" as a merge gate for any doc-touching PR.
- Screenshots in README are stable, current, and representative: stale screenshots are a defect.

---

## 10. Repository Hygiene & `.gitignore` Policy

**Principle.** The repository is a clean, presentable public artifact. Anything that is *secret*, *agent-specific*, *ephemeral*, or *developer-personal* is ignored by default. Committed content must be intentional and reviewable.

**Hard-ignored (baseline `.gitignore` must include, at minimum):**

Secrets & credentials
- `.env`, `.env.*` (except `.env.example`), `*.env`
- `*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.crt`, `*.jks`
- `config/*.secret.exs`, `config/runtime.secret.exs`
- `**/secrets/`, `**/credentials/`, `*.secrets.*`
- Any file matching common token patterns (`*token*`, `*apikey*`, `*api_key*`) unless explicitly templated as `.example`
- Database files: `*.db`, `*.db-*`, `*.sqlite`, `*.sqlite3`, `*.sqlite3-*`
- Backups: `backups/`, `*.bak`, `*.dump`, `*.sql.gz`

Agent & tooling artifacts (kept out of the public repo)
- `.claude/`, `.cursor/`, `.aider*`, `.continue/`, `.codex/`, `.opencode/`, `.agent/`, `.agents/`
- `AGENTS.md`, `CLAUDE.md`, `COPILOT.md`, `SYSTEM.md`, `PROMPTS.md` at repo root (agent-facing process docs live outside the repo)
- `.phx/`, `.phx-init/`, `.phx-full/`
- Prompt logs, scratch plans, brainstorm notes: `notes/`, `scratch/`, `drafts/`, `*.local.md`
- Test run artifacts, coverage: `cover/`, `.elixir_ls/`, `_build/`, `deps/`, `doc/` (generated)

Editor / OS / local
- `.DS_Store`, `Thumbs.db`, `*.swp`, `*.swo`, `*~`
- `.vscode/` (except an optional shared `extensions.json`/`settings.json` if intentionally committed), `.idea/`, `*.iml`
- `node_modules/`, `assets/node_modules/`
- `priv/static/assets/` build output if not intentionally committed
- `.tool-versions.local`, `.mise.local.toml`, `.envrc.local`
- `tmp/`, `log/`, `*.log`

Generated & heavy assets
- `priv/static/uploads/` (user content)
- `*.psd`, `*.ai`, source design files not part of the shipped UI
- Large media >5MB unless explicitly a curated README asset

**Explicitly allowed exceptions.**
- `.env.example`: the only committed env template, with documented keys and no real values.
- Small, curated image assets used by README/screenshots, committed deliberately.
- ADRs and design docs (they *are* the portfolio).

**Enforcement.**
- Baseline `.gitignore` is created by `@phx-init` and audited by the supervisor before any sub-agent spawns.
- A pre-commit hook (via `lefthook` or `pre-commit`) runs a secret scanner (e.g., `gitleaks` or `trufflehog`) plus a check that `.gitignore` covers the required categories. Hook is opt-in for contributors but mandatory in CI.
- CI runs `gitleaks detect` on every PR; any hit is a hard fail.
- If a secret is ever committed: rotate it first, then purge history, then add a regression rule. This is documented in `SECURITY.md`.
- New files that are ambiguous (could be doc, could be agent scaffolding) default to **ignored** and escalate to the supervisor.

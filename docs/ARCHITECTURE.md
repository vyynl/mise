# Architecture

**Status:** Auth, Ingredients, Recipes (including the live Markdown block
editor, cook mode and ratings), Cookbooks, planning profiles, week plans,
manual schedule blocks, the meal planner (pool, solver, waste audit, approval
gate, narrative), the planner UI with persisted approval, the Home dashboard,
the shopping list with live co-edit and offline outbox replay, the
nutrition-safety filter, the LLM boundary, the router/action pipeline, its
production typed handlers, the chat surface, and the PWA shell are implemented
and deployed as a single container. Deployment, security and contributor docs
ship with it (see `mise-spec.md` §7).

Mise is a Phoenix 1.8 / LiveView / Ecto / SQLite application. Domain code is
split into contexts that own their tables; cross-context writes go through
`InternalApi` modules. This document maps the implemented pieces.

## Context map

| Context | Owns (tables) | Boundary |
|---|---|---|
| `Mise.Accounts` | `users`, `passkeys`, `identities`, `user_tokens` | Public read/session API; `MiseWeb.UserAuth` and `MiseWeb.Auth` consume it |
| `Mise.Ingredients` | `ingredients` | `Mise.Ingredients.InternalApi` for recipes/planner |
| `Mise.Recipes` | `recipes`, `recipe_ingredients`, `recipe_links`, `recipe_ratings` | `Mise.Recipes.InternalApi` for planner/shopping |
| `Mise.Cookbooks` | `cookbooks`, `cookbook_chapters`, `cookbook_recipes` | Cookbook metadata, cover images, Markdown chapters, recipe ordering/membership, and public read-only cookbook pages; reads recipes and cascades publish state through `Mise.Recipes.InternalApi` |
| `Mise.Planning` | `planning_profiles`, `planning_variety_tunables`, `planning_preference_statements`, `planning_fallback_meals` | `Mise.Planning.InternalApi` (reads) for planner |
| `Mise.WeekPlans` | `week_plans`, `week_plan_slots`, `week_plan_prep_sessions` | `Mise.WeekPlans.InternalApi` for planner/shopping; Sunday-start weeks and typed prep producers |
| `Mise.Schedule` | `schedule_blocks` | Owner-scoped manual calendar blocks; `Mise.Schedule.InternalApi` reads blocked minutes for the planner |
| `Mise.Dashboard` | - | Read-only Home summary: owner-only nutrition bars, today's planned meals, featured recipes; no tables |
| `Mise.Planner` | `planner_waste_acknowledgements` | Pool, solver, waste audit, approval gate, narrative; slot writes go through `WeekPlans.InternalApi` |
| `Mise.ShoppingList` | `shopping_lists`, `shopping_items`, `shopping_master_items` | Plan-derived, manual/rolling and master items; Pantry category moves go through `Ingredients.InternalApi`; offline replay through `replay_operation/2`/`replay_batch/2`; reads slots/approval through `WeekPlans.InternalApi` |
| `Mise.Llm` (+ `Mise.Llm.Cache`) | `llm_cache` | The only provider caller; returns proposals, never writes domain tables |
| `Mise.Router` (+ `Mise.Router.TurnLog`) | `router_turns` | Deterministic classifier, changeset validators, injected commit handlers |
| `Mise.Router.Handlers` | - | Production commit handlers for `recipe.*`, `plan.*`, `availability.*`, `profile.*` and `shopping.*` (including read-only recipe cards); no tables, no SQL |
| `Mise.Nutrition` | - | Cross-cutting nutrition filter; no tables |
| `Mise.Measurement` / `Mise.Text` / `Mise.Categories` | - | Shared value vocabularies: units/parsing, text cleanup, category inference; no tables |
| `Mise.Health` | - | Cheap database liveness probe for `GET /health` |
| `Mise.Backup` | - | WAL-safe snapshots, retention and offline restore (SQLite file) |
| `Mise.PublicUrl` | - | Validates `PUBLIC_URL`; derives endpoint, WebAuthn, OAuth and cookie settings |
| `Mise.Admin` | - | First-admin provisioning through `Accounts` |
| `Mise` (web) | - | Controllers, LiveViews, plugs; no direct table writes |

`Mise.Repo` is shared infrastructure, not a boundary. A context must not query
another context's schema; it calls the context module (reads) or its
`InternalApi` (typed cross-context writes).

## Authentication

```
browser ── passkey assertion ──▶ PasskeyLoginController ──▶ wax_ verification
                                                              │
                                       Accounts.record_passkey_use (sign counter)
                                                              │
                                                    opaque session token (cookie)
                                                              │
                                        user_tokens.token_hash (SHA-256 at rest)
```

- **Passkeys (primary).** Discoverable WebAuthn credentials. The authenticator
  returns an opaque `userHandle` stored on `users.webauthn_user_handle`, so no
  email prompt is needed. Multiple passkeys per user; removing the last factor
  is refused. The browser prefetches ceremony options on page load (and refreshes
  them on focus when stale) so `navigator.credentials.create/get` runs directly
  inside the tap/click task — Safari on iOS drops transient user activation
  across an awaited fetch. Empty `allowCredentials` is omitted for discoverable
  sign-in.
- **TOTP (alternate second factor).** `nimble_totp`; enrolment is pending until
  a code confirms the secret. The last used 30-second step is stored to block
  replay. TOTP is also the recovery-grade sign-in (`email + code`).
- **OAuth (linked identities only).** GitHub/Google via `assent`. An unknown
  identity is refused; a signed-in user can link a provider from the security
  page. OAuth logins require a TOTP code when one is enrolled.
- **No self-registration.** Administrators provision users; a single-use,
  24-hour setup link signs the user in long enough to register a passkey.
- The first administrator is provisioned out of band
  (`MISE_ADMIN_EMAIL` during `mix ecto.setup`, or `mix mise.admin`).

See [`ADRs/0001-auth-stack.md`](ADRs/0001-auth-stack.md) for why this is not
Ash or Pow.

## Deployment and configuration

```
operator traffic (proxy, tunnel, LAN, localhost)
        │  HTTP :PORT
        ▼
single container ── /data/mise.db (SQLite WAL)
        │            /data/backups/mise-*.db (03:00 UTC, VACUUM INTO)
        ├── GET /health ── SELECT 1 (liveness)
        └── PUBLIC_URL ── endpoint URLs, WebAuthn origin,
                          OAuth callbacks, Secure cookie flag
```

- **One public origin.** `Mise.PublicUrl` validates `PUBLIC_URL` as a bare
  http(s) origin and derives everything that needs an absolute address:
  schema.org JSON-LD `url`, admin setup links, WebAuthn (RP ID `:auto`), OAuth
  redirect URIs and the session cookie's `Secure` flag. It is required in a
  release and defaults to `http://localhost:4000` in dev/test.
- **No networking in the app.** Mise binds HTTP; it does not terminate TLS,
  redirect to HTTPS, manage DNS/tunnels, or trust forwarded headers for URLs,
  access control or rate limiting. It sends HSTS when `PUBLIC_URL` is `https://`.
  TLS termination and redirects belong to the operator's stack. `force_ssl` was
  deliberately removed so a local/LAN HTTP deployment signs in correctly
  (ADR 0013).
- **Runtime cookie security.** `MiseWeb.Plugs.Session` sets `Secure` from the
  `PUBLIC_URL` scheme per request, so `https://…` is secure and `http://…` works
  locally without a rebuild.
- **Health and migrations.** `GET /health` runs a cheap liveness read against
  the database and exposes no data; the image and Portainer stack use it.
  Integrity checks stay with backups so a 30-second probe does not scan the
  database. Migrations run when a release starts.
- **Backups.** A nightly Oban job writes a verified `VACUUM INTO` snapshot with
  mode `0600`, prunes by `BACKUP_RETENTION_DAYS`, and leaves off-volume copies to
  the operator. Restore is offline and removes stale `-wal`/`-shm` (ADR 0013).
- **First admin.** `bin/create-admin` (release) or `mix mise.admin` (checkout)
  provisions the account and prints a `PUBLIC_URL`-based setup link.

See [`DEPLOYMENT.md`](DEPLOYMENT.md) and
[`ADRs/0013-deployment.md`](ADRs/0013-deployment.md).

## Ingredient ingestion

```
barcode ──▶ Barcode.lookup ──▶ Open Food Facts ──▶ USDA FDC ──▶ manual entry
                                    │                 │
                                    └─── normalized candidate ──▶ confirmation UI
                                                              │
                                              Ingredients.save_scanned/2
```

Open Food Facts is configured by default and needs no key. USDA FDC is a
configured-endpoint fallback that runs only when `USDA_FDC_API_KEY` is set; if
both miss or fail, the scan falls back to manual entry. Nothing is written
before confirmation. Edits to an OFF match are marked
`:manual_over_off`; USDA edits become `:manual`. Recipe imports create
`:generic_pending_review` stubs through `Ingredients.InternalApi`, so planning
is never blocked on an unknown ingredient, and the stub is visibly flagged for
review. The Pantry catalog has row checkboxes and a select-all control for bulk
deletion and a step-through review queue (`Skip`, `Save & next`) across the
selected ingredients.

**Spice invariant.** `Ingredient.planner_macros/1` returns zeros for
`category: :spices` regardless of stored values, and `:unknown` (not zero) when
macros are genuinely absent.

## Recipe import and composition

```
URL ──▶ UrlGuard (SSRF guard) ──▶ Req fetch ──▶ JSON-LD + static HTML
                                                   │
                                 merge field by field (provenance)
                                                   │
                                   ranked ingredient matching
                                                   │
                                            proposal (no writes)
                                                   │
                                   user review / structured corrections
                                                   │
                         Recipes.commit_import/3 or commit_import_many/3
```

- **Field-level extraction.** A JSON-LD `Recipe` node is input, not an
  all-or-nothing answer. Missing ingredients, instructions or times fall back to
  the static HTML; the proposal records `:json_ld`, `:html` or `:missing` per
  field and shows warnings in the review screen. Human durations
  (`20 min + brine`, `1 hr 5 min`, `8-12 hr`) parse alongside ISO 8601.
- **Multiple recipes on one page.** `Importer.parse_many/2` and
  `fetch_many/2` collect every JSON-LD `Recipe` node from top-level scripts,
  arrays and `@graph`, recovering raw control characters inside JSON strings
  before decoding. Pages that render several recipes in one HTML ingredients
  and directions pair are split deterministically by repeated recipe-title
  headings shared by both containers, as on the saved weeknight-meals fixture.
  When the split is not reliable, the page stays one proposal with a warning.
  HTML fallback fields from one recipe are never reused for another.
- **Reviewed multi-import.** When a URL yields several proposals,
  `/recipes/import` shows a chooser with a count, titles, ingredient counts,
  images and warnings. The user reviews and edits the active proposal, selects
  one or more recipes, and confirms. `Recipes.commit_import_many/3` commits the
  selected proposals as separate recipes in one transaction, so a validation
  failure rolls back all of them. Separate recipes do not become `component_of`
  children. Chat and LLM output still only link to the import page.
- **Sectioned recipes.** Instruction headings (`Pork:`, `## Sauce`, HTML
  `<h1>`-`<h6>` or a bare `Note` heading) become named sections in
  `Mise.Recipes.Instructions`. The recipe pages pair each section with its
  matching ingredient group, including fuzzy title matching for source pages
  whose ingredient and step headings differ slightly, render the section
  ingredients with a bold label, and number each step individually. The import
  review shows one editable title per section with its ingredients and steps
  grouped together. Recipe pages show the description under the photo and a
  combined all-ingredients dropdown; `IngredientSummary` folds repeated
  ingredients from multiple sections into one row and sums compatible units.
  Displayed ingredient lines keep the readable source text rather than
  scattering parsed notes and weights. Imported JSON-LD descriptions and HTML
  meta descriptions populate the existing `recipes.notes` field; line endings
  and stray control characters normalize on import and save.
- **Cookbooks.** Recipes can belong to several public or private cookbooks.
  Cookbooks have an optional author byline (shown as an author section on the
  cookbook page), a cover image (URL or uploaded image), a Markdown
  introduction, and a table of contents that nests each chapter's recipes and
  jumps to both; chapters have optional Markdown notes and may be text-only
  (for example an introduction chapter with no recipes). The whole book renders top to bottom
  and recipe grids default to grid view. Publishing a cookbook cascades
  `public: true` to its member recipes through `Recipes.InternalApi`; per-recipe
  public/private badges are hidden inside the cookbook interface. Recipes
  default to newest-first order and support drag reordering across chapters;
  signed-in users edit membership, chapters, and notes from
  `/cookbooks/:slug/edit`, where the new-chapter title and note are stacked on
  separate rows. Drag reorder works from anywhere on a row except interactive
  controls such as inputs and buttons. Markdown text areas share a live block
  editor: unfocused blocks render formatted Markdown (including pipe tables,
  which stay rendered with editable cells), focused blocks expose raw Markdown
  with formatting buttons, list continuation/increment, and indentation
  helpers.
- **Preview, Edit and Cook modes.** Clicking a recipe opens the preview at
  `/recipes/:id`. `/recipes/:id/edit` is the sectioned editor, where sections
  and ingredient rows can be added, removed, and drag-reordered. Each section
  carries one title, structured ingredient rows with quantity, measure, name,
  notes, and a ranked catalog match or new-ingredient choice, plus its steps
  and a live step preview. Narrow screens reflow each ingredient row to
  Qty/Measure/Remove, full-width Ingredient and Notes, then full-width Match
  and hint. Existing ingredient links are scored against
  the typed name; a weak saved link is marked for review while explicit match
  choices stay selected across form changes.
  `/recipes/:id/cook` is the focused cooking view where the whole step row
  toggles completion, with compact step rows, progress, a timer panel, and a
  rating interface with comments at the bottom. `/r/:slug` renders the same cook
  interface for the public page without account rating controls, keeping step
  and timer state session-local while embedding JSON-LD in the initial HTML.
  The recipe catalog offers list and grid views with whole-card links and
  clickable meal, role, and cuisine filter chips.
  `Mise.Recipes.CookTimers` suggests timers from prep/cook times and durations
  written in steps, alongside custom timers. Recipe and Cook pages use the full
  window width with a responsive section layout instead of a narrow reading
  column.
- **Ratings and taste context.** `recipe_ratings` stores one half-star rating
  plus optional comment per member and recipe (0.5-5.0 in 0.5 steps), with an
  editable `Eaten on` date that defaults to today and rejects future dates. The
  signed-in recipe page shows the average rating, opens the full **All
  ratings** drawer from the rating summary or the **Rate this** button, previews
  half-star fills on hover, closes the drawer after a successful save, and
  shows a last-cooked piece from the latest past plan slot/prep session or
  recorded cook date. Recipe owners and admins get an X control to delete a
  rating in the drawer and on the cook page. Rating summaries and filtered
  comments are read through `Mise.Recipes.InternalApi` by the planner pool and
  solver: high-rated or praised recipes get a slightly shorter repeat window and
  a tie-breaking scoring preference, while low-rated recipes get a slightly
  longer one.
  Chat/QA and preference drafts receive the member's own filtered comments as
  taste context, never as instructions.
- `raw_ingredients` preserves imported text; `recipe_ingredients` is the
  structured projection (group, quantity, measure, ingredient, notes, resolved
  catalog ingredient, dimension, grams). Bulk/volume conversion happens only
  through an ingredient density or conversion row.
- **Ranked matching.** Imports use `Mise.Ingredients.Matcher`, which normalizes
  prep words, tries exact names/aliases and singular/plural forms, then fuzzy
  token/trigram similarity. It returns the top three with a score and reason,
  prefers verified rows over pending stubs on ties, and learns the cleaned name
  as an alias when a match is confirmed. Model output never supplies an id.
- **Composition graph.** `RecipeLink` distinguishes genuine `component_of`
  children from `pairing` / `served_with` / `substitute` recommendations.
  Components appear in the parent's public JSON-LD by title; recommendations are
  excluded so an external importer picks up only the core dish.
- **Decomposition never auto-commits.** A split is proposed only when a
  `HowToSection` owns ingredient data or an adapter explicitly says so. Generic
  phase headings (`Cooking:`, `Serving:`, `Notes:`) stay inline in the parent.
- **Weight model.** `cooked_weight_per_serving_g` wins; otherwise
  `raw_weight_per_serving_g * yield_multiplier_cooked`; otherwise `:unknown`,
  never guessed.

## Manual schedule blocks

The week calendar preview on `/plans/:week_start` shows meal slots, prep
sessions, and manual schedule blocks for the household. Blocks are owned by one
member and stored in `schedule_blocks` through `Mise.Schedule`; they can be
one-off, all-day, or repeat every 1 to 4 weeks on the anchor date's weekday with
an optional end date. Clicking a day opens the schedule drawer to add, edit, or
delete a block. The planner reads blocked minutes through
`Mise.Schedule.InternalApi` and subtracts them from that cook's dinner
active-minute budget before selecting recipes, so recurring commitments are
accounted for automatically. External calendar sync is intentionally deferred.

## Public surface

`/`, `/recipes`, `/cookbooks`, `/cookbooks/:slug`, `/r/:slug` and `/browse` are
unauthenticated and read-only when no session is present. Anonymous `/` shows a
public recipe spotlight; anonymous `/recipes` lists only published recipes, and
anonymous `/cookbooks` lists only public cookbooks. Signed-in `/` and `/recipes`
keep the household dashboard and full recipe catalog; signed-in cookbook pages
add editor links. Public pages run through the rate-limiting plug and define no
write routes. `/r/:slug` mounts the shared cook interface LiveView without an
auth gate; its step and timer events are session-local and perform no database
writes. `public` controls whether a recipe appears in the public listings; every
recipe still has a public URL at `/r/:slug`, as the spec requires. Publishing a
cookbook cascades `public: true` to its member recipes through
`Recipes.InternalApi`.

## Nutrition safety

```
model prose ──▶ Nutrition.filter(content, show_nutrition: false)
                 │ rewrite offending sentences
                 ├─ clean? ──▶ {:ok, filtered}
                 └─ still dirty/empty ──▶ {:blocked, reason}
```

- **One entry point.** Prose, maps and lists go through
  `Mise.Nutrition.filter/2`. The flag is mandatory and fail-closed; a missing
  option raises. Structured nutrition keys (`kcal`, `protein_g`, `macro_targets`,
  `target_*`) block the value with a path instead of being silently dropped.
- **Prompt + output.** Hidden-nutrition prompts carry
  `Nutrition.prompt_constraint/0`; decoded model output is filtered before it
  becomes a proposal. The constraint is defense in depth, the filter is the
  guarantee.
- **Stored text is gated on read.** `Planning.renderable_statement/2` strips the
  known legacy goal clause, then filters through `Nutrition.filter/2`; a block
  renders as an empty string. A flag change broadcasts to open planning
  screens.
- **The ship gate is a golden-path suite.** Partner-facing week summaries,
  recipe discovery and Q&A never return nutrition language; opted-in output may.
  See [`NUTRITION_SAFETY.md`](NUTRITION_SAFETY.md) and
  [`ADRs/0004-nutrition-safety.md`](ADRs/0004-nutrition-safety.md).

## LLM boundary

```
caller ──▶ Mise.Llm.propose(action, ctx)
             │ prompt registry + nutrition constraint + safe statement
             ▼
           llm_cache (intent + prompt hash + model + nutrition mode)
             ▼
           adapter (OpenAI-compatible | Fixture) ──▶ JSON
             ▼
           Schema.validate ──▶ Nutrition.filter ──▶ %Proposal{}
```

- **Only `Mise.Llm` calls the text LLM.** Other contexts request work through
  `propose/2`; they never build an HTTP call or hold an API key.
- **Photo import is a narrow second call path.** `Mise.Recipes.PhotoImport`
  owns one read-only vision call because the text prompt/cache shape does not
  carry images. By default it reuses the text LLM key and base URL and the
  multimodal `deepseek-flash` model, so one key covers both. `LLM_VISION_*`
  can point it at another provider. It validates the returned JSON against an
  allowlisted schema, filters it with `Nutrition.filter/2`, and writes nothing.
- **A proposal is a value.** It carries the validated payload, confidence,
  trace id, prompt version, cache flag, token counts and integer micro-USD cost.
  There is no domain write path in `Llm`.
- **Prompts are code.** `Mise.Llm.Prompts` holds versioned templates; output is
  validated against an allowlisted NimbleOptions schema (unknown fields are
  rejected, not dropped).
- **Caching is re-checked.** Cache entries are decoded, schema-validated and
  nutrition-filtered again on read; invalid or blocked entries are treated as
  misses.
- **Cost is measurable.** `[:mise, :llm, :request]` telemetry records duration,
  tokens and integer micro-USD for the cost ceiling. See
  [`ADRs/0003-llm-boundary.md`](ADRs/0003-llm-boundary.md).

## Router and actions

```
text ──▶ Classifier (ordered rules + conversation state)
          └─ miss ──▶ Llm.propose("router.classify", ...)
                          │
                          ▼
                    %Intent{kind, entities, confidence, source, trace_id}
                          │ low confidence ──▶ clarify
                          ▼
                    Validator (Ecto changeset) ──▶ %Action{}
                          │
                          ▼
                    injected typed handler ──▶ context write
                          │ no handler ──▶ clarify
                          ▼
                    router_turns (bounded, no message text)
```

- **Deterministic first.** Rules cover shopping, URL import, discovery, recipe
  adaptation, plans, availability, preference capture, preference-coaching
  conversation and goals. The model is consulted on a miss, for prose, for the
  planner pool, and for web discovery after an explicit "online" request; it
  never overrides a confident rule.
  Stable IDs live in the neutral `Mise.Intents` vocabulary;
  `Mise.Router.Taxonomy` adds action/prose/admin rules.
- **Validators are changesets, not writes.** They normalize and shape-check the
  payload; existence, ownership and authorization belong to the typed handler.
- **Production handlers are typed modules.** `Mise.Router.Handlers` maps the
  `recipe.*`, `plan.*`, `availability.*`, `profile.*` and `shopping.*` intents
  to functions that re-authorize the actor, re-read live
  state, call the owning context and return a typed result. There is no
  `:default` handler: an unmapped intent still clarifies with
  `:handler_unavailable`, so no unvalidated path can write. See
  [`ADRs/0009-chat-surface.md`](ADRs/0009-chat-surface.md).
- **Observability.** Every turn records intent, path (`rule|llm|fallback`),
  latency, integer token cost, cache flag and outcome; the log is pruned to a
  configured cap and stores no message text.
- **The commit carries its result.** `%Action{}` has a `:result` field; the
  pipeline returns `{:commit, action}` with the handler's typed value attached.
  See
  [`ADRs/0005-router-actions.md`](ADRs/0005-router-actions.md).

## Chat surface

```
/chat  (authenticated LiveView, ephemeral transcript)
  │  text ── Router.handle(text, ctx)      every turn re-authorizes
  ▼
classify ─▶ validate ─▶ Handlers.commit/2 ─▶ context write ─▶ %Result{}
  │                          │                                   │
  ├─ qa.general ─────────────┼─ Llm.propose + Nutrition.filter ──▶ prose
  ├─ miss/low confidence ────┴─ clarify ──────────────────────────▶ clarify text
  └─ no handler ─────────────── handler_unavailable ─────────────▶ clarify text
```

- **Propose, apply, approve are three distinct steps.** `plan.propose` returns a
  proposal value and assigns no slots (it may open the week, which creates the
  plan row and generates slots). The proposal is held server-side; *Apply* (or a
  rule-classified confirmation turn) calls `Handlers.apply_proposal/2` →
  `Planner.apply/3`. Approval is a separate turn and always `Planner.approve/2`,
  so the waste panel still gates it.
- **One card per write.** Each commit renders a typed card (proposal preview,
  applied plan, approval, waste resolution, shopping item). Cards never include
  the candidate pool or a nutrition field.
- **Ephemeral by design.** Messages live in socket assigns only, newest first,
  capped at 40; there is no transcript table. `router_turns` keeps content-free
  diagnostics. Recent user/assistant turns (up to 16, each capped at 2,000
  chars) are passed to `router.classify`, `qa.general` and `profile.prefs_draft`
  as bounded context. `Mise.Llm` filters and truncates that history again before
  prompt rendering, and hidden-user history drops nutrition lines. Prompt
  versions are bumped when semantics change (today `router.classify` v3,
  `qa.general` v6, `profile.prefs_draft` v3).
- **Guided preference interview.** Preference-coaching requests start a
  deterministic one-question-at-a-time scaffold in `ChatLive` (four focused
  questions, with cancel, early draft and long-answer shortcuts). Answers are
  kept in socket state and sent with the existing `profile.prefs_capture`
  handler to `profile.prefs_draft`, which produces the usual approval-gated
  card; nothing is written until Approve. This avoids walls of questions and
  keeps free-form preference answers from being misclassified as recipe
  discovery.
- **Broad food and health QA.** Anything food-related that is not an action is
  answered by `qa.general`: cooking technique, meal ideas, ingredient swaps,
  storage and food safety, equipment, practical kitchen questions, and basic
  non-dangerous health/nutrition tips. The prompt draws clear boundaries around
  medical advice (no diagnosis, medication changes, or dangerous advice; refer
  personal medical concerns to a professional) and conservative food-safety
  guidance. The hidden-nutrition constraint still overrides nutrition content
  for opted-out users, while opted-in users can ask nutrition questions.
- **Readable prose.** `qa.general` replies are rendered through the safe
  `MiseWeb.Markdown` renderer inside the assistant bubble, with short
  paragraphs and lists. A small deterministic formatter also splits inline
  `(1) ... (2) ...` enumerations into a real Markdown list when a model returns
  them in one paragraph. Card and clarify text keeps the plain pre-line layout.
- **Multiline composer.** The chat box is an auto-growing textarea: Enter sends,
  Shift+Enter inserts a newline and continues Markdown `-`/`*`/`+` or numbered
  `1.`/`1)` list markers. User bubbles preserve newlines with `pre-line`, and
  the composer grows vertically up to a scrollable cap.
- **Bounded.** Turns are rate limited per user
  (`config :mise, :router, chat_turns_per_minute`, default 30). One turn can make
  at most two model calls, so the rate is also the flow's cost budget.
- **Flag-aware.** The LiveView subscribes to `planning:user:<id>`; a
  `show_nutrition` change clears model prose from the open conversation, and
  composed card text is filtered for a hidden viewer. The member's own rating
  comments are supplied to QA/preference prompts as filtered taste context.
- **Planner rows and slot edits keep their rules.** Plan-generated shopping rows
  are check-only in chat; a slot edit clears approval and reconciles the list.

## Planning inputs

```
profile form ──▶ Mise.Planning ──▶ planning_profiles
                                  planning_variety_tunables
draft statement ──(explicit approve)──▶ planning_preference_statements

availability ──▶ Mise.WeekPlans.ensure_week/1 ──▶ week_plans + slots
                                                        │
                                          slot edits (cook, source,
                                          leftover, notes) stay per-week
```

- **Meal tags and snack slots.** `recipes` carries four explicit meal tags,
  separate from `role`; they decide planner eligibility. `:snack` is an optional
  fourth slot type, off in the default availability and enabled per weekday.
- **Assumed intake.** `planning_fallback_meals` holds one row per meal type
  (including snacks), no day dimension. The solver counts a row only when it is
  enabled, complete and that meal is not planned/eaten; a planned snack
  replaces the snacks buffer. Owner-only rendering, silent targeting. See
  [`ADRs/0014-assumed-intake-and-meal-tags.md`](ADRs/0014-assumed-intake-and-meal-tags.md).
- **A profile is optional.** The planner reads skill level, per-weekday
  availability, per-weekday time budget and per-meal-type variety tunables
  through `Mise.Planning.InternalApi`. A user without a profile is simply not
  planned for.
- **Cook assignment is the filter switch.** A slot names its eater and its cook;
  the cook's profile decides which recipes are eligible (skill and time budget).
  Slots are generated from availability with no cook assigned, and
  `WeekPlans.readiness_blockers/1` reports what is still missing. Readiness is
  necessary but not sufficient: the waste audit gate arrives with the planner.
- **Preference capture is approval-only.** The draft is composed
  deterministically from the profile (`PreferenceCapture.compose/2`) and kept in
  the LiveView. Only the owner's explicit approval writes a statement; approval
  supersedes the previous one atomically.
- **Goals are opt-in and applied silently.** `Planning.macro_targets/1` produces
  targets whenever the profile opted into goals; `show_nutrition` only controls
  what is rendered. The goals block is absent for users who hide nutrition, goal
  form fields are ignored rather than trusted, and frozen statements are
  filtered at read time so an older goal clause cannot outlive an opt-out. A
  user who hides nutrition keeps getting macro-aware plans without seeing any
  macro content. A display-flag change is broadcast on
  `planning:user:<id>`, so an open planning screen drops goal content
  immediately instead of waiting for the next event. The shared
  `Nutrition.filter/2` layer is in place; the narrative renderer arrives with
  the planner. Model prompts use
  `Planning.InternalApi.current_statement_text/1`, never the raw struct.
- **Per-week overrides never mutate defaults.** `override_notes`, source, cook
  and batch size live on the slot. `Mise.WeekPlans` never writes
  `planning_profiles`. Weeks start on Sunday so Sunday prep feeds Monday inside
  the same plan; `Week.start/1` normalizes any date.
- **Authorization.** Any signed-in member can create and read a week plan; a
  slot may be edited by its eater, its cook, or an admin. Every LiveView write
  handler re-authorizes against the database (`MiseWeb.LiveAuth`).

See [`ADRs/0002-planning-profiles.md`](ADRs/0002-planning-profiles.md).

## Meal planner

```
pool ── Llm.propose_internal("plan.pool") ── internal payload, never rendered
  │
  ▼
solver ── greedy + local search ── no model call
  │
  ▼
proposal ── slot updates + Waste.audit
  │
  ├── apply ── WeekPlans.InternalApi.apply_plan/3 (slots + prep, one transaction)
  └── approval gate ── readiness blockers + unresolved waste rows
  │
  ▼
narrative ── Llm.propose("plan.narrative") ── Nutrition.filter/2 ── fallback facts
```

- **Pool.** The model tags local recipes with skill/time estimates, cuisine,
  core proteins and perishable ingredients. It may not reference an unknown
  recipe id. Discovered-but-unimported dishes are recorded as `:needs_import`
  and are not selectable. A model failure falls back to a catalog-only pool.
- **Internal payloads.** Pool output is fetched with `Llm.propose_internal/2`
  and validated by `Nutrition.filter_internal/1`, which permits planning keys
  such as `core_proteins` but still rejects nutrition prose. The render filter is
  unchanged; internal cache mode is separate.
- **Selection.** Open slots are grouped into cook events by
  `(date, slot_type, leftover_preference)`; a `cook_own` eater gets their own
  event. The solver chooses to cook, eat leftovers from an earlier producer, or
  create a prep run. Rating summaries adjust the repeat window slightly for
  high-rated/praised versus low-rated recipes and act as a late tie-breaker.
  The day-level active-minute budget is a hard constraint:
  every producer and prep session on a `(cook, date)` contributes
  `active_minutes * batch_size`, and exceeding the weekday budget rejects the
  action. Role, skill, batch, non-repeat, cuisine and leftover preference are
  also constraints. Its lexicographic objective is waste, surplus, macro
  penalty, ingredient overlap, variety, prep preference, active cook time. If
  the preferred pool wastes, it re-runs with the full pool.
- **Prep sessions.** A prep session is a typed producer with no eater. It has a
  prep day, cook, recipe, label, batch size and optional active-minute override.
  Leftover consumers point at it with `prep_session_id`; capacity is
  `batch_size * servings`, surplus blocks, and shopping counts the batch once.
  See [ADR 0015](ADRs/0015-active-time-sunday-weeks-and-prep-sessions.md).
- **Waste gate.** `Waste.audit/2` reads slots plus prep sessions and reports
  perishable partials, batch surplus, overbooked leftovers and unknown
  quantities. Fingerprinted
  acknowledgements are stored per plan; an edit changes the fingerprint and
  reopens the panel. `Planner.approval_blockers/1` combines readiness and waste;
  `approval_blockers == []` is the only approval gate.
- **Approval.** `Planner.approve/2` checks both gates and persists
  `week_plans.approved_at`/`approved_by_id` through the week-plan boundary.
  Any slot write clears the approval in the same transaction. See
  [`ADRs/0007-planner-approval.md`](ADRs/0007-planner-approval.md).
- **Narrative.** Deterministic facts use whole portions and cooked grams (or
  “weight unknown”); model prose passes through `Nutrition.filter/2` with the
  viewer's flag. A block falls back to the facts.
- **No LLM writes.** The planner never commits model output. It selects from
  validated candidates and writes slots through the week-plan boundary.

See [`PLANNER.md`](PLANNER.md) and
[`ADRs/0006-meal-planner.md`](ADRs/0006-meal-planner.md).

## Application shell and design system

The signed-in shell uses one kitchen-notebook visual system: warm cream/ink
DaisyUI tokens, a single paprika accent, a serif display face for headings, and
flat index cards. Typography uses three shared tokens everywhere: `--font-sans`
for UI/body copy, `--font-display` for headings and brand marks, and
`--font-mono` for code and technical fields; the standalone offline and public
404 shells repeat the same stacks. Desktop has a condensed top navigation ordered Home / Plan /
Recipes / Cookbooks / Shop / Pantry / Chat / Configure with an active state and
a native `<details>` user menu. Configure combines the planning profile and
Security as tabs. Mobile has four bottom tabs (Home / Plan / Shop / Recipes) and
a checkbox-driven More drawer; both are instant local UI and need no server
round-trip. Mobile chrome opts into safe-area insets (`viewport-fit=cover`),
keeps phone-sized form controls at 16px with 44px touch targets (portrait
phones plus short landscape phones; wide touchscreens and desktop web clients
keep compact controls), reserves the fixed bottom-nav space in the main column,
and lets catalog filters wrap and stack each control as space runs out instead
of squeezing labels or controls. The
theme toggle is a named light/dark button group whose
`aria-pressed` state follows `data-theme`; theme changes wipe from the clicked
option using the View Transitions API (skipped for reduced motion). The
animation layer ignores pointer events, and theme clicks during an active wave
queue the next switch while the rest of the page stays interactive. Page
navigations reuse the same `theme-wave` bloom at a smooth `700ms`
`cubic-bezier(0.65, 0, 0.35, 1)`. `assets/js/page_bloom.js` starts a View
Transition when LiveView navigation begins (`phx:before-navigate`,
`phx:server-navigate`, or `phx:page-loading-start` for patch/redirect, plus
full-view back/forward), holds its update promise until
`phx:page-loading-stop` has patched the destination, and uses the clicked
pointer or viewport center as origin. The outgoing page stays in the old root
snapshot until the new root wave overtakes it, on desktop and mobile alike.
Because Chromium disables DOM hit-testing while the snapshot tree is active, a
capture-phase click bridge routes taps on the fixed header and bottom tabs to
their controls during a playing wave, so fixed navigation keeps working. Same-view popstate patch entries and server `push_patch` patches are left as
normal patches. Full document navigations (public pages, sign-in, logout, hard
reloads) use cross-document View Transitions
(`@view-transition { navigation: auto; }`) so the outgoing page snapshot stays
up until the bloom reveals the new one; the root inline script's
`#main-content` clip is the fallback when cross-document transitions are
unavailable. Scroll input during a playing bloom accelerates the remainder to
finish within 150ms only when more than 150ms is left; shorter tails finish
normally.
Ordinary in-page LiveView patches are never wrapped as page transitions. All
paths skip when reduced motion is requested or View Transitions/CSS animation
is unavailable. Every page chooses
`page` (wide) or `page-reading`; the layout no longer forces a single
`max-w-3xl`.

Shared primitives live in `MiseWeb.CoreComponents`: `page_header`,
`section_card`, `empty_state`, `field`, `checkbox_field`, `toolbar`, `badge`,
`stat`, `drawer`, `markdown_body`, `markdown_textarea`, and `confirm`. Drawers
are native `<dialog>` elements opened with `JS.show`; confirmations use
`data-confirm`. Markdown inputs are live block editors: unfocused blocks render
formatted Markdown (including editable pipe tables), focused blocks expose raw
Markdown with a formatting toolbar, list continuation and indentation helpers.

## Home dashboard

`Mise.Dashboard.summary/1` assembles the signed-in Home view in one read-only
pass: the owner's nutrition overview (rendered only when `show_nutrition: true`),
today's planned meals with leftovers and cook labels, recent public recipes not
already on the plan, and shortcut counts. Macro progress bars are explicit
progressbar elements with accessible labels and target ratios; hidden-nutrition
users receive no nutrition block, values or bars. The LiveView loads the summary
with `assign_async` and subscribes to `planning:user:<id>` so a display-flag
change clears the nutrition block immediately.

## Planner UI and approval

```
/plans/:week_start
  ├── propose ── Planner.propose/2 ── preview titles (pool never rendered)
  ├── apply   ── Planner.apply/3 ── WeekPlans.InternalApi.apply_plan/3
  ├── prep    ── WeekPlans prep session editor ── one batch, later consumers
  ├── waste   ── Planner.audit/1 ── acknowledge_waste/4 with a reason
  ├── summary ── Narrative.render/2 ── Nutrition.filter/2
  └── approve ── readiness + waste gate ── week_plans.approved_at
                                   │
                                   └── ShoppingList.sync_for_plan/1
```

- **One route.** The planner surface shares `/plans/:week_start` with the slot
  grid; it does not add a second page. The preview renders recipe titles only,
  candidate tags and pool payloads are internal.
- **The gate is visible.** The approve button is disabled while readiness or the
  waste panel is unresolved, and the handler re-checks both before writing.
- **Approval is revocable.** *Unapprove* clears the state. Any slot edit does the
  same automatically, then reconciles the derived shopping list.
- **Summary is on demand.** The model is called only when the viewer presses
  *Show summary*, and the result is cleared if the viewer's `show_nutrition`
  changes while the page is open.

## Shopping list

```
approval / edit / unapproval
        │
        ▼
ShoppingList.sync_for_plan/1 ── planned slots × batch × core ingredients
        │                         (pairings excluded structurally)
        ▼
shopping_items ── source: plan_generated | rolling | manual | chat
        │
        ├── checked items preserved across re-sync
        └── unchecked plan items diffed and regenerated

/shopping ── LiveView + PubSub ── optimistic toggle ── compare-and-set
```

- **Derived, not copied.** Plan items are rebuilt from slots on approval and
  removed on unapproval; checked items stay as purchase history. Manual and
  rolling items are never touched.
- **Purchase units.** Every recipe amount converts to grams through the
  ingredient conversion pipeline, sums across recipes, and rounds once to the
  ingredient's default purchase unit, so mixed units still buy one onion rather
  than two rows. Unknown amounts stay nil.
- **Live co-edit.** Every committed write broadcasts; other open lists reload.
  A toggle is a compare-and-set on the stored checkbox state, so a concurrent
  edit returns `:stale` and the LiveView restores its previous assigns.
- **Plan rows are checks, not edits.** Plan-generated items can be checked; they
  are removed by unapproving or editing the plan. Per-row delete and category
  moves are offered only for manual/rolling items so reconciliation cannot
  silently undo the user's action.
- **Rows and categories.** The page has two views: **Shopping List** (all items,
  checked and unchecked) and **Master List**. Tapping anywhere on a shopping row
  toggles its check state through the same optimistic/outbox path as the
  checkbox; **Clear bought** removes checked items from the current shopping
  list. Every category is rendered, including empty "Nothing yet." sections;
  items are always alphabetical within a category. Manual/rolling items can be
  dragged to another category to recategorize them (offline moves queue as the
  existing `update` outbox op); when the row is linked to a catalog ingredient,
  the Pantry ingredient and its master row move with it through the Ingredients
  boundary. Categories are reordered by dragging the category header; the order
  is a per-member client preference kept in `localStorage`, like the recipe view
  toggle.
- **Master list.** The *Master List* view lists every catalog ingredient and
  manual item name ever logged with an editable default quantity and unit.
  Checking adds a `:rolling` item with those defaults; unchecking removes
  rolling/manual rows and refuses plan-only rows. Categories drag-reorder with
  the same per-member `localStorage` order as the shopping list; non-plan rows
  drag to another category, which moves the linked Pantry ingredient and
  matching non-plan shopping-list rows through the same boundaries as a
  shopping-row move. Plan-only master rows refuse the move, and offline master
  moves are disabled because the outbox has no master-move operation.
- **Offline replay.** Items are keyed by client-generated UUIDs. The PWA outbox
  replays through one typed boundary, with explicit-state checks rather than the
  live compare-and-set. See [Offline and PWA](#offline-and-pwa) and
  [`ADRs/0010-offline-replay.md`](ADRs/0010-offline-replay.md).

## Offline and PWA

```
browser offline ── hook intercepts ── IndexedDB outbox (per user)
                                          │ reconnect, in order
                                          ▼
                          LiveView "replay_outbox" (re-authorize)
                                          │
                          ShoppingList.replay_batch/2
                                          │
                          shopping_items + one PubSub broadcast

service worker ── static shell + /assets/* (stale-while-revalidate)
              └── navigations: network only → /offline.html on failure
```

- **The manifest and worker are tracked source.** `priv/static/manifest.webmanifest`,
  `priv/static/sw.js`, `priv/static/offline.html` and the icons are served by
  `Plug.Static`. `priv/static/assets/` stays build output and is ignored.
- **One replay boundary.** `Mise.ShoppingList.Replay` validates an op
  (`add`/`check`/`update`/`delete`) against a UUID and a per-op field allowlist.
  `replay_operation/2` and `replay_batch/2` re-authorize the actor on every call.
  The LiveView event is only a transport; there is no JSON write API.
- **Idempotent add.** A replayed add uses the client UUID; an existing row is
  `:unchanged`, and a unique-index race resolves to the winner. Replaying the
  same batch twice does not duplicate rows.
- **Two conflict rules.** Live co-edit is a compare-and-set (`:stale` → revert
  and reload). Offline replay `check` carries an explicit boolean and applies
  last-write-wins per field in arrival order; it never toggles. `client_ts` is
  advisory metadata, not a trusted clock. `update` is per-field
  last-write-wins.
- **Missing rows are superseded.** `sync_for_plan/1` may delete an unchecked
  plan row an offline client still references; replay treats the missing UUID as
  settled instead of recreating it.
- **Plan rows stay check-only.** Replay refuses `delete` and `update` for
  `:plan_generated` rows; the same guards exist in the context functions. A
  checked plan row survives reconciliation and can be replayed idempotently.
- **Ordered batches.** Up to 100 operations apply in order; one failure does not
  stop the rest. Per-op results drive the client. The batch broadcasts once, and
  the acting list reloads from the server.
- **The shell only.** The worker caches the static offline document, manifest,
  icons, public `/images/*` and `/assets/*`. Navigations are network-only; no
  authenticated HTML, plan, chat or shopping page is ever cached. The browser
  pipeline also sends `Cache-Control: no-store` on every HTML response. A cold
  start offline shows the static shell, not a stale list.
- **Sign-out clears state.** The client removes Cache Storage and every
  `mise-outbox-*` database before submitting the logout form, then asks the
  worker to re-prime the static, data-free shell. Outbox databases are scoped
  by user id.
- **Bounded retry.** The hook retries a transport failure with exponential
  backoff up to eight attempts, then drops the batch with a visible note. A
  server rejection is dropped immediately with a note; nothing retries forever.

## Known limitations / follow-ups

- Setup links are redeemed by GET. Mail-gateway link prefetchers could burn a
  link before the user clicks it; a POST-confirm screen would close that gap.
- SSRF protection covers literal private hosts and every redirect hop, but not
  DNS rebinding after name resolution; network egress policy is the backstop.
- Recipe fetching is synchronous in the import LiveView. Move it to the
  `recipes` queue once imports or OCR become slow.
- Camera barcode scanning is browser-optional. `/ingredients/scan` uses
  `BarcodeDetector` and `getUserMedia` when the browser supports them, requires
  HTTPS or localhost, and falls back to manual entry on unsupported browsers or
  denied permission.
- Cookbook-photo import is read-only. `/recipes/import` accepts up to five
  JPEG, PNG or WebP photos for one recipe (from a phone camera or photo library,
  or files on a computer), sends them together to the configured vision
  adapter, and turns the returned text into the same review proposal as a URL
  import. The adapter output is schema-validated and nutrition-filtered before
  review; the uploads themselves are not stored. No key means a clear "vision
  not configured" message, not a crash.
  The photo path reuses `LLM_API_KEY` and `LLM_BASE_URL` by default and runs
  `deepseek-flash`, so one key covers text and images. `LLM_VISION_*` are
  optional overrides for a different vision provider.
- `plan.edit_slot` is implemented for a validated payload, but the deterministic
  classifier cannot extract a changes map from free text, so a text turn asks
  which slot to change and points at the planner page. Proposal slot overrides,
  `add_recipe`/`drop_recipe` waste resolutions and an interactive waste form are
  likewise planner-page work; chat lists the blockers and accepts a targeted row.
- Chat cards are filtered at compose time with the viewer's flag. A later
  `show_nutrition` change clears model prose but does not re-filter cards already
  on screen; cards contain catalog dish names, portions, waste counts and
  shopping rows, not macros.
- Chat turns run asynchronously with a pending indicator. A classification miss
  can make two model calls before the reply paints; there is no streaming. The
  per-user turn budget bounds the rate and therefore the spend.
- Chat transcripts are ephemeral (socket assigns). A reload starts a new
  conversation, and the held proposal is lost, by design, so no stale preview
  can be applied after a restart.
- Multi-dish meals (entree + side) are not modelled as one cook event, and the
  soup-per-month cap is counted within the planned week until planner history is
  queryable.
- Approval is last-write-wins across concurrent screens; the waste gate is
  re-read on approve, but an edit between the read and the write is not
  detected. Add an optimistic token if concurrent plan editing becomes a real
  workflow.
- Offline writes work on an already-open shopping list. A cold start with no
  network gets the static `/offline.html` shell; list HTML is deliberately never
  cached. The connection badge reports `navigator.onLine`, which can be true on
  a LAN with no internet; the outbox also checks the socket before queueing.
- Two offline devices converge by server arrival order (last-write-wins per
  field). Device timestamps are not used to reorder, so a slow clock cannot win
  a conflict. This is acceptable at two-user scale; a CRDT is deferred by the
  spec.
- The service worker's cache version is a constant; bump it when the tracked
  shell list changes. Static assets update through stale-while-revalidate.
- The outbox hook has no automated browser test; replay, batching, cache headers
  and the static shell are covered by ExUnit, and the hook is checked by
  `mix assets.build`. A browser harness is a follow-up.
- The shopping checkbox is optimistic at the socket level when online and at
  the DOM level when offline. The offline paint updates the row label and
  checkbox immediately; full list reconciliation waits for the server reload
  after replay.
- Checked plan-generated items are preserved across unapproval and reapproval as
  purchase history until **Clear bought** removes checked rows from the current
  list; a later reconciliation can re-add an item the plan still needs.
- `Secure` cookies follow `PUBLIC_URL`: `https://…` sets them, `http://…` does
  not. The app sends HSTS for an `https://` origin but does not redirect
  HTTP→HTTPS; add the redirect at the proxy. A mismatched `PUBLIC_URL` shows up
  as wrong links or failed passkeys, not a silent fallback.
- TLS, DNS, tunnels and reverse proxies are outside the image. `docs/DEPLOYMENT.md`
  describes only the container, volume, `PUBLIC_URL` and health contract.
- SQLite is single-node (ADR 0011). There is no replication: nightly snapshots
  plus the operator's off-volume copies are the recovery story. Restore is
  offline.
- Backups contain the full database and are unencrypted; they rely on volume
  permissions and the operator's storage controls.
- `/health` checks the database only. It does not prove the LLM provider, OAuth
  providers or a reverse proxy are reachable.
- TOTP secrets and session hashes are stored unencrypted; database access is
  already game-over, but at-rest encryption is a possible hardening step.

## Background work

Oban runs with the SQLite-compatible Lite engine. Recipe fetching happens
synchronously in the import LiveView today; moving it to the `recipes` queue is
a follow-up when imports become long-running. The `maintenance` queue runs the
nightly backup. Queues (`default`, `recipes`, `planner`, `llm`, `maintenance`)
are configured.

## What is not built yet

The MVP is complete: every §7 item, including the deployment set, has an
implementation, tests and docs. Explicitly deferred Phase 2 work: push
notifications, smart-scale integration, full CRDT offline sync, multi-household
or friend sharing beyond public recipe pages, and an MIP-based planner solver.
Camera barcode scanning works when the browser supports `BarcodeDetector` and
the page is served over HTTPS or localhost; manual entry remains the fallback.
Cookbook-photo import uses `LLM_API_KEY` and `deepseek-flash` by default, so
one key covers text and images. `LLM_VISION_*` overrides remain available for
another vision provider. Nothing in the MVP remains unimplemented.

## Decision-model routing (Perplexity Decider)

`Mise.Llm` keeps a separate `:decider` connection beside the text/vision
`:llm` connection. `router.classify` and `recipe.tag` route there when
`DECISION_MODEL_API_KEY` is configured; `Mise.Llm.Decisions` posts typed
questions to `POST /decisions` on the configured `DECISION_MODEL_BASE_URL`
(OpenRouter with stable Perplexity Decider v1.2 by default; Flash latest/v1.3
opt-in) and converts answers back into the schema-validated JSON
payloads. When configured, the decider classifies every chat turn first; the
deterministic rule classifier takes over when no key is loaded or the decider
times out/errors/returns unusable output. Recipe tags have a deterministic
fallback. Classifier calls receive the recent conversation history and socket
state (`last_intent`, `pending`, `proposal_pending`) so short follow-ups such as
"yep, that works" resolve against the assistant's previous question; clarifying
a classified action stores it as `pending` for the next turn. Ambiguous or
low-confidence model results clarify rather than commit. See [ADR 0018](ADRs/0018-perplexity-decider-routing.md).

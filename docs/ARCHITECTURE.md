# Architecture

**Status:** Auth, Ingredients, Recipes, planning profiles, week plans, the
meal planner (pool, solver, waste audit, approval gate, narrative), the
nutrition-safety filter, the LLM boundary and the router/action pipeline are
implemented. The shopping list, chat surface and PWA remain (see
`mise-spec.md` §7).

Mise is a Phoenix 1.8 / LiveView / Ecto / SQLite application. Domain code is
split into contexts that own their tables; cross-context writes go through
`InternalApi` modules. This document maps the implemented pieces.

## Context map

| Context | Owns (tables) | Boundary |
|---|---|---|
| `Mise.Accounts` | `users`, `passkeys`, `identities`, `user_tokens` | Public read/session API; `MiseWeb.UserAuth` and `MiseWeb.Auth` consume it |
| `Mise.Ingredients` | `ingredients` | `Mise.Ingredients.InternalApi` for recipes/planner |
| `Mise.Recipes` | `recipes`, `recipe_ingredients`, `recipe_links` | `Mise.Recipes.InternalApi` for planner/shopping |
| `Mise.Planning` | `planning_profiles`, `planning_variety_tunables`, `planning_preference_statements` | `Mise.Planning.InternalApi` (reads) for planner |
| `Mise.WeekPlans` | `week_plans`, `week_plan_slots` | `Mise.WeekPlans.InternalApi` for planner/shopping |
| `Mise.Planner` | `planner_waste_acknowledgements` | Pool, solver, waste audit, approval gate, narrative; slot writes go through `WeekPlans.InternalApi` |
| `Mise.Llm` (+ `Mise.Llm.Cache`) | `llm_cache` | The only provider caller; returns proposals, never writes domain tables |
| `Mise.Router` (+ `Mise.Router.TurnLog`) | `router_turns` | Deterministic classifier, changeset validators, injected commit handlers |
| `Mise.Nutrition` | — | Cross-cutting nutrition filter; no tables |
| `Mise` (web) | — | Controllers, LiveViews, plugs; no direct table writes |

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
  is refused.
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

## Ingredient ingestion

```
barcode ──▶ Barcode.lookup ──▶ Open Food Facts ──▶ USDA FDC ──▶ manual entry
                                    │                 │
                                    └─── normalized candidate ──▶ confirmation UI
                                                              │
                                              Ingredients.save_scanned/2
```

Nothing is written before confirmation. Edits to an OFF match are marked
`:manual_over_off`; USDA edits become `:manual`. Recipe imports create
`:generic_pending_review` stubs through `Ingredients.InternalApi`, so planning
is never blocked on an unknown ingredient — and the stub is visibly flagged for
review.

**Spice invariant.** `Ingredient.planner_macros/1` returns zeros for
`category: :spices` regardless of stored values, and `:unknown` (not zero) when
macros are genuinely absent.

## Recipe import and composition

```
URL ──▶ UrlGuard (SSRF guard) ──▶ Req fetch ──▶ JSON-LD parser
                                                   │
                                      JSON-LD missing? → Floki heuristic
                                                   │
                                            proposal (no writes)
                                                   │
                                   user review / component opt-in
                                                   │
                                        Recipes.commit_import/3
```

- `raw_ingredients` preserves imported text; `recipe_ingredients` is the
  structured projection (quantity, unit, resolved catalog ingredient, grams).
- **Composition graph.** `RecipeLink` distinguishes genuine `component_of`
  children from `pairing` / `served_with` / `substitute` recommendations.
  Components appear in the parent's public JSON-LD by title; recommendations are
  excluded so an external importer picks up only the core dish.
- **Decomposition never auto-commits.** A split is proposed only when the
  JSON-LD has two or more named `HowToSection`s, and the user opts in.
- **Weight model.** `cooked_weight_per_serving_g` wins; otherwise
  `raw_weight_per_serving_g * yield_multiplier_cooked`; otherwise `:unknown` —
  never guessed.

## Public surface

`/r/:slug` and `/browse` are unauthenticated and read-only. They run through a
rate-limiting plug and only define GET routes. `public` controls whether a
recipe is listed in `/browse`; every recipe still has a public URL at
`/r/:slug`, as the spec requires.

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
           adapter (DeepSeek | Fixture) ──▶ JSON
             ▼
           Schema.validate ──▶ Nutrition.filter ──▶ %Proposal{}
```

- **Only `Mise.Llm` calls a provider.** Other contexts request work through
  `propose/2`; they never build an HTTP call or hold an API key.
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

- **Deterministic first.** Rules cover shopping, URL import, discovery, plans,
  availability, preference capture and goals. The model is consulted only on a
  miss; it never overrides a confident rule. Stable IDs live in the neutral
  `Mise.Intents` vocabulary; `Mise.Router.Taxonomy` adds action/prose/admin
  rules.
- **Validators are changesets, not writes.** They normalize and shape-check the
  payload; existence, ownership and authorization belong to the typed handler.
- **No LLM write path.** The production handler map is empty until the
  owning contexts add handlers, so a validated action clarifies with
  `:handler_unavailable` rather than committing. Tests inject a handler to prove
  the boundary.
- **Observability.** Every turn records intent, path (`rule|llm|fallback`),
  latency, integer token cost, cache flag and outcome; the log is pruned to a
  configured cap and stores no message text.
- **No chat UI yet.** The pipeline ships before the chat surface, after the
  nutrition gate. See
  [`ADRs/0005-router-actions.md`](ADRs/0005-router-actions.md).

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
  `planning_profiles`.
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
  ├── apply ── WeekPlans.InternalApi.apply_plan/2 (one transaction)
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
  event. The solver chooses to cook or to eat leftovers from an earlier producer,
  subject to role, skill, time, batch, non-repeat, cuisine and leftover
  preference. Its lexicographic objective is waste, surplus, macro penalty,
  ingredient overlap, variety, cook time. If the preferred pool wastes, it
  re-runs with the full pool.
- **Waste gate.** `Waste.audit/2` reads slots and reports perishable partials,
  batch surplus, overbooked leftovers and unknown quantities. Fingerprinted
  acknowledgements are stored per plan; an edit changes the fingerprint and
  reopens the panel. `Planner.approval_blockers/1` combines readiness and waste;
  `approval_blockers == []` is the only approval gate.
- **Narrative.** Deterministic facts use whole portions and cooked grams (or
  “weight unknown”); model prose passes through `Nutrition.filter/2` with the
  viewer's flag. A block falls back to the facts.
- **No LLM writes.** The planner never commits model output. It selects from
  validated candidates and writes slots through the week-plan boundary.

See [`PLANNER.md`](PLANNER.md) and
[`ADRs/0006-meal-planner.md`](ADRs/0006-meal-planner.md).

## Known limitations / follow-ups

- Setup links are redeemed by GET. Mail-gateway link prefetchers could burn a
  link before the user clicks it; a POST-confirm screen would close that gap.
- SSRF protection covers literal private hosts and every redirect hop, but not
  DNS rebinding after name resolution; network egress policy is the backstop.
- Recipe fetching is synchronous in the import LiveView. Move it to the
  `recipes` queue once imports or OCR become slow.
- Camera barcode scanning and recipe photo import are deferred to the PWA wave.
- The planner has no LiveView yet and no persisted approval state; the gate is
  ready for the shopping/approval action. Multi-dish meals (entree + side) are
  not yet modelled as one cook event, and the soup-per-month cap is counted
  within the planned week until planner history is queryable.
- `Secure` cookies are set in production builds; a plain-HTTP deployment on a
  non-localhost host will not retain sessions. The supported deployment is the
  Cloudflare Tunnel over HTTPS.
- TOTP secrets are stored unencrypted; database access is already game-over, but
  at-rest encryption is a possible hardening step.

## Background work

Oban runs with the SQLite-compatible Lite engine. Recipe fetching happens
synchronously in the import LiveView today; moving it to the `recipes` queue is
a follow-up when imports become long-running. Queues (`default`, `recipes`,
`planner`, `llm`, `maintenance`) are already configured.

## What is not built yet

Shopping list/co-presence, the chat LiveView, PWA offline outbox, deployment
hardening, and the remaining §9 docs (DEPLOYMENT, CONTRIBUTING, SECURITY) plus
ADRs for SQLite, the offline model and the public surface. The router and LLM
pipeline exist but have no UI and no production commit handlers yet; the planner
has no LiveView either, but its pool/solver/audit/narrative boundaries are in
place.

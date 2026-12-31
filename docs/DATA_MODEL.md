# Data model

Only tables that exist in migrations are listed. Types are SQLite-friendly
(Ecto enums stored as strings, decimals stored as text, lists stored as JSON
text). See `priv/repo/migrations/` for the authoritative definitions.

## Accounts

| Table | Key columns | Notes |
|---|---|---|
| `users` | `email` (unique, lowercased), `display_name`, `role` (`admin`/`member`), `show_nutrition` (default false), `webauthn_user_handle` (unique, 32 bytes), `totp_secret`, `totp_confirmed_at`, `totp_last_step`, `setup_completed_at` | Admin-provisioned only. `show_nutrition` is per user and defaults off. |
| `passkeys` | `user_id`, `credential_id` (unique binary), `public_key` (serialized COSE key), `aaguid`, `sign_count`, `transports`, `last_used_at` | Multiple per user. Sign counter regression rejects the assertion. |
| `identities` | `user_id`, `provider` (`github`/`google`), `provider_uid`, unique `(provider, provider_uid)` | Linking only; an unknown identity never creates a user. |
| `user_tokens` | `user_id`, `token_hash` (SHA-256, unique), `context` (`session`/`setup`), `expires_at` | Raw tokens never stored. Setup tokens are deleted on redemption. |

## Ingredients

| Column | Notes |
|---|---|
| `canonical_name`, `name_key` (unique) | `name_key` is the normalized matching key; the display name is preserved. |
| `aliases` | JSON array of matching hints. |
| `category` | `produce`, `meat`, `cold`, `freezer`, `dry_goods`, `health_beauty`, `drinks`, `snacks`, `spices`, `baking`, `misc`. |
| `is_perishable` | Physical perishability; inferred for imported stubs. |
| `waste_tracked` | Planning policy. Follows `is_perishable` on create and update unless a caller sets it explicitly; the planner ignores leftover purchase units for shelf-stable items. |
| `kcal`, `protein_g`, `carbs_g`, `fat_g` | Per 100g. Nullable: `nil` means unknown, not zero. |
| `saturated_fat_g`, `trans_fat_g`, `cholesterol_mg`, `sodium_mg`, `fiber_g`, `sugars_g`, `added_sugars_g` | Optional label sub-nutrients, also per 100g. Display metadata only; planner math uses the four main macros. |
| `serving_size_g`, `serving_units`, `servings_per_container` | Optional label-serving metadata. `serving_size_g` is the grams value on a Nutrition Facts panel; `serving_units` is how many `default_unit`s make one serving; `servings_per_container` can derive container weight when grams per unit is blank. Entry/display only; macros stay per 100g. |
| `density_g_per_ml` | Optional, for ml → grams conversion. |
| `source` | `off`, `usda`, `manual`, `generic_pending_review`, `manual_over_off`. |
| `default_unit`, `default_grams_per_unit` | **Purchase** unit for waste math (`each`/`head`/`bunch`/…). The ingredient editor and barcode confirmation derive purchase weight from label serving size times servings per container; a blank serving size keeps the ingredient count-style. |
| `display_unit` | Preferred recipe display unit (`tsp`, `cup`, `g`, `each`). Optional. |
| `grams_per_count_unit` | Optional cross-dimension factor for a count unit. Absent means macros and waste stay unknown for count amounts; the importer never invents a clove or breast weight. |
| `count_per_purchase_unit` | Count units per purchase unit (`each` → 1). This is count-unit packaging, not a nutrition serving. Enables count-aware waste (`0.5 each` onion → buy 1, waste 0.5). The ingredient editor offers it when the purchase unit is countable packaging (a count noun such as `carton` or `each`) and always when a value is already stored. |
| `barcode` | Unique when present (8-14 digit GTIN/EAN). |

`ingredient_unit_conversions` stores per-ingredient grams-per-unit factors for
volume and count units (`unit`, `grams_per_unit`, `source`, unique
`(ingredient_id, unit)`). It is deliberately separate from the purchase-unit
columns: a spice can display in teaspoons while its purchase unit is a jar.

**Invariants**

1. `Ingredient.planner_macros/1` returns zero macros for every spice.
2. A recipe import creates `generic_pending_review` stubs rather than failing.
3. Rescanning a barcode updates the existing ingredient; it does not duplicate.
4. Volume (`ml`, `cup`, `tbsp`, `tsp`) converts to grams only through
   `density_g_per_ml` or a per-ingredient conversion row.
5. Count units (`clove`, `breast`, `head`, `each`) convert to grams only through
   `grams_per_count_unit`. No generic "one onion = 150 g" guess.
6. Macro and label sub-nutrient fields are always stored per 100g. The editor
   accepts per-serving values from a label and converts them on save;
   `serving_size_g`, `serving_units` and `servings_per_container` never change
   planner math on their own. Purchase weight is derived as
   `serving_size_g * servings_per_container` (missing servings count as one),
   and a blank `serving_size_g` keeps the ingredient count-style.
7. `waste_tracked` follows `is_perishable` on create and update unless a caller
   passes it explicitly. Perishables count toward waste; shelf-stable items do
   not.

## Recipes

| Table | Key columns | Notes |
|---|---|---|
| `recipes` | `slug` (unique), `title`, `role`, `meal_breakfast`, `meal_lunch`, `meal_dinner`, `meal_snacks`, `source_url`, `cuisine`, `chef_or_origin`, `servings`, `prep_minutes`, `cook_minutes`, `active_minutes`, `passive_minutes`, `passive_note`, `instructions`, `image_url`, `notes`, `parent_recipe_id`, `raw_ingredients` (JSON), `yield_multiplier_cooked`, `cooked_weight_per_serving_g`, `raw_weight_per_serving_g`, `public`, `last_cooked_on`, `created_by` | Every recipe has a public URL; `public` gates public listings. `notes` holds the Markdown short recipe description shown under the photo. `last_cooked_on` is a legacy recorded cooked date; the recipe page also reads past plan slots/prep sessions as a fallback. |
| `recipe_ratings` | `recipe_id`, `user_id`, `rating` (decimal 0.5-5.0 in half-star steps), `comment` (text), `rating_date` (date; "Eaten on", defaults to today, no future dates) | Unique per `(recipe_id, user_id)`. Owned by `Mise.Recipes`; comments are nutrition-filtered when used as chat or planner taste context. |
| `recipe_ingredients` | `recipe_id`, `ingredient_id` (nullable), `raw_text`, `notes`, `group_name`, `quantity`, `unit`, `grams`, `amount_dimension`, `measurement_components` (JSON), `measurement_kind`, `conversion_source`, `match_confidence`, `match_reason`, `display_order` | `raw_text` is always preserved; the catalog link may be a pending stub. |
| `recipe_links` | `from_recipe_id`, `to_type` (`recipe`/`ingredient`), `to_id`, `link_type`, `display_order` | Unique per `(from, to_type, to_id, link_type)`. |

**Ingredient amounts.** `amount_dimension` is `:mass` (grams), `:count` (the
ingredient's count unit), or `:volume` (the source unit). `quantity`/`unit` hold
the canonical display amount and `grams` is mass only when known.
`measurement_components` keeps the original expression as JSON
(`4 cups + 2½ Tbsp (1000g)` → additive components plus the explicit total),
and `measurement_kind` distinguishes `:additive`, `:equivalent`, `:range` and
`:unknown`. Alternatives are never summed. `notes` carries size/prep qualifiers
(`large`, `grated`, `to taste`) instead of polluting the name. `group_name`
keeps ingredient headings (`Pork`, `Nama Panko`, `Serving`) inside one recipe.
`conversion_source` records `:explicit_grams`, `:density`, `:unit_table` or
`:none`; `:none` means grams are unknown, not zero. `match_confidence` and
`match_reason` record the ranked-matcher decision for the review screen.

**Role values:** `entree`, `side`, `snack`, `breakfast`, `dessert`, `sauce`,
`bread`, `drink`, `component`.

**Time values.** Legacy rows use `prep_minutes + cook_minutes` as elapsed time
for scheduling and display. `active_minutes` is hands-on time for one batch;
when absent the normalizer uses `prep_minutes`, then cook time. Import maps
schema.org `prepTime` to prep and `cookTime` to cook, and parses human durations
(`20 min + brine`, `1 hr 5 min`, ranges) as well as ISO 8601. `passive_minutes`
and `passive_note` are display-only (oven/simmer/marinate); they are never
capacity. A batch scales hands-on values by `batch_size`.

**Meal tags.** The four `meal_*` booleans answer "when may the planner use
this recipe". They are separate from `role`: `role` still describes the dish and
drives pairings/import defaults. New rows start from the role mapping in
[ADR 0014](ADRs/0014-assumed-intake-and-meal-tags.md); the form sends an
explicit value for each tag, so clearing all four is possible and the recipe is
then never auto-planned.

**Link semantics**

- `component_of`: `from_recipe_id` is a genuine part of `to_id`. The parent's
  JSON-LD lists the child by title.
- `pairing`, `served_with`, `substitute`: recommendations. Rendered as links,
  excluded from `recipeIngredient` and from core ingredients.
- `to_type: ingredient` supports single-item recommendations such as "steamed
  basmati rice".

**Invariants**

1. Pairings never become `recipe_ingredients` rows.
2. Decomposition creates child recipes with `parent_recipe_id` and a
   `component_of` link only after confirmation.
3. `Recipes.portion_weight/1` returns `:unknown` when neither the cooked
   override nor raw × yield is available.
4. Recipe writes never touch `ingredients`; they resolve through
   `Ingredients.InternalApi.match_candidates/2` and
   `find_or_create_stub/2`. An import never accepts an ingredient id from model
   output.

## Schedule blocks

| Table | Key columns | Notes |
|---|---|---|
| `schedule_blocks` | `user_id`, `title`, `date`, `all_day`, `starts_at`, `ends_at`, `repeat_weeks`, `ends_on` | Owner-scoped manual calendar blocks. `repeat_weeks` 0 is one-off; 1 to 4 repeats every N weeks on `date`'s weekday until optional `ends_on`. All-day blocks ignore times. |

## Nutrition visibility

`users.show_nutrition` defaults to `false`. Every implemented surface hides
macro fields and macro summaries when the signed-in user has not opted in,
including the ingredient catalog and barcode confirmation screen. Provider
macros are still persisted (so an opted-in household member and the planner can
use them), but they are never rendered to a non-opted-in user.

`Mise.Nutrition.filter/2` is the shared gate for model output and stored text:
it rewrites or blocks nutrition prose and blocks nutrition-shaped structured
keys. `Planning.renderable_statement/2` routes frozen statements through it on
every read. The golden-path suite in `test/mise/nutrition_test.exs` is the ship
gate (`mise-spec.md` §7 item 9). See [`NUTRITION_SAFETY.md`](NUTRITION_SAFETY.md).

## Planning

| Table | Key columns | Notes |
|---|---|---|
| `planning_profiles` | `user_id` (unique), `skill_level` (1-5), `availability` (JSON), `time_budget_minutes` (JSON), `leftover_preference` (`cook_own`/`eat_leftovers`), `goals_opt_in`, `goal`, `sex`, `age`, `height_cm`, `weight_kg`, `target_*` | Optional 1:1 with a user. A user without a profile takes no part in plan generation. |
| `planning_variety_tunables` | `profile_id`, `meal_type` (unique together), `non_repeat_window_days`, `cuisine_max_per_week` (JSON), `protein_variety_min`, `soup_max_per_month`, `batch_ok` | One row per meal type; absent rows fall back to defaults. |
| `planning_preference_statements` | `profile_id`, `body`, `source`, `approved_at`, `superseded_at` | Frozen statements. Immutable except `superseded_at`. |
| `planning_fallback_meals` | `profile_id`, `meal_type` (`breakfast`/`lunch`/`dinner`/`snacks`), `name`, `kcal`, `protein_g`, `carbs_g`, `fat_g`, `enabled` | Assumed intake. Unique per `(profile, meal_type)`, no day dimension. Decimals; incomplete or disabled rows are ignored. |

**Availability and budgets.** Both are JSON objects covering all seven weekdays
(`mon`..`sun`). `availability` maps a day to a list of meals
(`breakfast`/`lunch`/`dinner`/`snack`); `time_budget_minutes` maps a day to
0-600 minutes of **dinner** active cook time. Unknown weekdays and unknown meals
are rejected rather than dropped. The default availability is
breakfast/lunch/dinner only, so snack planning is opt-in per weekday.

**Invariants**

1. One profile per user. Profiles are optional and never created by reading a
   page, only by saving the profile form.
2. `goals_opt_in` requires either all four explicit targets
   (`target_kcal`, `target_protein_g`, `target_carbs_g`, `target_fat_g`) or a
   goal plus complete body metrics (`sex, age, height_cm, weight_kg`). Manual
   targets need no goal.
3. `planning_fallback_meals` has at most one row per `(profile, meal_type)`.
   `complete?/1` requires `enabled` plus all four macro values; the planner
   ignores anything less.
4. `Planning.macro_targets/1` returns `:disabled` (goals off), `:incomplete`
   (no metrics or targets) or `{:ok, targets}`. It never returns zeros, and the
   planner treats every non-`{:ok, _}` as "no macro targeting". Targets are
   applied **silently**: `show_nutrition` gates rendering only, so a user who
   opted into goals keeps getting macro-aware plans after hiding nutrition.
5. Targets are derived deterministically (Mifflin-St Jeor × 1.4 activity,
   goal-adjusted energy, protein g/kg by goal). Explicit targets win per field;
   a single value is never guessed.
6. Only the profile's owner can approve a statement. Approval freezes the text
   and supersedes the previous statement in one transaction.
7. Statements contain food preferences only. Goal and macro language is never
   composed into one, because a frozen sentence would outlive an opt-out.
   Goals are configured through the structured fields and applied silently; the
   statement is not where they belong.
   `Planning.renderable_statement/2` additionally strips the known goal clause
   from statements approved by earlier versions when the owner no longer
   displays nutrition, and `InternalApi.current_statement_text/1` is the reader
   model prompts must use.
8. Nothing in this context is rendered to a `show_nutrition: false` user: the
   goals block is absent, goal form fields are ignored server-side, goal and
   body-metric values are not loaded into the LiveView's assigns, and statement
   goal language is filtered at read time.

## Week plans

| Table | Key columns | Notes |
|---|---|---|
| `week_plans` | `week_start_date` (unique, Sunday), `notes`, `approved_at`, `approved_by_id` | One plan per household per Sunday-start week. `approved_at`/`approved_by_id` are the persisted approval. |
| `week_plan_slots` | `week_plan_id`, `date`, `slot_type`, `user_id`, `cook_user_id`, `source`, `recipe_id`, `leftover_of_slot_id`, `prep_session_id`, `batch_size`, `override_notes`, `locked` | Unique per `(week_plan, date, slot_type, user)`. `locked` marks a manually placed recipe the deterministic planner must preserve. |
| `week_plan_prep_sessions` | `week_plan_id`, `date`, `cook_user_id`, `recipe_id`, `label`, `batch_size`, `active_minutes` (optional override) | A batch-prep cook event with no eater. Consumers are leftover slots with `prep_session_id`. |

**Slot semantics**

- `user_id` is the eater; `cook_user_id` is whose skill and time budget filter
  the recipe. `recipe_id` stays nullable until the planner runs.
- `slot_type`: `breakfast`, `lunch`, `dinner`, or the opt-in `snack` slot
  (labelled "Snacks", after dinner).
- `source`: `planned` (cook it), `leftover` (reheat an earlier slot or prep
  session), `skip` (nobody eats at home).
- `leftover_of_slot_id` references the producing slot in the same week. It
  models the spec's `leftover_of_meal_id` without a separate meal table.
- `prep_session_id` references a prep session in the same week. A leftover slot
  has exactly one producer link; `planned`/`skip` have neither.
- `override_notes` is this week's deviation; it never writes back to a profile.
- `locked` is set when a recipe is placed manually from the recipe detail page
  through `WeekPlans.schedule_recipe/4`. The planner leaves locked slots in
  place; changing the slot to `skip` or `leftover` clears the lock.

**Invariants**

1. `week_start_date` is a Sunday and unique (`ensure_week/1` normalizes any date).
2. A slot date must fall inside the plan's week.
3. `skip` clears cook, recipe and leftover link; `leftover` clears the recipe;
   `planned` clears the leftover link.
4. A leftover slot must reference exactly one producer: an existing slot in the
   same week (not itself, not a later date, not skipped) or a prep session in
   the same week. `prep_session_ref` is a solver-only virtual handle resolved at
   the write boundary.
5. Slot generation is idempotent and reads only profile availability; it inserts
   missing `(week, date, meal, eater)` slots with no cook assigned.
6. `readiness_blockers/1` reports planned slots without a cook or recipe,
   prep sessions without a cook or recipe, and leftover slots whose producer has
   no recipe. It reads already-loaded rows, so rendering the grid adds no
   per-slot queries. This is **necessary but not sufficient** for approval:
   `Mise.Planner.approval_blockers/1` adds the perishable-waste audit and
   refuses until every blocking row is fixed or acknowledged.
6a. A prep session's capacity is `batch_size * recipe.servings`; its consumers
   are leftover slots that point at it. Unclaimed capacity is blocking surplus,
   and overbooked consumers are blocking too. Shopping derives the prep recipe
   once with `batch_size`.
7. Cook and recipe references are validated before the update in
   `WeekPlans.update_slot/2`, with `foreign_key_constraint`s on the changeset as
   the backstop; an unknown id is a form error, not a raised constraint.
8. Slot edits are authorized per slot: eater, assigned cook, or admin.
9. A planner selection is applied atomically through
   `WeekPlans.apply_plan/2`; invalid rows roll the whole plan back.
10. Approval is persisted on the plan (`approved_at`, `approved_by_id`) and is
    written only after slot readiness **and** the planner waste gate are clear.
    A household member may approve. Any successful slot update or newly
    generated slot clears the approval in the same transaction, because the
    audit may no longer hold.

## Planner

| Table | Key columns | Notes |
|---|---|---|
| `planner_waste_acknowledgements` | `week_plan_id`, `fingerprint` (unique together), `kind`, `reason`, `acknowledged_by` | Explicit acceptance of one waste-panel row. |

**Invariants**

1. The planner owns this table only. Slots are written through
   `WeekPlans.InternalApi.apply_plan/2`; recipes, ingredients and profiles are
   read through their `InternalApi`s.
2. A blocking waste row is either fixed or acknowledged with a non-empty reason.
   `Planner.approval_blockers/1` returns readiness blockers plus unacknowledged
   waste rows; `slots_ready?/1` alone is not an approval gate.
3. Fingerprints include the amount (`ingredient:<id>:<waste_g>`,
   `batch:<slot_id>:<surplus>`). Editing the plan invalidates an old
   acknowledgement and reopens the panel.
4. Portions are integers. For a producer slot,
   `batch_size = max(1, ceil((1 + leftover consumers) / servings))`. For a prep
   session, `batch_size = max(1, ceil(consumers / servings))` because the
   session itself is not an eater. Surplus is blocking; negative surplus is
   overbooked leftovers.
5. Perishable waste is computed from `recipe_ingredient.grams * batch_size`
   the ingredient's `default_grams_per_unit`, and whole purchase units. A
   perishable line with no grams or purchase unit is `:unknown_quantity`, not a
   guess.
6. Pool payloads are internal and never rendered. They use
   `Nutrition.filter_internal/1`, not the render filter.
7. Approval is a gate function plus persisted plan state: `Planner.approve/2`
   requires both readiness and an empty blocking waste list, then writes
   `week_plans.approved_at`/`approved_by_id`. A plan edit revokes it.

## Shopping list

| Table | Key columns | Notes |
|---|---|---|
| `shopping_lists` | `name` (unique) | One active household list. Created lazily on the first write. |
| `shopping_items` | `shopping_list_id`, `uuid` (unique), `key`, `name`, `ingredient_id`, `category`, `quantity`, `unit`, `checked`, `source`, `week_plan_id`, `created_by_id`, `checked_by_id`, `checked_at`, `notes`, `display_order` | `uuid` is client-generatable for offline replay. `key` is set only for plan-derived rows. |
| `shopping_master_items` | `name`, `name_key` (unique), `ingredient_id` (nullable), `category`, `default_quantity`, `unit` | Recurring-item checklist for the Master tab: every catalog ingredient and manual item name ever logged, with the default used when a checked master row adds a `:rolling` item. |

**Invariants**

1. `source` is `plan_generated`, `rolling`, `manual` or `chat`. Only
   `plan_generated` rows are reconciled by `sync_for_plan/1`; manual and rolling
   items are never touched by a plan approval, edit or unapproval.
2. A plan-generated row is keyed by `ingredient:<id>:<unit>` or
   `raw:<name>:<unit>`, unique per `(week_plan_id, key)`. A re-sync updates
   instead of duplicating.
3. Requirements convert to grams through the ingredient conversion pipeline,
   sum across recipes **before** purchase-unit rounding, and become one row per
   ingredient in its default purchase unit (`ceil(required_g / grams_per_unit)`).
   This merges mixed units and count lines for the same ingredient; only
   unconvertible lines fall back to their own quantity/unit. Missing amounts
   stay nil.
4. Pairings are `recipe_links`, not `recipe_ingredients`, so they are excluded
   structurally. Spices are ordinary lines and are included with a quantity;
   shopping items never store macro fields.
5. Checked plan-generated items survive unapproval and reapproval as purchase
   history; unchecked plan items are deleted when the plan is unapproved or
   edited. Manual, rolling and chat items are unaffected. Master rows persist
   after a shopping item is deleted; plan-only rows cannot be unchecked from
   the Master tab.
6. `uuid` is unique and generated at insert (or by an offline client). The
   outbox replays by UUID through `ShoppingList.replay_batch/2`; see
   [`ADRs/0010-offline-replay.md`](ADRs/0010-offline-replay.md). Plan rows are
   check-only on replay, and a row removed by reconciliation is superseded.
7. `checked` writes from an online viewer are compare-and-set on the state the
   caller saw; a concurrent change returns `:stale` and the LiveView restores its
   previous assigns. Offline replay sets an explicit state (last-write-wins per
   field). Every write re-authorizes.

## Cookbooks

| Table | Key columns | Notes |
|---|---|---|
| `cookbooks` | `title`, `slug` (unique), `author`, `description`, `image_url`, `public` | Named collections. `author` is an optional byline shown as an author section on the cookbook page; `description` is Markdown; `image_url` is an optional cover (URL or `/uploads/cookbooks/...`). `public` gates anonymous `/cookbooks` and `/cookbooks/:slug` visibility; publishing cascades `public: true` to member recipes. |
| `cookbook_chapters` | `cookbook_id`, `title`, `description`, `position` | Ordered chapters inside one cookbook. `description` is Markdown; a chapter may have no recipes (text-only introduction). Deleting a chapter keeps its recipes in the cookbook as unassigned. |
| `cookbook_recipes` | `cookbook_id`, `chapter_id` (nullable), `recipe_id`, `position` | Membership join; unique per `(cookbook_id, recipe_id)`, so one recipe can sit in several cookbooks. |

**Invariants**

1. Recipes default to newest-first inside a cookbook or chapter until explicit
   positions are saved by reordering.
2. A chapter can only hold recipes from its own cookbook; deleting a cookbook
   cascades chapters and memberships, while recipes themselves remain intact.
3. Cookbook writes stay in `Mise.Cookbooks`; recipe reads use
   `Mise.Recipes.InternalApi`. Public cookbook pages are read-only.

## LLM cache and router turns

| Table | Key columns | Notes |
|---|---|---|
| `llm_cache` | `cache_key` (unique), `intent`, `model`, `prompt_hash`, `response_json`, `expires_at` | Validated model payloads. Key = intent + prompt hash + model + nutrition mode. Expired rows are invisible to reads. |
| `router_turns` | `trace_id` (indexed), `intent`, `path` (`rule`/`llm`/`fallback`), `latency_ms`, `token_cost_micro_usd`, `cache_hit`, `outcome` (`commit`/`clarify`/`reject`/`reply`), `inserted_at` | Bounded local turn log. Stores no message text. |

**Invariants**

1. A cache entry is never trusted without re-decoding, re-validating and
   re-filtering through `Nutrition.filter/2`; an invalid or blocked entry is
   deleted and treated as a miss.
2. Nutrition mode (`visible`/`hidden`/`internal`) is part of the cache key, so a
   filtered partner answer cannot be served to an opted-in user, the reverse, or
   an internal planning payload.
3. Only validated, successful proposals are cached; failures and blocked output
   are not.
4. `llm_cache` and `router_turns` are the only tables the LLM/router layer
   writes. No LLM path writes a domain table; commits require an injected typed
   handler.
5. `router_turns` is append-only until pruned; retention is
   `config :mise, :router, turn_log_cap` (default 5,000) and no raw user text is
   stored.
6. Model cost is integer micro-USD in both the proposal and the turn log; no
   float money.

## Food-first extensions

- `recipes` adds `main_protein`, `skill_level`, `manual_tags` (locked human tag
  fields), and `meal_tag_default_version` (2 for new recipes; older recipes with
  lunch tags are listed in the bulk review at `/recipes/meal-tags`).
- `recipe_ingredients.usage` marks `:frying_oil`; macros count an absorbed
  fraction (default 10%) while shopping/waste stock the full amount.
- `ingredients.prefill_source` records USDA name prefill while `source` remains
  `:generic_pending_review` until reviewed.
- `week_plan_slot_dishes` stores a slot's main/side/sauce dishes with per-dish
  batch size, cooked/freezer source and optional `freezer_batch_id`.
- `freezer_batches` stores cooked date and initial/remaining portions;
  `freezer_deductions` is the unique approval ledger keyed by plan/slot/dish/
  batch with `deducted|returned|consumed` status.
- `planning_profiles` stores goal ranges (`*_min`/`*_max`) and `strictness`.
- `cookbooks.auto_tags` stores the tag rule for auto-generated cookbooks.

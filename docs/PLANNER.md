# Meal planner

The planner turns a household week plan into a set of filled slots. It is
`mise-spec.md` §5: an LLM-tagged candidate pool, a deterministic selection
stage, a perishable-waste audit that blocks approval, and an LLM narrative.

The user-facing surface is `/plans/:week_start`: *Plan this week*, a selection
preview, *Apply proposal*, the live waste panel with per-row acknowledgement, the
approval gate, and an on-demand week summary. The candidate pool is internal data
and is never rendered; the preview resolves recipe titles from the catalog.

## Pipeline

```
week plan slots
      │
      ▼
Planner.Pool ── Llm.propose_internal("plan.pool")   (tags local recipes)
      │          cache + schema + internal filter
      ▼
Planner.Solver ── greedy + local search              (never an LLM)
      │
      ▼
Planner.Proposal ── slot updates + Waste.audit
      │
      ├── Planner.apply/3 ── WeekPlans.InternalApi.apply_plan/2 (plan-scoped)
      │
      └── approval gate: readiness + unresolved waste
      │
      ▼
Planner.Narrative ── Llm.propose("plan.narrative") + Nutrition.filter/2
```

## Pool (`Mise.Planner.Pool`)

The pool sends the week shape and a catalog summary to
`Llm.propose_internal("plan.pool", ctx)`. The model may only reference a local
`recipe_id`; it returns planning metadata:

- `est_skill_required` (1-5) and `est_time_minutes` (elapsed); active minutes
  are derived from the recipe's `active_minutes`/fallback, not guessed by the
  model;
- `cuisine`, `core_proteins`, `perishable_ingredients`.

Unknown ids are dropped. A dish that is not in the catalog is recorded as a
`:needs_import` candidate; it is not selectable because there is no ingredient
data to audit until someone imports it. Local recipes the model did not tag remain selectable with deterministic
estimates (skill 1, active minutes from the recipe, elapsed = prep + cook).

A model error, clarification or block falls back to a catalog-only pool. The
plan is then less preference-aware but still auditable.

The pool is an **internal payload**: it is never rendered, so it is fetched with
`Llm.propose_internal/2`. `Nutrition.filter_internal/1` permits planning field
names such as `core_proteins` while still rejecting nutrition prose. The render
filter is unchanged.

## Selection (`Mise.Planner.Solver`)

### Slot types

Breakfast, lunch and dinner are always available. `:snack` is an optional fourth
type after dinner; it exists only when a profile's availability opts in for that
weekday. Selection, leftovers, batch math, readiness, waste, shopping and
narrative are generic over `Week.slot_types/0`.

### Cook events

Open `planned` slots are grouped by `(date, slot_type, leftover_preference)` so
a `cook_own` eater gets their own cook event and is never converted into a
partner's leftover. For each group the solver either:

- **cooks**: one member is the producer (recipe, cook, batch); the other members
  become `leftover` slots pointing at it; or
- **eats leftovers**: every member points at an earlier producer, if all
  members accept leftovers (`leftover_preference: :eat_leftovers`) and capacity
  allows.

A group that feeds an existing leftover slot must cook.

### Prep sessions

A prep session is a typed producer: a cook event on a prep day that has a recipe,
cook, label and batch size but no eater. Its leftover consumers are the meals it
feeds. Capacity is `batch_size * servings`; surplus blocks approval, and the
shopping list counts the batch once. See
[ADR 0015](ADRs/0015-active-time-sunday-weeks-and-prep-sessions.md).

The solver may propose a prep run for the first group of a consecutive
same-slot-type run that accepts leftovers, capped at three days. The canonical
case is Sunday lunch prep feeding Monday-Wednesday lunch. The run is subject to
the same meal-tag, skill, repeat, cuisine, soup, batch and day-budget rules; waste
and surplus still dominate the score, and a prep session with too few consumers
loses on surplus.

### Hard constraints

- **Meal tags.** `Recipe.slot_compatible?/2` checks the slot type's meal tag
  (`meal_breakfast`, `meal_lunch`, `meal_dinner`, `meal_snacks`). A recipe with
  no tags is never auto-planned. `role` still drives pairings and presentation.
- The cook's skill and the **dinner active-minute budget**. For each cook and
  date, active minutes of the planned dinner producer are summed; exceeding the
  weekday dinner budget rejects the action. Breakfast, lunch, snacks and prep
  sessions do not consume this budget. Batch time is counted once per producer.
  Elapsed oven/simmer time is not capacity. An existing `cook_user_id` is
  respected; without one the solver picks an eater with a profile, preferring
  higher skill.
- `batch_ok`: no multi-batch cooking when any eater disabled it.
- Non-repeat window, cuisine caps, soup cap (current-week proxy).
- Leftover preference: `cook_own` users are never forced onto leftovers.
  Non-repeat applies to cook events; eating the same batch as leftovers is
  intentional repetition and is exempt.

Protein variety is a score term: the solver minimizes the shortfall against
`protein_variety_min` (clamped to the number of planned slots) and then rewards
distinct proteins. It is not yet a blocking gate; a single-dinner week would
otherwise be impossible by construction.

### Assumed intake

When `Planning.macro_targets/1` returns `{:ok, target}`, the day's intake counts
planned/eaten recipe macros plus the profile's enabled, complete assumed meals:

```
intake = eaten recipe macros
       + fallback for breakfast/lunch/dinner with no planned/eaten meal
       + the snacks fallback when no snack is planned/eaten
```

A planned or leftover meal suppresses its fallback as soon as a recipe is
assigned. A planned snack replaces the snacks buffer for that day. The target is
unchanged. `Mise.Planner.AssumedIntake.for_day/2` is the pure helper; goals-off
profiles are unaffected. Values are never rendered in the plan grid, shopping,
chat or public views; only the owner's planning settings and dashboard show
them, and only when `show_nutrition` is true. See
[ADR 0014](ADRs/0014-assumed-intake-and-meal-tags.md).

### Objective

Lexicographic, lower is better:

1. perishable waste grams;
2. unclaimed batch surplus;
3. macro penalty (protein shortfall first, then calorie deviation) for
   goals-opt-in users;
4. ingredient overlap (rewards shared produce/meat);
5. protein/cuisine variety;
6. prep preference (a prep session wins a tie);
7. total active cook minutes.

Greedy fills groups chronologically. Local search revisits each group with the
rest fixed and keeps strictly better assignments. If the preferred pool still
wastes, the solver re-runs with the full eligible pool and keeps the better
audit (`Selection.attempts == 2`).

## Portion and batch contract

| Quantity | Rule |
|---|---|
| Portion | One eater's serving. Always an integer. |
| Recipe capacity | `recipes.servings` portions per batch. |
| Eaters (cook slot) | The producer's eater plus every leftover slot pointing at it. |
| Eaters (prep session) | Every leftover slot pointing at it; the prep session has no eater. |
| Batch size | `max(1, ceil(eaters / servings))`. |
| Active time | `active_minutes * batch_size`; elapsed = `(prep + cook) * batch_size`. |
| Surplus | `batch_size * servings - eaters`. `> 0` blocks; `< 0` is overbooked. |
| Shopping grams | `recipe_ingredient.grams * batch_size` when the amount is mass. |
| Count requirement | `recipe_ingredient.quantity * batch_size` when the amount dimension is `:count`. |
| Purchase units | `ceil(required_g / default_grams_per_unit)` (mass) or `ceil(required_count / count_per_purchase_unit)` (count). |
| Waste | `units * grams_per_unit - required_g` (mass) or `units * count_per_purchase_unit - required_count` (count). |
| Cooked weight | `Recipes.portion_weight/1`; `:unknown` prints “weight unknown”. |

The waste audit keeps count and mass separate when both are known. `0.5 each`
onion buys one onion and wastes half an onion; `75 g` onion keeps the gram path.
A count line with no count purchase unit (for example a chicken breast when only
a pack is known) is an `:unknown_quantity` warning, never a guessed weight.
Volume converts to grams only through an ingredient density or a per-ingredient
conversion row.

The shopping list is more unified: resolved recipe amounts (mass, volume or
count) convert to grams through that same pipeline, sum per ingredient across
recipes, and round once to the ingredient's default purchase unit, so mixed
units for one ingredient produce one shopping row.

`count_per_purchase_unit` describes the package, not the recipe line. One carton
of eggs holds 12 eggs, so `6 each egg` buys one carton and wastes six eggs. Set
it in the ingredient editor when the purchase unit is countable packaging; the
field stays hidden for mass and volume units and for `container`. Servings per
container is a separate label value and never substitutes for count packaging.

## Waste audit (`Mise.Planner.Waste`)

`Waste.audit/2` reads slots and produces entries:

| Kind | Blocking? | Meaning |
|---|---|---|
| `:perishable_partial` | yes | The plan uses a fraction of a purchase unit. Skipped when the ingredient is not perishable or has `waste_tracked: false`. Entries carry `dimension: :mass` (`waste_g`) or `:count` (`waste_count`). |
| `:batch_surplus` | yes | Cooked portions (including prep capacity) exceed eaters and no leftover claims them. |
| `:overbooked_leftovers` | yes | Eaters claim more portions than the batch or prep session cooks. |
| `:unknown_quantity` | no | A perishable line has no grams or purchase unit; weight unknown. |

The adversarial cases are tests: a half onion, a quarter cabbage, a partly used
herb bunch, and batch surplus without a leftover consumer. The half onion still
blocks; an explicitly untracked item (`waste_tracked: false`, garlic) does not.

### Fingerprints and acknowledgements

Each blocking entry has a fingerprint that includes the amount, for example
`ingredient:12:75` or `batch:41:1`. A household member may accept a row with a
reason:

```elixir
Planner.acknowledge_waste(plan, entry, user, "using the rest for Tuesday lunch")
```

The row is stored in `planner_waste_acknowledgements`, unique per
`(week_plan_id, fingerprint)`. The fingerprint is resolved against the live
audit, so an invented or stale row is rejected. Editing the plan changes the
amount, the old fingerprint no longer matches, and the panel reopens. Any
signed-in household member may acknowledge; the product is currently a single
household, so there is no narrower membership check.

Applying a proposal is plan-scoped and actor-bearing. It creates new prep
sessions, deletes prep rows the solver dropped, and resolves local prep refs
before writing consumers, atomically:

```elixir
Planner.apply(plan, proposal, user)
#=> {:ok, 3} | {:error, :plan_mismatch | :foreign_slot | :forbidden}
```

## Approval gate

```elixir
Planner.approval_blockers(plan)
#=> [{:slot, slot, :no_cook}, {:waste, %Waste.Entry{...}}]

Planner.approvable?(plan)
#=> false

Planner.approve(plan, user)
#=> {:ok, %WeekPlan{approved_at: ..., approved_by_id: ...}}
#=> {:error, {:blocked, blockers}}
```

`Planner.approve/2` is the only surface that writes an approval. It re-reads the
live plan and checks **both** gates explicitly:

1. `WeekPlans.readiness_blockers/1`: every planned slot has a cook and a recipe,
   every leftover slot has a producer with a recipe, and the plan has slots;
2. `Planner.approval_blockers/1`: the same readiness list plus every
   unacknowledged blocking waste row.

On success it persists `week_plans.approved_at` and `approved_by_id` through
`WeekPlans.InternalApi.mark_approved/2`; that layer repeats the readiness check,
so a direct call cannot approve an incomplete plan. Any signed-in household
member may approve. `Planner.unapprove/2` clears the state.

**Approval is revoked by any slot write.** `WeekPlans.update_slot/2` clears the
approval columns in the same transaction, including writes made through
`apply_plan/2`, and `WeekPlans.ensure_week/1` clears it when it generates new
slots for a profile that was added after approval. An edit or a new slot can
change the audit the approval was based on, so the approval stops being true.
The approval surface then reconciles the shopping list
(`ShoppingList.sync_for_plan/1`), which removes unchecked plan-generated items
and keeps checked ones as purchase history.

The gate is re-read on approval, but a concurrent edit between that read and the
state write is not detected. That narrow window is accepted at household scale
(SQLite single writer); an optimistic token can close it if concurrent plan
editing becomes real.

## The planner page

`MiseWeb.PlanLive` keeps the slot grid and adds three sections:

| Section | Behaviour |
|---|---|
| Plan this week | `Planner.propose/2`; previews planned slots, prep sessions and recipe titles. The pool is never rendered. |
| Waste panel | `Planner.audit/1` rows; blocking rows have a reason form that calls `Planner.acknowledge_waste/4`; unknown quantities are warnings. |
| Approval | Disabled while either gate is non-empty. *Unapprove* clears the state. |
| Prep sessions | Prep day, recipe, portions, active minutes and the meals it feeds; a compact editor writes through `WeekPlans`. |
| Week summary | `Narrative.render/2` with the fresh viewer's `show_nutrition`; on demand, not in mount. |
| Plan Next Week | Ephemeral per-week configuration (meals per weekday, eaters, cooks, batch, leftovers, time/repeat knobs). Max active minutes is a **cap** on each profile weekday budget, not a replacement. Generate ensures the selected slots and asks `Planner.propose/2`; Apply writes the selection and any prep sessions. No approval is implied. |

Every write handler re-authorizes through `MiseWeb.LiveAuth`, and the page
subscribes to the viewer's planning flag channel. A `show_nutrition` change
clears a rendered summary, so nutrition text from an opted-in state cannot stay
on screen.

A recipe can also be placed manually from its detail page: the date picker
accepts today or later, overwrites an existing meal for that day/eater/meal type,
and creates the week plan if needed. That slot is marked `locked`, so
`Planner.propose/2` and `Planner.apply/2` preserve its recipe instead of
re-solving it. The recipe page also has *Add to shopping list*, which adds its
core ingredients as rolling items using their master default quantities and
units.

### The same gate from chat

`/chat` reuses these functions rather than duplicating the rules. `plan.propose`
returns a preview and assigns no slots (opening a new week creates the plan and
its slots); applying it is an explicit card action (`Planner.apply/3`), and
approval is a separate turn that calls `Planner.approve/2`. A blocked approval comes back as a clarification listing the
readiness and waste rows; the chat accepts an individual blocking row with
`plan.waste_resolve`, and re-planning still happens on this page. The chat never
renders the candidate pool and never writes `approved_at` directly.

## Narrative (`Mise.Planner.Narrative`)

```elixir
Narrative.render(plan, show_nutrition: false)
#=> {:ok, %{summary: "...", days: [%{"day" => "Monday", "text" => "..."}],
#           facts: [...], source: :llm | :fallback}}
#=> {:error, :not_found}
```

Facts contain whole portions and cooked weights:

```elixir
%{"day" => "Monday", "meal" => "Dinner", "dish" => "Onion soup",
  "portions" => 2, "weight" => "220 g"}
```

The model writes friendly prose from those facts. The result passes through
`Nutrition.filter/2` with the viewer's flag, and the flag option is mandatory. A
block or model failure renders the deterministic facts instead, which contain no
nutrition language.

## Current limits

- Approval is last-write-wins across concurrent screens; the gate is re-read on
  approve, but an edit between the read and the write is not detected.
- The planner page's summary is rendered on demand, so it can lag the live plan
  until *Show summary* is pressed again.
- Discovered recipes must be imported before they can be selected.
- Soup-per-month is counted within the current week until planner history is
  queryable. Protein-variety shortfall is a score term, not an approval gate.
- Assumed intake and snack slots are planner inputs only; they do not relax the
  waste or readiness gates.
- Prep sessions are capped at a three-day run. A longer run can be assembled
  from multiple sessions; the solver does not yet optimize freshness by prep
  day beyond “the day before the first consumer”.
- Macro targets guide selection but are not an approval blocker; waste and slot
  readiness are.
- A multi-dish meal (entree plus side) is not yet represented as one group; the
  solver chooses one recipe per meal group.
- The chat and its `plan.*` handlers are implemented. They call
  `Planner.approve/2` and `Planner.apply/3`; they must never set the approval
  columns directly. Chat cannot yet apply proposal slot overrides or resolve
  waste by adding/dropping a recipe, those clarify and point at this page.

## Food-first planner extensions

### Goal ranges and strictness

Profiles store optional min/max ranges per macro and a `strictness`
(`relaxed` ±15%, `balanced` ±10%, `strict` ±5%) used when only centers or
body-metric estimates are available. The solver penalizes only distance outside
the range. When a nutrition-visible week falls outside the range, the plan page
offers a non-blocking choice: keep the plan or loosen this week's range.

### Multi-dish slots and pairings

`week_plan_slot_dishes` lets one slot hold a main plus sides/sauces with
per-dish batch sizes. Lunch and dinner require an `:entree` main; sides and
sauces can never fill them alone. `pairing` and `served_with` recipe links are
offered as companion sides/sauces (checkbox in the add-to-plan drawer) and
tried by the solver; `substitute` links are swaps only, never add-ons. Every
dish contributes to nutrition, active/elapsed time, waste, leftovers and the
shopping list. Component (`component_of`) recipe ingredients are expanded and
scaled into shopping without double counting. Frying oil contributes an
absorbed fraction to macros but remains fully stocked.

### Scoring, fiber/vegetables and freezer

Small waste differences (default 50 g mass / 0.25 count units) bucket into a
tie so nutrition, overlap, variety and non-penalizing fiber/vegetable bonuses
still matter; exact waste breaks the final tie. Freezer batches can fill meal
slots up to their remaining portions; shopping skips freezer dish ingredients
but keeps fresh sides. Approval deducts portions once; unapproval or any plan
edit returns future unconsumed portions. See [ADR 0017](ADRs/0017-multi-dish-and-freezer-portions.md).

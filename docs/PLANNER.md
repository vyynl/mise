# Meal planner

The planner turns a household week plan into a set of filled slots. It is
`mise-spec.md` §5: an LLM-tagged candidate pool, a deterministic selection
stage, a perishable-waste audit that blocks approval, and an LLM narrative.

There is no planner UI yet. The context is callable and tested; the LiveView
arrives with the shopping-list wave, which consumes an approved plan.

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

- `est_skill_required` (1–5) and `est_time_minutes`;
- `cuisine`, `core_proteins`, `perishable_ingredients`.

Unknown ids are dropped. A dish that is not in the catalog is recorded as a
`:needs_import` candidate; it is not selectable because there is no ingredient
data to audit until someone imports it. Local recipes the model did not tag remain selectable with deterministic
estimates (skill 1, prep + cook minutes).

A model error, clarification or block falls back to a catalog-only pool. The
plan is then less preference-aware but still auditable.

The pool is an **internal payload**: it is never rendered, so it is fetched with
`Llm.propose_internal/2`. `Nutrition.filter_internal/1` permits planning field
names such as `core_proteins` while still rejecting nutrition prose. The render
filter is unchanged.

## Selection (`Mise.Planner.Solver`)

### Cook events

Open `planned` slots are grouped by `(date, slot_type, leftover_preference)` so
a `cook_own` eater gets their own cook event and is never converted into a
partner's leftover. For each group the solver either:

- **cooks** — one member is the producer (recipe, cook, batch); the other members
  become `leftover` slots pointing at it; or
- **eats leftovers** — every member points at an earlier producer, if all
  members accept leftovers (`leftover_preference: :eat_leftovers`) and capacity
  allows.

A group that feeds an existing leftover slot must cook.

### Hard constraints

- Slot role compatibility (`Recipe.slot_roles/1`).
- The cook's skill and the weekday time budget. An existing `cook_user_id` is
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

### Objective

Lexicographic, lower is better:

1. perishable waste grams;
2. unclaimed batch surplus;
3. macro penalty (protein shortfall first, then calorie deviation) for
   goals-opt-in users;
4. ingredient overlap (rewards shared produce/meat);
5. protein/cuisine variety;
6. total cook minutes.

Greedy fills groups chronologically. Local search revisits each group with the
rest fixed and keeps strictly better assignments. If the preferred pool still
wastes, the solver re-runs with the full eligible pool and keeps the better
audit (`Selection.attempts == 2`).

## Portion and batch contract

| Quantity | Rule |
|---|---|
| Portion | One eater's serving. Always an integer. |
| Recipe capacity | `recipes.servings` portions per batch. |
| Eaters | The producer's eater plus every leftover slot pointing at it. |
| Batch size | `max(1, ceil(eaters / servings))`. |
| Surplus | `batch_size * servings - eaters`. `> 0` blocks; `< 0` is overbooked. |
| Shopping grams | `recipe_ingredient.grams * batch_size`. |
| Purchase units | `ceil(required_g / default_grams_per_unit)`. |
| Waste | `units * grams_per_unit - required_g`. |
| Cooked weight | `Recipes.portion_weight/1`; `:unknown` prints “weight unknown”. |

## Waste audit (`Mise.Planner.Waste`)

`Waste.audit/2` reads slots and produces entries:

| Kind | Blocking? | Meaning |
|---|---|---|
| `:perishable_partial` | yes | The plan uses a fraction of a purchase unit. |
| `:batch_surplus` | yes | Cooked portions exceed eaters and no leftover claims them. |
| `:overbooked_leftovers` | yes | Eaters claim more portions than the batch cooks. |
| `:unknown_quantity` | no | A perishable line has no grams or purchase unit; weight unknown. |

The adversarial cases are tests: a half onion, a quarter cabbage, a partly used
herb bunch, and batch surplus without a leftover consumer.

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

Applying a proposal is plan-scoped and actor-bearing:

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
```

`WeekPlans.slots_ready?/1` is necessary but not sufficient. A future
`plan.approve` handler must call `Planner.approval_blockers/1` and refuse on a
non-empty list. There is no persisted approval state yet; it arrives with the
shopping-list wave.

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

- No planner LiveView or persisted approval yet; the gate is ready for the
  shopping/approval action.
- Discovered recipes must be imported before they can be selected.
- Soup-per-month is counted within the current week until planner history is
  queryable. Protein-variety shortfall is a score term, not an approval gate.
- Macro targets guide selection but are not an approval blocker; waste and slot
  readiness are.
- A multi-dish meal (entree plus side) is not yet represented as one group; the
  solver chooses one recipe per meal group.

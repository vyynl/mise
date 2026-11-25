# ADR 0014 — Meal tags, snack slots, and assumed intake

**Status:** Accepted (2026-11-25)
**Context:** Two planning gaps surfaced in the UI audit. First, slot eligibility
was derived from the culinary `role`, which cannot express "this soup is dinner
but not breakfast" and treats every `side` as a dinner component. Second, a user
who does not plan breakfast still eats breakfast; the solver targeted the whole
day as if every meal were open, so it over-filled lunch and dinner. Snacks were
not representable at all, yet many households snack daily.

## Decisions

### 1. Meal tags answer "when can this be planned"

`recipes` gains four booleans: `meal_breakfast`, `meal_lunch`, `meal_dinner`,
`meal_snacks`, default false. They are the planner's eligibility vocabulary.
`role` remains the culinary description (entree/side/dessert/component) and keeps
driving pairings, import defaults and presentation.

New and imported recipes start from a fixed role mapping:

| Role | Default tags |
|---|---|
| breakfast | breakfast |
| snack | lunch + snacks |
| entree, side, sauce | lunch + dinner |
| bread, drink | breakfast + lunch + dinner |
| dessert | snacks |
| component | none |

The form sends an explicit value for every tag, so a user can clear them all. A
recipe with no tags is never auto-planned and the UI says so. Existing rows are
backfilled with the same mapping in the migration.

**Why booleans:** the planner filters every candidate for every slot; a fixed
four-column vocabulary answers that without a join or preload on the selection
path.

### 2. Snacks are an optional fourth slot type

`Mise.Week.slot_types/0` and `Mise.WeekPlans.Slot` add `:snack` after dinner,
labelled "Snacks". Default availability remains breakfast/lunch/dinner, so no
snack slot is generated until a user checks the Snacks column for a weekday.
Variety tunables gain a `:snack` group with defaults for profiles created before
the column existed; an absent row reads the defaults.

Slot ordering, leftovers, batch math, readiness, the waste audit, shopping
derivation and narrative are generic over `Week.slot_types/0`. A planned snack
contributes ingredients to the shopping list like any other slot.

### 3. Assumed intake is a planner input, not a second target

`planning_fallback_meals` is owned by `Mise.Planning`:

```
id, profile_id, meal_type (breakfast|lunch|dinner|snacks),
name, kcal, protein_g, carbs_g, fat_g, enabled, timestamps
unique (profile_id, meal_type)
```

There is no day dimension: at most one row per meal type, applied every day.
Values are decimals. A row contributes only when it is enabled **and** all four
values are present; incomplete rows are ignored, never read as zero.

For each user/day the solver computes:

```
intake = eaten recipe macros
       + fallback macros for breakfast/lunch/dinner with no planned/eaten meal
       + the snacks fallback when no snack is planned/eaten
```

The target is unchanged. A planned or leftover meal suppresses its fallback as
soon as a recipe is assigned, so nothing is double-counted. A planned snack
**replaces** the snacks buffer for that day rather than adding to it.

`Mise.Planner.AssumedIntake.for_day/2` is the pure helper; the solver and the
owner dashboard use it. It runs only when `Planning.macro_targets/1` returns
`{:ok, target}`, so goals-off profiles are unaffected.

**Why not per-day overrides:** the user story is "on days I don't plan
breakfast, assume my usual". A per-day table would be a second planning UI and a
second source of truth for the same habit.

### 4. Safety boundary

Fallback macros and targets are owner-facing nutrition data. They are:

- applied silently when goals are enabled, regardless of `show_nutrition`;
- rendered only in the owner's Planning → Assumed meals section and dashboard
  overview, and only when `show_nutrition` is true;
- never rendered in shared plan, shopping, chat or public views;
- never part of a model prompt or model-produced card.

Every model output still passes `Mise.Nutrition.filter/2`.

### 5. Generation remains a proposal

Meal tags, snacks and assumed intake change selection only. The planner remains
deterministic, the Plan Next Week panel is ephemeral until Generate, applying a
proposal is the write, and approval still passes `Planner.approve/2` and its
waste gate.

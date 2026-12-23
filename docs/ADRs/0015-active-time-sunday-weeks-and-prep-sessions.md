# ADR 0015: Active cooking time, Sunday weeks, and prep sessions

**Status:** Accepted (2026-11-25)
**Supersedes:** the ISO-Monday boundary in
[ADR 0002](0002-planning-profiles.md) §5 and the “Monday” validation in
[ADR 0005](0005-router-actions.md) / [ADR 0009](0009-chat-surface.md).
**Context:** The planner could say “cook Monday, eat leftovers Tuesday”, but it
could not express the household's real workflow: do a Sunday lunch prep and eat
it Monday through Wednesday. Three gaps caused it:

1. A recipe's estimate was `prep + cook`, which treated oven/simmer time as
   kitchen capacity. A day could not be planned by hands-on minutes.
2. The solver checked each recipe against the cook's budget, never the sum of
   cook events on that day.
3. ISO Monday weeks put Sunday at the end, so Sunday prep could not feed Monday
   without cross-week links.

## Decisions

### 1. Sunday-start household weeks

`week_plans.week_start_date` is the **Sunday** that starts the week.
`Week.days/0` is `sun mon tue wed thu fri sat`; availability maps keep their
weekday keys, and the UI/agenda renders in that order. `Week.start/1` normalizes
any date to its Sunday and `Week.start?/1` replaces `Week.monday?/1`.

`/plans/:date` still accepts any date. It normalizes to the Sunday of that
household week, so an old Monday URL opens the same week instead of 404ing.

**Migration.** Each existing slot is re-homed to the Sunday week that contains
its date. An old Monday–Sunday plan therefore splits into the Sunday plan that
owns Monday–Saturday and the next Sunday plan that owns the old Sunday; plans
are merged when two old weeks contribute to the same Sunday week. A leftover
link that would cross the new week boundary is cleared and the slot becomes an
unassigned planned meal, so the plan asks for a new producer rather than keeping
an invalid reference. Approvals are cleared because the represented week
changed, and plan-generated shopping rows are detached from the old plan ids
rather than cascade-deleted so checked purchase history survives. The migration
is one-way (`down` is a no-op); reconstructing the old boundary would be
ambiguous.

**Why Sunday and not cross-week links:** the existing producer/leftover
primitive already knows how to cook once and feed later slots. Sunday start
keeps that primitive inside one plan, one approval gate and one waste audit. A
cross-week link would add a second week read, cross-plan validation and a
cross-plan approval rule for a single-household product.

### 2. Active time is explicit; elapsed time is separate

`recipes.active_minutes` is nullable and holds hands-on time for one batch.
`prep_minutes + cook_minutes` remains the **elapsed** time used for scheduling
and display. Import maps schema.org `prepTime` to both `prep_minutes` and
`active_minutes`, because prep is normally the hands-on phase.

Fallback for a legacy row without an explicit value:
`active_minutes`, else `prep_minutes`, else total elapsed. This is deliberately
conservative: a recipe with only `cookTime` is treated as hands-on until someone
corrects it. The number is never a nutrition value.

A batch scales both numbers by `batch_size`, counted once per producer or prep
session. This fixes the old inconsistency where the score multiplied by batch
size but eligibility did not.

### 3. The day budget is a hard constraint

For every `(cook, date)` the solver sums active minutes across all planned
producer slots and prep sessions assigned to that cook on that day. If the sum
exceeds the cook's weekday `time_budget_minutes`, the action is rejected. This
is not a score term. Elapsed time never reduces capacity.

The profile label changes from “Cook minutes” to “Active cook minutes”.

**Amendment (2026-12-21).** The weekday active-minute budget now constrains
dinner slots only. Breakfast, lunch, snacks and prep sessions are not charged
against the dinner budget. The planning profile page also lets an admin choose
another household member and edit that member's cooking and availability
defaults; non-admins edit only their own profile.

### 4. Prep sessions are typed producers

A `week_plan_prep_sessions` row is a cook event with a prep day, cook, recipe,
label and batch size. It has no eater. A leftover slot points at **exactly one**
producer: either an earlier slot (`leftover_of_slot_id`) or a prep session
(`prep_session_id`).

```
capacity   = batch_size * recipe.servings
consumers  = leftover slots with this prep_session_id
surplus    = capacity - consumers        (positive blocks, negative is overbooked)
shopping   = recipe ingredients * batch_size, once
active     = (active_minutes override || recipe active) * batch_size
```

Readiness requires a recipe and cook on the prep session; a consumer needs a
live prep session with a recipe. The waste audit, approval gate, shopping
derivation and narrative all read the same prep row.

### 5. The solver may propose a prep run deterministically

For the first group of a consecutive same-slot-type run that accepts leftovers,
the solver may cook the run's portions on the day before the first consumer,
capped at three days. The Sunday → Monday/Tuesday/Wednesday lunch case is the
canonical test. The run's slots become leftover consumers of one session.

The action is subject to the same meal-tag, skill, repeat, cuisine, soup, batch
and day-budget rules as a normal cook. Waste and surplus remain the first score
terms; once those (and macros, overlap and variety) tie, a prep session is
preferred over cooking the same batch on the first consumer's day. A prep
session with too few consumers produces surplus and loses on waste.

Applying a proposal creates only newly proposed prep rows and deletes rows the
solver dropped; existing rows are never re-inserted. Prep refs are resolved to
real ids in the same transaction as the consumer writes.

Prep sessions are never written by a model. Proposals are still
propose → preview → apply, and approval still passes `Planner.approve/2` and the
waste panel.

### 6. Pantry-staple waste policy

`ingredients.waste_tracked` defaults to true and is independent of
`is_perishable`. Turning it off means leftover purchase units of that
ingredient are not a waste-panel row and never block approval. Garlic is the
canonical example: a household that always keeps garlic should not fail a plan
for leaving some in the pantry. Shopping still includes the ingredient; only
the waste gate changes.

### 7. Safety boundary

Active/elapsed minutes, prep labels and portion counts are not nutrition data.
No calories, macros, targets or assumed values are added to the plan, prep,
shopping or public surfaces. The only nutrition path touched is the goal
scoring that already existed: a prep consumer resolves to the prep recipe, so
its macros are counted exactly like a leftover consumer's. Model prose still
passes `Nutrition.filter/2`, and `show_nutrition` still gates owner-only data.

## Consequences

- Existing plans are re-homed once; old Monday URLs resolve to their Sunday
  week. Approvals are cleared by the migration.
- A prep session is a real cook event and consumes the prep day's budget. The
  same batch is not charged to the days it feeds.
- A prep session with unclaimed portions is a blocking surplus row, exactly like
  an over-cooked batch.
- The week list, availability grids, narrative, router validation and fixtures
  are Sunday-first. `Week.monday/1` no longer exists.

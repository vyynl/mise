# ADR 0002 — Planning profiles and week plans

**Status:** Accepted (2026-11-18); §5 week boundary superseded by [ADR 0015](0015-active-time-sunday-weeks-and-prep-sessions.md)
**Context:** `mise-spec.md` §3 defines an optional 1:1 `PlanningProfile` per
user and a household `WeekPlan` with per-day, per-meal `Slot`s. §4 requires
preference capture to end in a frozen statement the user explicitly approves.
§5 makes the profile the planner's filter input (skill, time, availability,
variety). This ADR records the shape chosen for the first planning wave.

## Decisions

### 1. Two contexts, matching the §8 ownership table

`Mise.Planning` owns `planning_profiles`, `planning_variety_tunables` and
`planning_preference_statements`. `Mise.WeekPlans` owns `week_plans` and
`week_plan_slots`. The solver, waste audit and narrative renderer are a third
subsystem and stay out of both. The planner reads through
`Mise.Planning.InternalApi` and `Mise.WeekPlans.InternalApi`.

**Alternative:** one `Planning` context owning both tables. Rejected because
the §8 table assigns profiles and the household schedule to different
sub-agents, and a plan generator should not be able to change a profile in the
same module that writes slots.

### 2. Weekday maps are JSON text; variety tunables are rows

`availability` (`mon`..`sun` → meal list) and `time_budget_minutes`
(`mon`..`sun` → minutes) are stored as JSON text with dedicated `Ecto.Type`
modules that require all seven keys and reject unknown days or meals.
`planning_variety_tunables` is normalized, one row per meal type, unique with
the profile.

**Why:** the planner reads a profile whole, once per generation, and the UI
edits availability as one grid and budgets as one row of inputs. A normalized
availability table would add joins for a query nobody makes. Variety tunables
are the opposite: the planner filters per meal type and the UI edits three
independent groups, so rows keep the unique constraint and defaults explicit.

**Consequence:** availability cannot be filtered in SQL. Accepted — the planner
loads profiles into memory before solving.

### 3. Preference statements are versions, and approval is the only write

The current statement is the row with `superseded_at IS NULL`; a partial unique
index enforces at most one per profile. Approving supersedes the old row and
inserts the new one in a single transaction. The capture flow keeps its draft in
the LiveView session.

**Statements contain no goal or macro language.** Goals are structured fields
the planner reads only while `show_nutrition: true`. A frozen sentence such as
"my goal is to lose fat" would survive an opt-out and keep rendering to a user
who asked not to see nutrition, so the composer omits it entirely.
`renderable_statement/2` strips the known clause from statements approved by
earlier versions when the owner is no longer eligible to see it.

**Alternative:** a mutable `preference_statement` column on the profile.
Rejected: it cannot show history, cannot distinguish "approved" from "typed",
and makes an accidental save indistinguishable from an approval. The spec
requires the user to see and explicitly approve the frozen text.

**Alternative:** persist drafts. Rejected: drafts would be writes the user never
confirmed, which §4 forbids.

### 4. Goals are opt-in, applied silently, and rendered only with `show_nutrition`

`goals_opt_in` is per user. When it is on, `Mise.Planning.macro_targets/1`
produces targets for the planner regardless of `show_nutrition`; the display flag
governs *rendering*, not computation. `show_nutrition: false` therefore hides
every goal/metric/target surface (the block is absent, goal form fields are
ignored, statement goal language is filtered) while the plan is still computed
against the same targets.

**Why:** the spec's safety rule is "never *see* calories, macros, targets, or
nutrition commentary" (§1, §4) and explicitly keeps using targets silently for
opted-in users. The previous design conflated display with capability, so hiding
nutrition silently degraded the user's plans.

**Consequence:** goals can be configured while nutrition is displayed and keep
working after it is hidden; the goals block is unavailable while hidden, so
editing targets requires turning display back on. The planning LiveView
re-reads the flag on mount, in every handler, and on a PubSub notification, so a
flag change in another tab cannot leave goal content on screen. Goal and
body-metric values are not placed in the socket's assigns at all for a hidden
user, and the profile struct is not kept in assigns (handlers re-read it), so the
gate is "the data is not there", not "the template remembers".

### 5. Weeks are ISO weeks, unique per household

> **Superseded (2026-11-25):** household weeks now start on Sunday. See
> [ADR 0015](0015-active-time-sunday-weeks-and-prep-sessions.md).

`week_start_date` is always a Monday and globally unique (one household). Any
date passed to `ensure_week/1` is normalized to its Monday. A slot date must
fall inside `week_start..week_start+6`.

**Alternative:** per-user week plans. Rejected: the product is one household
planning one week together; the slot's `user_id` already expresses whose meal it
is.

### 6. A slot is one eater's meal; leftovers are a self-reference

`recipe_id` is the meal. `leftover_of_slot_id` models the spec's
`leftover_of_meal_id` without inventing a separate `Meal` table: the producing
slot *is* the meal. `batch_size` records how many batches to cook.

**Contrast:** `cook_user_id` is nullable while a week is drafted and required
before approval (`readiness_blockers/1`), because cook assignment is what
selects the skill and time filter. Readiness is necessary but not sufficient:
the waste audit gate is owned by the planner wave and must be added before any
approval action exists.

### 7. Source coherence is normalized, links and references are validated

Selecting `skip` clears cook, recipe and leftover link. Selecting `leftover`
clears the recipe. Selecting `planned` clears the leftover link. A leftover slot
must reference an existing slot in the same week, not itself, not from a later
date, and not a skipped slot. Cook and recipe ids are checked for existence in
the same pass, so a deleted member or recipe produces a form error instead of a
raised foreign-key constraint (with a constraint rescue as the last line of
defence). These are typed errors on the changeset, not silent corrections.

### 8. Slot edits are authorized per slot

Any signed-in household member may create and read a week plan. A slot may be
edited by its eater, its assigned cook, or an administrator
(`Mise.WeekPlans.authorize_slot_edit/2`). Every LiveView handler re-authorizes
against the database.

**Alternative:** household-wide edit rights. Rejected: it makes "skip my
breakfast on Friday" indistinguishable from a partner rewriting someone else's
week, and it would give the LiveView no meaningful authorization check.

## Consequences

- The planner gets one read API per context; the shopping list can consume the
  same slots later on approval.
- Profile defaults and per-week deviations cannot drift into each other: only
  `Mise.Planning` writes profiles, only `Mise.WeekPlans` writes slots.
- Nutrition content stays inside the planning context until a renderer passes it
  through `Nutrition.filter/2`; the filter now exists and is also the read-time
  gate for stored statements.
- `Recipes.InternalApi.get_recipes/1` was added so the slot grid resolves titles
  without an N+1 query; it is read-only and does not widen the recipe contract.
- Cross-context reads stay in the owning context's module: plans store user and
  recipe ids, and the LiveViews resolve names through `Accounts` and titles
  through `Recipes.InternalApi`. Nothing preloads another context's schema.

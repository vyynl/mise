# ADR 0006 — Meal planner: pool, deterministic solver, waste gate

**Status:** Accepted (2026-11-18)
**Context:** `mise-spec.md` §5 specifies a three-stage planner: an LLM-tagged
candidate pool, a deterministic selection stage with perishable-waste
minimization as the primary objective, and an LLM narrative. It also requires a
waste panel that blocks approval until every perishable partial and batch
surplus is fixed or explicitly acknowledged. §4 forbids nutrition leakage and
§8 forbids LLM writes. The planning wave delivered profiles, week plans, the
nutrition filter, the LLM boundary and the router; no planner existed.

## Decisions

### 1. A new `Mise.Planner` context, with one small owned table

`Mise.Planner` owns the pool, solver, waste audit, narrative and
`planner_waste_acknowledgements`. It never writes `week_plan_slots`: apply goes
through a narrow `Mise.WeekPlans.InternalApi.apply_plan/2` that validates every
slot in one transaction. Recipes and ingredients are read through their
`InternalApi`s.

**Why:** the §8 ownership table assigns the planner its own subsystem, and
splitting selection from slot validation keeps a bad solver from writing an
invalid week. The acknowledgement table is the only durable planner state needed
by the MVP waste panel.

**Alternative:** store the audit and acknowledgements on week-plan slots.
Rejected: a slot is an edible unit, not an audit row, and the fingerprint belongs
to the computed plan.

### 2. A cook event is a meal group

Slots are per eater, but a household cooks once for a meal. Open `planned` slots
are grouped by `(date, slot_type, leftover_preference)`. The solver chooses one
recipe for the group:
one member becomes the producer (`planned`, recipe, cook, batch) and the others
become `leftover` slots pointing at it. A `cook_own` eater is grouped separately
and always gets their own cook event. Existing leftover slots are fixed
consumers; a group that feeds an existing leftover must cook so the link never
dangles.

**Why:** naively batching each slot independently would cook a two-serving
recipe once per eater and waste a portion every night. `batch_size =
ceil(eaters / servings)` from the planning handoff only makes sense when
"eaters" is everyone eating from the batch.

**Consequence:** a same-meal partner can be a `leftover` slot on the same date.
That is a data-model word for "eats from the same batch", not a claim that the
food was cooked earlier.

### 3. One authoritative waste audit, read from slots

`Mise.Planner.Waste.audit/2` reads slots (after a prospective selection is
applied in memory, or the live plan after apply) and computes:

* perishable partials: `units = ceil(required_g / grams_per_unit)`,
  `waste = units * grams_per_unit - required_g`;
* batch surplus: `batch_size * servings - (producer eater + its leftover
  consumers)`;
* overbooked leftovers when eaters exceed cooked portions;
* unknown quantities as non-blocking warnings, never guesses.

The solver scores that same output and approval re-runs it. There is no second
waste formula.

**Fingerprints** include the amount (`ingredient:<id>:<waste_g>`,
`batch:<slot>:<surplus>`), so an acknowledgement cannot survive an edit that
changes the amount.

### 4. Selection is greedy plus local search, never an LLM

The objective is lexicographic: perishable waste, batch surplus, macro penalty
(protein first), ingredient overlap, protein/cuisine variety, cook time.
Greedy fills groups chronologically and can choose either to cook or to eat
leftovers from an earlier producer. Hill-climb/local search then revisits each
group with the rest fixed. If the preferred pool still wastes, the solver
re-runs with the full eligible pool and keeps the better audit.

**Why:** the spec explicitly forbids an LLM for selection; the waste constraint
must be enforceable and testable. The pool supplies preference-sensitive tags,
but the choice is deterministic and repeatable.

**Bounds:** `config :mise, :planner` caps the preferred pool and local-search
passes. At household scale (≤ ~30 groups) this is ample; a MIP remains a phase-2
option.

### 5. The pool uses the internal LLM audience

`Nutrition.filter/2` blocks nutrition-shaped **keys**, including legitimate
planning fields such as `core_proteins` and `salt`. Rather than weaken the
render gate, `Llm.propose/2` gains an explicit `:audience` (`:render` default,
`:internal`) carried on the proposal. Internal payloads go through
`Nutrition.filter_internal/1`, which permits those keys but still rejects
nutrition language in string values. The cache mode is separate (`internal` vs
`visible`/`hidden`).

**Consequence:** a pool proposal is never renderable. The narrative is a
separate render-audience call and passes through `Nutrition.filter/2` again.

### 6. Approval is a gate function, not a persisted state yet

`Planner.approval_blockers/1` combines `WeekPlans.readiness_blockers/1` with
every unacknowledged blocking waste row. `approvable?/1` is the only gate an
approval action may trust. `slots_ready?/1` remains necessary but not
sufficient. Accepting a row requires a signed-in household member, a non-empty
reason, and a fingerprint that resolves to a currently blocking live row.

`Planner.apply/3` is plan-scoped and actor-bearing: the proposal and target plan
must match, the actor must be a household user, and slot ids outside the plan
are rejected at the write boundary. This is a plan-level permission because the
planner fills every eater's slot; a LiveView still re-authorizes its actor.

**Deferred:** the persisted `approved_at`/approval event arrives with the
shopping-list wave, which is what consumes an approved plan. Shipping a fake
approval now would create a second state to migrate.

**Update (ADR 0007):** persisted approval has landed on `week_plans`, with the
planner UI and revocation on edit.

### 7. Narrative is deterministic facts plus filtered model prose

The renderer builds whole portion counts and cooked weights (grams or “weight
unknown”) from `Recipes.portion_weight/1`, asks the model for friendly prose,
then runs the result through `Nutrition.filter/2` with the viewer's flag. A
block or model failure falls back to deterministic lines, never raw model text.
The flag is a required option.

## Consequences

- The planner reads through three `InternalApi`s and writes only its own table
  plus validated slot updates.
- Every new candidate field that could reach a user must be rendered through the
  narrative path, not copied from the internal pool.
- Macro targets guide selection (protein shortfall first, then calorie
  deviation) but do not block approval; they are derived estimates, and waste —
  the spec's primary objective — is the approval gate.
- Soup-per-month is counted within the planned week until the shopping/planner
  history surface exists; the tunable is documented as a soft current-week
  proxy.
- Discovered dishes are recorded as `:needs_import` and are not selectable until
  they have local ingredient data.

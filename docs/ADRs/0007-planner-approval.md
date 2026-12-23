# ADR 0007: Planner UI, persisted approval, revocation on edit

**Status:** Accepted (2026-11-18)
**Context:** `mise-spec.md` §5 requires a waste panel that blocks approval until
every perishable partial and batch surplus is fixed or explicitly
acknowledged. ADR 0006 landed the gate (`Planner.approval_blockers/1`) but
deliberately shipped no persisted approval, because a fake approval would have
created a second state to migrate. The planner was also invisible: no LiveView
exposed propose, apply, the waste panel, or the narrative. The shopping list,
the consumer of an approved plan, could not be built honestly without an
approval state.

## Decisions

### 1. Approval is two columns on `week_plans`

`week_plans` gains `approved_at` (utc datetime) and `approved_by_id` (user,
nilified on delete). A separate `plan_approvals` table with an event trail was
rejected for this wave: the shopping list needs "is this plan approved", not
"who approved what when" history, and a single-household product gains nothing
from a join. The owner is `Mise.WeekPlans`, which already owns the plan and its
slots.

**Consequence:** there is no approval history. If auditing approvals becomes a
requirement, an append-only table can be added later without changing the
read side; the two columns remain the current-state cache.

### 2. The gate lives in `Planner`, the state write lives in `WeekPlans`

`Planner.approve/2` re-reads the live plan and slots, requires
`WeekPlans.readiness_blockers/1 == []` **and**
`Planner.approval_blockers/1 == []`, and only then calls
`WeekPlans.InternalApi.mark_approved/2`. `WeekPlans.mark_approved/2`
independently refuses an incomplete plan, so a direct call cannot approve a slot
missing a cook or recipe; only the waste half of the gate depends on the
planner. `Planner.unapprove/2` clears the state.

**Why:** the readiness check is cheap and belongs to the slot owner; the waste
audit composes readiness with perishable math and already lives in the planner.
Duplicating the readiness check is intentional defense in depth. The dependency
stays one-way (planner → week plans), so there is no cycle.

**Consequence:** a future chat `plan.approve` handler must call
`Planner.approve/2`, not set the columns directly.

### 3. Any slot write revokes approval

`WeekPlans.update_slot/2` clears `approved_at`/`approved_by_id` in the same
transaction as a successful slot update, including updates applied through
`apply_plan/2`. **Slot generation is a slot write too:** `ensure_week/1` clears
the approval when it inserts new slots for a newly added profile, and the caller
reconciles the shopping list. Approval asserts a specific set of slots; an edit
or a generated slot can change the waste audit, so the assertion is no longer
valid.

**Why not diff on edit and keep approval?** The spec allows diffing the
shopping list on edit, but keeping approval across an edit would let a plan that
now fails the waste gate continue to feed the list. Revoking is the honest
state; the user re-approves after reviewing the refreshed waste panel. The
shopping list still gets a diff: unchecked plan-generated items are removed and
regenerated on re-approval, while checked items are kept as purchase history.

**Consequence:** a note-only edit also revokes. That is one extra click, traded
for a rule that never leaves a stale approval behind. A concurrent edit between
the approval gate read and the state write is a narrow last-write-wins window
(SQLite single writer, household scale); an optimistic token can close it if
concurrent plan editing arrives.

### 4. Approval reconciliation is an explicit call, not a subscription

After approve/unapprove or a slot edit, the surface calls
`Mise.ShoppingList.sync_for_plan/1`. The shopping list reads approval and slots
through `WeekPlans.InternalApi` and writes only its own tables. The planner does
not call the shopping context, and the shopping context does not poll the
planner.

**Why:** keeping the dependency outward from the UI avoids coupling the planner
to a consumer that may not exist in every deployment. The cost is a documented
responsibility: every future path that changes slots or approval must reconcile.
The context moduledoc states it, and ADR 0008 records the derivation.

### 5. The planner page is the existing `/plans/:week_start`

`MiseWeb.PlanLive` gains the planner surface instead of adding a second route:
propose → preview → apply, the live waste panel with one acknowledgement form
per blocking row, approve/unapprove with the gate summary, and a *Show summary*
button for the narrative. The week summary is rendered on demand to keep model
cost explicit.

**Nutrition safety:** the candidate pool is internal data and is never placed in
the template; preview rows resolve recipe titles through
`Recipes.InternalApi`. The narrative is the only rendered model output and goes
through `Narrative.render/2` (which filters). A `planning:user:<id>` broadcast
clears a rendered summary when the viewer's `show_nutrition` changes.

**Consequence:** the page stays a single LiveView with extracted panels. Every
write handler re-authorizes through `MiseWeb.LiveAuth`; the disconnected mount
queries nothing.

## Consequences

- Approval is a first-class state that the shopping list can consume.
- Editing a plan after approval is safe: the approval disappears and the derived
  list is reconciled.
- The UI never renders pool payloads or unfiltered model prose.
- The chat surface calls the same `Planner.approve/2` through typed handlers and
  re-authorizes its actor; it never sets the approval columns directly.

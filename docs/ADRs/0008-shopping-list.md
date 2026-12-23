# ADR 0008: Shopping list: a derived projection with live co-edit

**Status:** Accepted (2026-11-18)
**Context:** `mise-spec.md` §3 specifies one rolling household shopping list that
also holds plan-generated items, grouped by category, co-edited live, with
optimistic checkboxes. §5 makes approval the point where a week plan becomes a
list. §8 requires cross-context writes to go through typed boundaries and every
optimistic update to have a revert path. No shopping context existed.

## Decisions

### 1. `Mise.ShoppingList` owns the shopping tables

The new context owns `shopping_lists`, `shopping_items` and (from the Master
List wave) `shopping_master_items`. It reads recipes
through `Recipes.InternalApi` and slots/approval through
`WeekPlans.InternalApi`; it never writes another context's tables. The product
is one household, so a single default list row is created lazily on the first
write; reading an empty list writes nothing.

**Why a list row at all?** It gives items a stable owner and leaves room for
per-week lists later without a data migration. The current UI always resolves
the default list.

### 2. Client-generatable UUIDs; offline replay by UUID

Every item stores a unique `uuid` generated with `Ecto.UUID.generate/0` at
insert; the offline client generates it for a queued add. The integer id is the
internal key; the UUID is the replay identity. `get_item_by_uuid/1` and the
typed replay boundary are specified in
[ADR 0010](0010-offline-replay.md).

### 3. Plan items are derived, never duplicated by hand

`sync_for_plan/1` is the only plan → list path and runs after approve,
unapprove, and any slot edit:

- **approved:** desired items are built from `planned` producer slots only.
  Each recipe's `core_ingredients` are multiplied by the slot's `batch_size`.
  Pairings are recipe links, not ingredient lines, so they are excluded
  structurally. Spices are ordinary core lines and are included with a quantity;
  shopping items never store macro fields.
- **not approved:** unchecked plan-generated items are removed; checked items
  stay as purchase history.

Plan-generated rows carry `source: :plan_generated`, `week_plan_id`, and a stable
`key` (`ingredient:<id>:<unit>` or `raw:<name>:<unit>`). Reconciliation compares
desired keys with existing rows:

- missing key → insert;
- existing unchecked → update name/quantity/unit/category;
- existing checked → keep untouched (already bought);
- existing unchecked but no longer desired → delete;
- manual, rolling, and chat items are never read or written by this path.

**Why a key rather than name matching?** A plan may be re-synced repeatedly; the
key makes the operation idempotent and survives a recipe title or ingredient
name edit. The unique `(week_plan_id, key)` index is the database backstop.

### 4. Quantities follow the planner's purchase-unit math

Every resolved recipe amount converts through the ingredient conversion
pipeline (mass, volume via density or unit conversion, count via the count
factor) into grams before aggregation. Requirements for the same ingredient,
even when one recipe uses a count unit and another uses grams, sum into **one
item in the ingredient's default purchase unit** and round once
(`ceil(required_g / default_grams_per_unit)`). Two recipes needing 75 g of onion
buy one 150 g onion, not two; a gram line and a count line for onion still merge
into one row. Only a line that cannot be converted falls back to its own
quantity and unit. An unresolved raw line becomes a `raw:` item with its raw
text, inferred category, and line quantity. A missing amount stays nil; the
list never guesses a weight.

**Why not show the exact required grams?** The list is a buying list. Whole
purchase units match what a shopper can actually put in the cart and match the
waste panel's arithmetic. The audit remains the source of truth for waste;
the list is the shopping projection of the same numbers.

### 5. Live co-edit uses PubSub; optimistic checkboxes use a compare-and-set

Every committed write broadcasts on `shopping:household`; each open list reloads
on the message. The checkbox handler:

1. finds the item in socket assigns and paints the new state immediately;
2. calls `ShoppingList.toggle_item(id, user, expected_checked)`;
3. on success reloads from the database;
4. on `{:error, :stale}` restores the previous assigns, reloads, and explains
   that someone else changed the item.

The context's toggle is a single compare-and-set update (`WHERE id = ? AND
checked = ?`), so a concurrent co-editor cannot be silently overwritten. Every
handler still re-authorizes through `MiseWeb.LiveAuth`.

**Limitation:** without a client hook the online first paint still waits for the
LiveView round trip; "optimistic" here means socket state changes before the
write and is restored on rejection. The offline hook (ADR 0010) paints from the
queued operation while the socket is down without changing this live contract.

### 6. Grouping and presentation

Items are grouped by the ingredient category vocabulary
(`Mise.Ingredients.Categories`); every category is present, including empty
"Nothing yet." sections, and items are sorted alphabetically within each
category. The view has **Shopping List** (all items, checked and unchecked) and
**Master List** buttons; plan items carry a small "from plan" badge rather than
dominating the list. Categories can be dragged to reorder, with the per-member
order kept in `localStorage`. Tapping a row toggles its check state, and
**Clear bought** removes checked items from the current shopping list.

Plan-generated rows are **checked** when bought, or removed by unapproving or
editing the week. Manual and rolling rows can be dragged to another category.
Plan-generated rows stay fixed to the plan category (drag moves are refused)
and have no per-row delete because reconciliation owns them. A future "I already
have this" action should record a dismissed key rather than hard-delete the
derived row.

### 7. Master list of every item ever logged

`shopping_master_items` is a per-household checklist of every catalog
ingredient and every manual shopping item name ever logged, keyed by normalized
name with an optional ingredient link, default quantity and default unit. Rows
are created lazily when the Master tab loads, when an item is added or replayed,
and when a plan item is created, so deleting a shopping row does not erase its
master entry.

Checking a master row adds a `:rolling` shopping item using the saved defaults;
unchecking removes matching rolling/manual/chat rows. Items that exist only
because of an approved plan refuse the uncheck (`:plan_generated_item`) because
plan reconciliation owns them. The **Master List** view edits default
quantity/unit inline, shares the per-member drag-reordered category order, and
lets non-plan rows drag to another category; like a shopping-row move, that
updates the linked Pantry ingredient and matching non-plan shopping rows.
Plan-only master rows refuse the move (`:plan_generated_item`), and matching
plan-generated rows stay on the plan category until reconciliation updates them.

## Consequences

- The shopping list can be rebuilt from approval state at any time; there is no
  second authoritative copy of the plan.
- Checked plan items survive unapproval and reapproval as purchase history.
  **Clear bought** is the explicit action that removes checked rows, including
  checked plan-generated rows, from the current list; a later plan
  reconciliation can re-add a still-planned item.
- Plan deletion cascades plan-generated items (`week_plan_id` FK). Manual items
  are unaffected.
- The offline outbox replays by UUID through
  `ShoppingList.replay_operation/2` / `replay_batch/2`; it calls the same write
  rules, not SQL. See [ADR 0010](0010-offline-replay.md).
- No planner or recipe code learns about shopping; the UI orchestrates approval
  and reconciliation.

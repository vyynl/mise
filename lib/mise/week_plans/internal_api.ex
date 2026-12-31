defmodule Mise.WeekPlans.InternalApi do
  @moduledoc """
  Typed boundary for the meal planner and shopping list.

  The planner reads slots, assigns a recipe to a slot, and asks whether every
  slot is complete. It never writes the tables directly. Slot readiness is not
  approval: the waste audit gate belongs to the planner wave.
  """

  alias Mise.WeekPlans

  def get_week_plan(id), do: WeekPlans.get_week_plan(id)
  def get_week_plan_by_week_start(date), do: WeekPlans.get_week_plan_by_week_start(date)

  def slots(week_plan), do: WeekPlans.list_slots(week_plan)
  def get_slot(id), do: WeekPlans.get_slot(id)
  def last_cooked_on(recipe_id), do: WeekPlans.last_cooked_on(recipe_id)

  @doc "Dishes per slot id, with legacy single-recipe slots synthesized."
  def dishes(week_plan), do: WeekPlans.list_dishes(week_plan)

  @doc "Replaces dishes on a slot."
  def set_slot_dishes(slot, attrs_list), do: WeekPlans.set_slot_dishes(slot, attrs_list)

  @doc "Batch-prep producers for a plan."
  def prep_sessions(week_plan), do: WeekPlans.list_prep_sessions(week_plan)

  @doc "Attaches a recipe to a slot and marks it `planned`."
  def assign_recipe(slot, recipe_id), do: WeekPlans.assign_recipe(slot, recipe_id)

  @doc "Assigns the cook whose skill and time budget filter candidates."
  def assign_cook(slot, user_id), do: WeekPlans.assign_cook(slot, user_id)

  @doc """
  Applies a whole planner selection atomically (`%{slot_id => attrs}`).

  The planner owns selection; this context owns slot validation and writes. The
  plan id scopes the write: an update for a slot outside the plan is rejected
  rather than silently applied. Prep sessions are inserted first and slot
  updates may reference them with `:prep_session_ref`.
  """
  def apply_plan(week_plan_id, slot_updates, prep_sessions \\ [], prep_deletions \\ []),
    do: WeekPlans.apply_plan(week_plan_id, slot_updates, prep_sessions, prep_deletions)

  @doc """
  Slot-completeness problems as `{slot, reason}` pairs.

  Necessary but **not sufficient** for approval: the meal planner must also
  resolve the perishable-waste audit, which this context does not model yet.
  """
  def readiness_blockers(week_plan), do: WeekPlans.readiness_blockers(week_plan)

  @doc "All slots complete. Does not imply the waste gate passed."
  def slots_ready?(week_plan_or_slots), do: WeekPlans.slots_ready?(week_plan_or_slots)

  @doc "Whether the plan carries a persisted approval."
  def approved?(week_plan), do: WeekPlans.approved?(week_plan)

  @doc """
  Persists approval after the caller has checked the planner's waste gate.

  Use `Mise.Planner.approve/2`, not this function: it adds the perishable-waste
  audit. This layer still refuses an incomplete plan.
  """
  def mark_approved(week_plan, user), do: WeekPlans.mark_approved(week_plan, user)

  @doc "Clears a persisted approval. Slots are untouched."
  def mark_unapproved(week_plan), do: WeekPlans.mark_unapproved(week_plan)
end

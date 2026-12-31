defmodule Mise.Freezer.InternalApi do
  @moduledoc "Typed boundary for planner/shopping/week-plan freezer integration."

  alias Mise.Freezer

  def list_available, do: Freezer.list_available()
  def get_batch(id), do: Freezer.get_batch(id)
  def suggest_remaining(servings, opts \\ []), do: Freezer.suggest_remaining(servings, opts)

  def validate_allocation(entries, plan_id \\ nil),
    do: Freezer.validate_allocation(entries, plan_id)

  def deduct_for_plan(plan_id, entries), do: Freezer.deduct_for_plan(plan_id, entries)

  def release_for_plan(plan_id, today \\ Date.utc_today()),
    do: Freezer.release_for_plan(plan_id, today)

  def mark_dish_consumed(slot_id, dish_id \\ nil),
    do: Freezer.mark_dish_consumed(slot_id, dish_id)
end

defmodule Mise.Intents do
  @moduledoc """
  Stable chat intent IDs from `mise-spec.md` §6.

  This is the neutral vocabulary shared by the router, the prompt registry and
  the turn log. It deliberately has no dependencies, so the LLM boundary does
  not have to import router code to know what an intent is called.

  IDs are strings: they are persisted in proposals, prompts and logs, and a
  string cannot exhaust the atom table.
  """

  @ids ~w(
    shopping.add shopping.check shopping.remove shopping.move_category
    recipe.import_url recipe.import_photo recipe.discover recipe.create recipe.adapt recipe.edit
    recipe.split recipe.pair
    plan.propose plan.approve plan.edit_slot plan.waste_resolve
    availability.set availability.override_week
    profile.prefs_capture profile.goals_set
    qa.general
  )

  @doc "Every chat intent ID, in spec order."
  def ids, do: @ids
end

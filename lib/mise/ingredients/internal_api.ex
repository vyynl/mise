defmodule Mise.Ingredients.InternalApi do
  @moduledoc """
  Typed boundary for other contexts (Recipes, Planner, ShoppingList).

  Cross-context writes go through these functions; nobody else touches the
  `ingredients` table. Keep this surface narrow and intentional.
  """

  alias Mise.Ingredients
  alias Mise.Ingredients.Ingredient

  @doc "Returns an ingredient by id, or nil."
  def get_ingredient(id), do: Ingredients.get_ingredient(id)

  @doc "Finds or generic-seeds an ingredient referenced by a recipe."
  def find_or_create_stub(name, opts \\ []), do: Ingredients.find_or_create_stub(name, opts)

  @doc "Returns `{unit, grams_per_unit}` purchase defaults for waste math."
  def purchase_unit(%Ingredient{} = ingredient) do
    {ingredient.default_unit, ingredient.default_grams_per_unit}
  end

  @doc "Planner macros, with spices zeroed. Returns `{:ok, macros}` or `:unknown`."
  def planner_macros(%Ingredient{} = ingredient), do: Ingredient.planner_macros(ingredient)
end

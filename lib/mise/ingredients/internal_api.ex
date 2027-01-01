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

  @doc "Batch ingredient lookup by id, keyed by id."
  def get_ingredients(ids), do: Ingredients.get_ingredients(ids)

  @doc "All catalog ingredients, ordered by name. Read-only."
  def list_ingredients, do: Ingredients.list_ingredients()

  @doc "Finds or generic-seeds an ingredient referenced by a recipe."
  def find_or_create_stub(name, opts \\ []), do: Ingredients.find_or_create_stub(name, opts)

  @doc "Purchase-unit defaults implied by an imported ingredient line."
  def import_defaults(name, parsed), do: Ingredients.import_defaults(name, parsed)

  @doc "Fills nil purchase defaults on a generic pending stub."
  def enrich_stub_defaults(ingredient, opts),
    do: Ingredients.enrich_stub_defaults(ingredient, opts)

  @doc "Enqueues USDA name-prefill jobs for pending ingredient ids."
  def enqueue_usda_prefill(ids), do: Ingredients.enqueue_usda_prefill(ids)

  @doc "Ranked match candidates for an imported name (max 3, best first)."
  def match_candidates(name, opts \\ []), do: Ingredients.match_candidates(name, opts)

  @doc "Best ranked match above the auto-link threshold, or nil."
  def auto_match(name, opts \\ []), do: Ingredients.auto_match(name, opts)

  @doc "Adds a cleaned import name as an alias on a confirmed match."
  def learn_alias(ingredient, name), do: Ingredients.learn_alias(ingredient, name)

  @doc "Converts an entered amount to grams through a known table or density."
  def grams_for(ingredient, quantity, unit, dimension, opts \\ []) do
    Ingredients.grams_for(ingredient, quantity, unit, dimension, opts)
  end

  @doc "Batch conversion rows keyed by ingredient id."
  def conversions_for(ingredient_ids), do: Ingredients.conversions_for(ingredient_ids)

  @doc "Returns `{unit, grams_per_unit}` purchase defaults for waste math."
  def purchase_unit(%Ingredient{} = ingredient) do
    {ingredient.default_unit, ingredient.default_grams_per_unit}
  end

  @doc "Planner macros, with spices zeroed. Returns `{:ok, macros}` or `:unknown`."
  def planner_macros(%Ingredient{} = ingredient), do: Ingredient.planner_macros(ingredient)

  @doc "True when `unit` is one of the catalog's count units (clove, breast, each, …)."
  def count_unit?(unit), do: Ingredient.count_unit?(unit)

  @doc """
  Updates a catalog ingredient's category.

  Used when a linked shopping-list row is dragged to another category so the
  Pantry record and future shopping rows use the same category.
  """
  def update_category(ingredient_id, category) when is_integer(ingredient_id) do
    case Ingredients.get_ingredient(ingredient_id) do
      nil ->
        {:error, :not_found}

      %Ingredient{} = ingredient ->
        Ingredients.update_ingredient(ingredient, %{category: category})
    end
  end

  def update_category(_ingredient_id, _category), do: {:error, :not_found}
end

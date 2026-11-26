defmodule Mise.Recipes.InternalApi do
  @moduledoc """
  Typed boundary used by the planner, shopping list and router.

  Reads are cheap and side-effect free; imports and edits stay inside
  `Mise.Recipes`.
  """

  alias Mise.Recipes

  def get_recipe(id), do: Recipes.get_recipe(id)
  def get_recipe_by_slug(slug), do: Recipes.get_recipe_by_slug(slug)

  @doc "Catalog recipes, optionally filtered (`:query`, `:role`, `:cuisine`)."
  def list_recipes(opts \\ []), do: Recipes.list_recipes(opts)

  @doc "Recipe search by title, cuisine, or ingredient text."
  def search_recipes(term, opts \\ []), do: Recipes.search_recipes(term, opts)

  @doc "Bulk id → recipe lookup for rendering lists without N+1 queries."
  def get_recipes(ids), do: Recipes.list_recipes_by_ids(ids)

  @doc "Core ingredient lines, preloaded with their catalog ingredient."
  def core_ingredients(recipe), do: Recipes.core_ingredients(recipe)

  @doc "Cooked portion weight per serving, or `:unknown`."
  def portion_weight(recipe), do: Recipes.portion_weight(recipe)

  @doc "Whether a recipe's role may fill the given slot type."
  def slot_compatible?(recipe, slot_type), do: Recipes.slot_compatible?(recipe, slot_type)

  @doc "Component recipes (genuine parts) and recommendation links."
  def components(recipe), do: Recipes.components(recipe)
  def recommendations(recipe), do: Recipes.recommendations(recipe)

  @doc "Reassigns recipe lines and ingredient links during a catalog merge."
  def reassign_ingredient(from_id, to_id), do: Recipes.reassign_ingredient(from_id, to_id)

  @doc "Removes recommendation links that point at a deleted ingredient."
  def forget_ingredient(ingredient_id), do: Recipes.forget_ingredient(ingredient_id)
end

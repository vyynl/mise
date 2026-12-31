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

  @doc "Updates a recipe through its changeset and structured ingredient rows."
  def update_recipe(recipe, attrs), do: Recipes.update_recipe(recipe, attrs)

  @doc "Marks the given recipe ids public (cookbook publish cascade)."
  def publish_recipes(ids), do: Recipes.publish_recipes(ids)

  @doc "Adds a composition or recommendation link from a recipe."
  def add_link(recipe, attrs), do: Recipes.add_link(recipe, attrs)

  @doc "Creates component recipes and links each one to its parent."
  def split_recipe(parent, components, user), do: Recipes.split_recipe(parent, components, user)

  @doc "Bulk id → recipe lookup for rendering lists without N+1 queries."
  def get_recipes(ids), do: Recipes.list_recipes_by_ids(ids)

  @doc "Core ingredient lines, preloaded with their catalog ingredient."
  def core_ingredients(recipe), do: Recipes.core_ingredients(recipe)

  @doc "Core lines plus component sub-recipes scaled relative to one parent batch."
  def expanded_ingredients(recipe, opts \\ []), do: Recipes.expanded_ingredients(recipe, opts)

  @doc "Cooked portion weight per serving, or `:unknown`."
  def portion_weight(recipe), do: Recipes.portion_weight(recipe)

  @doc "Whether a recipe's role may fill the given slot type."
  def slot_compatible?(recipe, slot_type), do: Recipes.slot_compatible?(recipe, slot_type)

  @doc "Component recipes (genuine parts) and recommendation links."
  def components(recipe), do: Recipes.components(recipe)
  def recommendations(recipe), do: Recipes.recommendations(recipe)
  def suggested_companions(recipe), do: Recipes.suggested_companions(recipe)
  def substitutes(recipe), do: Recipes.substitutes(recipe)

  @doc "Reassigns recipe lines and ingredient links during a catalog merge."
  def reassign_ingredient(from_id, to_id), do: Recipes.reassign_ingredient(from_id, to_id)

  @doc "Removes recommendation links that point at a deleted ingredient."
  def forget_ingredient(ingredient_id), do: Recipes.forget_ingredient(ingredient_id)

  @doc "Aggregate rating signals for planner preference and repeat rules."
  def rating_summaries(recipe_ids, opts \\ []), do: Recipes.rating_summaries(recipe_ids, opts)

  @doc "One recipe's aggregate rating summary."
  def rating_summary(recipe_id, opts \\ []), do: Recipes.rating_summary(recipe_id, opts)

  @doc "A member's own rating comments for chat/planner taste context."
  def taste_notes_for_user(user_id, opts \\ []),
    do: Recipes.taste_notes_for_user(user_id, opts)

  @doc "One member's rating for a recipe."
  def get_recipe_rating(recipe_id, user_id),
    do: Recipes.get_recipe_rating(recipe_id, user_id)
end

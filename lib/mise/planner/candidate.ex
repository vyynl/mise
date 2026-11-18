defmodule Mise.Planner.Candidate do
  @moduledoc """
  A recipe the solver may choose, plus the pool's planning tags.

  `recipe` is kept for ingredient/servings reads inside the planner; it is
  internal data and is never rendered. `source` is `:llm` when the pool model
  tagged the recipe, `:catalog` when it is a deterministic local fallback, and
  `:needs_import` for a discovered dish that has no local ingredient data and is
  therefore not selectable.
  """

  @type t :: %__MODULE__{
          recipe_id: integer() | nil,
          recipe: Mise.Recipes.Recipe.t() | nil,
          title: String.t(),
          role: atom(),
          cuisine: String.t() | nil,
          servings: pos_integer(),
          est_skill_required: 1..5,
          est_time_minutes: non_neg_integer(),
          core_proteins: [String.t()],
          perishable_ingredients: [map()],
          source: :llm | :catalog | :needs_import
        }

  defstruct [
    :recipe_id,
    :recipe,
    :title,
    :role,
    :cuisine,
    :servings,
    :est_skill_required,
    :est_time_minutes,
    :core_proteins,
    :perishable_ingredients,
    source: :catalog
  ]

  @doc """
  Builds a candidate from a recipe, applying pool tags over deterministic
  defaults. Unknown tag values fall back to the recipe, never to a guess about
  nutrition.
  """
  def from_recipe(%Mise.Recipes.Recipe{} = recipe, tags \\ %{}) do
    tags = Map.new(tags)

    %__MODULE__{
      recipe_id: recipe.id,
      recipe: recipe,
      title: Map.get(tags, :title) || recipe.title,
      role: Map.get(tags, :role) || recipe.role,
      cuisine: Map.get(tags, :cuisine) || recipe.cuisine,
      servings: recipe.servings || 1,
      est_skill_required: Map.get(tags, :est_skill_required) || 1,
      est_time_minutes: Map.get(tags, :est_time_minutes) || default_minutes(recipe),
      core_proteins: Map.get(tags, :core_proteins) || [],
      perishable_ingredients: Map.get(tags, :perishable_ingredients) || [],
      source: Map.get(tags, :source, :catalog)
    }
  end

  defp default_minutes(recipe) do
    (recipe.prep_minutes || 0) + (recipe.cook_minutes || 0)
  end
end

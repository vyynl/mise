defmodule Mise.Planner.Candidate do
  @moduledoc """
  A recipe the solver may choose, plus the pool's planning tags.

  `recipe` is kept for ingredient/servings reads inside the planner; it is
  internal data and is never rendered. `source` is `:llm` when the pool model
  tagged the recipe, `:catalog` when it is a deterministic local fallback, and
  `:needs_import` for a discovered dish that has no local ingredient data and is
  therefore not selectable.
  """

  alias Mise.Recipes.Recipe

  @type t :: %__MODULE__{
          recipe_id: integer() | nil,
          recipe: Mise.Recipes.Recipe.t() | nil,
          title: String.t(),
          role: atom(),
          cuisine: String.t() | nil,
          servings: pos_integer(),
          est_skill_required: 1..5,
          est_active_minutes: non_neg_integer() | nil,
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
    :est_active_minutes,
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
  def from_recipe(%Recipe{} = recipe, tags \\ %{}) do
    tags = Map.new(tags)

    %__MODULE__{
      recipe_id: recipe.id,
      recipe: recipe,
      title: value(tags, :title, recipe.title),
      role: value(tags, :role, recipe.role),
      cuisine: value(tags, :cuisine, recipe.cuisine),
      servings: recipe.servings || 1,
      est_skill_required: value(tags, :est_skill_required, 1),
      est_active_minutes:
        value(tags, :est_active_minutes, fn -> Recipe.active_minutes(recipe) end),
      est_time_minutes: value(tags, :est_time_minutes, fn -> Recipe.elapsed_minutes(recipe) end),
      core_proteins: value(tags, :core_proteins, []),
      perishable_ingredients: value(tags, :perishable_ingredients, []),
      source: Map.get(tags, :source, :catalog)
    }
  end

  defp value(tags, key, fallback) when is_function(fallback, 0),
    do: Map.get(tags, key) || fallback.()

  defp value(tags, key, fallback), do: Map.get(tags, key) || fallback

  @doc "Hands-on minutes per batch, falling back to elapsed time."
  def active_minutes(%__MODULE__{est_active_minutes: minutes}) when is_integer(minutes),
    do: max(minutes, 0)

  def active_minutes(%__MODULE__{est_time_minutes: minutes}) when is_integer(minutes),
    do: max(minutes, 0)

  def active_minutes(_candidate), do: 0

  @doc "Elapsed minutes per batch."
  def elapsed_minutes(%__MODULE__{est_time_minutes: minutes}) when is_integer(minutes),
    do: max(minutes, 0)

  def elapsed_minutes(_candidate), do: 0
end

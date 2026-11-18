defmodule Mise.Recipes.RecipeIngredient do
  @moduledoc """
  One structured ingredient line on a recipe.

  `raw_text` is always preserved. `ingredient_id` is the resolved catalog entry
  (a generic stub when the importer created it). Pairings are not represented
  here — they live in `RecipeLink`, which keeps them out of core ingredients.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "recipe_ingredients" do
    field :raw_text, :string
    field :quantity, :decimal
    field :unit, :string
    field :grams, :decimal
    field :display_order, :integer, default: 0

    belongs_to :recipe, Mise.Recipes.Recipe
    belongs_to :ingredient, Mise.Ingredients.Ingredient

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(recipe_ingredient, attrs) do
    recipe_ingredient
    |> cast(attrs, [
      :recipe_id,
      :ingredient_id,
      :raw_text,
      :quantity,
      :unit,
      :grams,
      :display_order
    ])
    |> validate_required([:recipe_id, :raw_text])
    |> validate_number(:quantity, greater_than: 0)
    |> validate_number(:grams, greater_than_or_equal_to: 0)
  end
end

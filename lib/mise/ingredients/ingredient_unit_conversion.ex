defmodule Mise.Ingredients.IngredientUnitConversion do
  @moduledoc """
  A per-ingredient grams-per-unit factor for volume and count units.

  Examples: cumin `tsp → 2.1 g`, flour `cup → 120 g`, onion `each → 150 g`.
  This is deliberately separate from `default_unit`/`default_grams_per_unit`,
  which describe purchase units for waste math. A missing row means the importer
  keeps the entered dimension and leaves grams nil instead of guessing.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @sources [:manual, :seed, :density]

  schema "ingredient_unit_conversions" do
    field :unit, :string
    field :grams_per_unit, :decimal
    field :source, Ecto.Enum, values: @sources, default: :manual

    belongs_to :ingredient, Mise.Ingredients.Ingredient

    timestamps(type: :utc_datetime)
  end

  def changeset(conversion, attrs) do
    conversion
    |> cast(attrs, [:ingredient_id, :unit, :grams_per_unit, :source])
    |> validate_required([:ingredient_id, :unit, :grams_per_unit])
    |> validate_length(:unit, max: 40)
    |> validate_number(:grams_per_unit, greater_than: 0)
    |> unique_constraint([:ingredient_id, :unit])
  end
end

defmodule Mise.Recipes.RecipeLink do
  @moduledoc """
  The composition graph between recipes and ingredients.

  * `component_of` — `from_recipe_id` is a genuine part of `to_id`. The parent's
    public JSON-LD lists the component by name, not its raw ingredients.
  * `pairing` / `served_with` / `substitute` — recommendations. They render as
    links but are **excluded** from the parent's `recipeIngredient`, so a
    Built With Science import picks up only the core dish.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @to_types [:recipe, :ingredient]
  @link_types [:component_of, :pairing, :served_with, :substitute]

  schema "recipe_links" do
    field :to_type, Ecto.Enum, values: @to_types
    field :to_id, :integer
    field :link_type, Ecto.Enum, values: @link_types
    field :display_order, :integer, default: 0

    belongs_to :from_recipe, Mise.Recipes.Recipe

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(link, attrs) do
    link
    |> cast(attrs, [:from_recipe_id, :to_type, :to_id, :link_type, :display_order])
    |> validate_required([:from_recipe_id, :to_type, :to_id, :link_type])
    |> validate_inclusion(:to_type, @to_types)
    |> validate_inclusion(:link_type, @link_types)
    |> unique_constraint([:from_recipe_id, :to_type, :to_id, :link_type])
  end

  def component_types, do: [:component_of]
  def recommendation_types, do: [:pairing, :served_with, :substitute]

  def to_types, do: @to_types
  def link_types, do: @link_types
end

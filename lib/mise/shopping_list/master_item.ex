defmodule Mise.ShoppingList.MasterItem do
  @moduledoc """
  One recurring item in the household's master shopping list.

  The master list records every catalog ingredient and every manual shopping
  item name ever logged, with an optional default quantity/unit. Checking a
  master row adds a rolling shopping item with that default; unchecking removes
  the rolling/manual rows. Changing the default here affects future adds.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @categories Mise.Ingredients.Categories.categories()

  schema "shopping_master_items" do
    field :name, :string
    field :name_key, :string
    field :ingredient_id, :integer
    field :category, Ecto.Enum, values: @categories, default: :misc
    field :default_quantity, :decimal
    field :unit, :string

    timestamps(type: :utc_datetime)
  end

  def changeset(item, attrs) do
    item
    |> cast(attrs, [:name, :name_key, :ingredient_id, :category, :default_quantity, :unit])
    |> validate_required([:name, :name_key, :category])
    |> validate_length(:name, min: 1, max: 200)
    |> validate_length(:unit, max: 24)
    |> validate_finite_quantity()
    |> validate_number(:default_quantity, greater_than_or_equal_to: 0)
    |> unique_constraint(:name_key)
    |> foreign_key_constraint(:ingredient_id)
  end

  defp validate_finite_quantity(changeset) do
    case get_field(changeset, :default_quantity) do
      %Decimal{} = quantity ->
        if Decimal.nan?(quantity) or Decimal.inf?(quantity) do
          add_error(changeset, :default_quantity, "must be a finite number")
        else
          changeset
        end

      _other ->
        changeset
    end
  end

  def categories, do: @categories
end

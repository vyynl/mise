defmodule Mise.ShoppingList.List do
  @moduledoc """
  One household shopping list.

  The product is a single household, so `Mise.ShoppingList` keeps one active
  list. The row exists so items have a stable owner and a future multi-list
  surface does not need a migration; the list itself carries no state beyond
  its name.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "shopping_lists" do
    field :name, :string

    has_many :items, Mise.ShoppingList.Item, foreign_key: :shopping_list_id

    timestamps(type: :utc_datetime)
  end

  def changeset(list, attrs) do
    list
    |> cast(attrs, [:name])
    |> validate_required([:name])
    |> validate_length(:name, min: 1, max: 80)
    |> unique_constraint(:name)
  end
end

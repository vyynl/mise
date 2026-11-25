defmodule Mise.ShoppingList.Item do
  @moduledoc """
  One line on the household shopping list.

  | Field | Meaning |
  |---|---|
  | `uuid` | Client-generatable identifier; the offline outbox replays it. |
  | `key` | Derivation key for plan-generated items, so a re-sync updates instead of duplicating. |
  | `source` | `plan_generated`, `rolling`, `manual` or `chat`. Only plan-generated rows are reconciled by the planner. |
  | `week_plan_id` | The plan an item was derived from; nil for rolling/manual/chat items. |
  | `checked`/`checked_by_id`/`checked_at` | Purchase state, recorded per member. |

  Categories mirror `Mise.Ingredients.Categories` so the list groups the same way
  as the ingredient catalog. Quantities are decimals; a plan-generated quantity
  is either whole purchase units or grams, never a guessed weight.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @categories Mise.Ingredients.Categories.categories()
  @sources [:plan_generated, :rolling, :manual, :chat]

  schema "shopping_items" do
    field :uuid, :string
    field :key, :string
    field :name, :string
    field :ingredient_id, :integer
    field :category, Ecto.Enum, values: @categories, default: :misc
    field :quantity, :decimal
    field :unit, :string
    field :checked, :boolean, default: false
    field :source, Ecto.Enum, values: @sources, default: :manual
    field :week_plan_id, :integer
    field :created_by_id, :integer
    field :checked_by_id, :integer
    field :checked_at, :utc_datetime
    field :notes, :string
    field :display_order, :integer, default: 0

    belongs_to :shopping_list, Mise.ShoppingList.List

    timestamps(type: :utc_datetime)
  end

  def changeset(item, attrs) do
    item
    |> cast(attrs, [
      :shopping_list_id,
      :uuid,
      :key,
      :name,
      :ingredient_id,
      :category,
      :quantity,
      :unit,
      :checked,
      :source,
      :week_plan_id,
      :created_by_id,
      :checked_by_id,
      :checked_at,
      :notes,
      :display_order
    ])
    |> validate_required([:shopping_list_id, :uuid, :name, :category, :source])
    |> validate_length(:name, min: 1, max: 200)
    |> validate_finite_quantity()
    |> validate_number(:quantity, greater_than_or_equal_to: 0)
    |> unique_constraint(:uuid)
    |> unique_constraint([:week_plan_id, :key], name: :shopping_items_plan_key_index)
    |> foreign_key_constraint(:shopping_list_id)
    |> foreign_key_constraint(:ingredient_id)
    |> foreign_key_constraint(:week_plan_id)
  end

  # `Ecto.Changeset.validate_number/3` uses Decimal comparisons that treat NaN
  # and infinity as "not less than" rather than invalid. Reject them explicitly
  # so a crafted replay or add cannot store a non-finite quantity.
  defp validate_finite_quantity(changeset) do
    case get_field(changeset, :quantity) do
      %Decimal{} = quantity ->
        if Decimal.nan?(quantity) or Decimal.inf?(quantity) do
          add_error(changeset, :quantity, "must be a finite number")
        else
          changeset
        end

      _other ->
        changeset
    end
  end

  def categories, do: @categories
  def sources, do: @sources
end

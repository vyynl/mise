defmodule Mise.WeekPlans.SlotDish do
  @moduledoc """
  One dish in a meal slot. A slot may hold a main plus sides/sauces; a
  freezer-sourced main points at a `Mise.Freezer.Batch` instead of being cooked.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @parts [:main, :side, :sauce, :other]
  @sources [:cooked, :freezer]

  schema "week_plan_slot_dishes" do
    field :part, Ecto.Enum, values: @parts, default: :main
    field :batch_size, :integer, default: 1
    field :source, Ecto.Enum, values: @sources, default: :cooked
    field :freezer_batch_id, :integer
    field :display_order, :integer, default: 0

    belongs_to :slot, Mise.WeekPlans.Slot, foreign_key: :slot_id
    belongs_to :recipe, Mise.Recipes.Recipe

    timestamps(type: :utc_datetime)
  end

  def changeset(dish, attrs) do
    dish
    |> cast(attrs, [
      :slot_id,
      :recipe_id,
      :part,
      :batch_size,
      :source,
      :freezer_batch_id,
      :display_order
    ])
    |> validate_required([:slot_id, :part, :batch_size, :source])
    |> validate_number(:batch_size, greater_than_or_equal_to: 1, less_than_or_equal_to: 20)
    |> validate_format_or_freezer()
  end

  def parts, do: @parts
  def sources, do: @sources

  defp validate_format_or_freezer(changeset) do
    source = get_field(changeset, :source)

    cond do
      source == :freezer and is_nil(get_field(changeset, :freezer_batch_id)) ->
        add_error(changeset, :freezer_batch_id, "is required for a freezer dish")

      source == :cooked and is_nil(get_field(changeset, :recipe_id)) ->
        add_error(changeset, :recipe_id, "is required for a cooked dish")

      true ->
        changeset
    end
  end
end

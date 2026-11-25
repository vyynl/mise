defmodule Mise.Planning.FallbackMeal do
  @moduledoc """
  The assumed intake for a meal type on days it is not planned.

  One row per `(profile, meal_type)`, with no day dimension: the same assumed
  meal applies every day. Breakfast, lunch and dinner count whenever that meal
  is skipped or absent from the day; snacks count only on days with no planned
  snack, so a real snack replaces the buffer instead of adding to it.

  The row is owner-facing nutrition data. It is only rendered in the owner's
  planning settings when they display nutrition; the planner reads it silently
  when goals are enabled. It never appears in shared plans, shopping lists,
  chat cards or public pages.

  Values are decimals. A row is only *complete* when all four macro fields are
  present; incomplete or disabled rows are ignored by the planner instead of
  being treated as zero.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @meal_types [:breakfast, :lunch, :dinner, :snacks]

  schema "planning_fallback_meals" do
    field :meal_type, Ecto.Enum, values: @meal_types
    field :name, :string
    field :kcal, :decimal
    field :protein_g, :decimal
    field :carbs_g, :decimal
    field :fat_g, :decimal
    field :enabled, :boolean, default: true

    belongs_to :profile, Mise.Planning.Profile

    timestamps(type: :utc_datetime)
  end

  def changeset(fallback, attrs) do
    fallback
    |> cast(attrs, [:meal_type, :name, :kcal, :protein_g, :carbs_g, :fat_g, :enabled])
    |> update_change(:name, &trim_or_nil/1)
    |> validate_required([:meal_type, :name])
    |> validate_length(:name, max: 120)
    |> validate_inclusion(:meal_type, @meal_types)
    |> validate_number(:kcal, greater_than_or_equal_to: 0)
    |> validate_number(:protein_g, greater_than_or_equal_to: 0)
    |> validate_number(:carbs_g, greater_than_or_equal_to: 0)
    |> validate_number(:fat_g, greater_than_or_equal_to: 0)
    |> unique_constraint([:profile_id, :meal_type])
  end

  @doc "The four supported fallback meal types, in display order."
  def meal_types, do: @meal_types

  @doc """
  True when a row may contribute to planning intake.

  A disabled row, or one missing any macro value, is ignored rather than
  counted as zero.
  """
  def complete?(%__MODULE__{} = fallback) do
    fallback.enabled != false and
      Enum.all?([fallback.kcal, fallback.protein_g, fallback.carbs_g, fallback.fat_g], fn value ->
        not is_nil(value)
      end)
  end

  def complete?(_fallback), do: false

  defp trim_or_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim_or_nil(value), do: value
end

defmodule Mise.Planning.VarietyTunables do
  @moduledoc """
  Per-meal-type variety tunables (spec §5, "planner tunables").

  One row per `(profile, meal_type)`. Absent rows fall back to
  `Mise.Planning.Profile.tunable_defaults/1` when the planner reads them, so a
  profile created before a new tunable existed still works.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Mise.Planning.{CuisineCaps, Profile}

  @meal_types [:breakfast, :lunch, :dinner, :snack]
  @max_repeat_window_days 30
  @max_protein_variety 10
  @max_soups_per_month 31

  schema "planning_variety_tunables" do
    field :meal_type, Ecto.Enum, values: @meal_types
    field :non_repeat_window_days, :integer, default: 7
    field :cuisine_max_per_week, CuisineCaps, default: %{}
    field :protein_variety_min, :integer, default: 2
    field :soup_max_per_month, :integer, default: 4
    field :batch_ok, :boolean, default: true

    belongs_to :profile, Mise.Planning.Profile

    timestamps(type: :utc_datetime)
  end

  def changeset(tunables, attrs) do
    tunables
    |> cast(attrs, [
      :meal_type,
      :non_repeat_window_days,
      :cuisine_max_per_week,
      :protein_variety_min,
      :soup_max_per_month,
      :batch_ok
    ])
    |> validate_required([
      :meal_type,
      :non_repeat_window_days,
      :cuisine_max_per_week,
      :protein_variety_min,
      :soup_max_per_month
    ])
    |> validate_inclusion(:meal_type, @meal_types)
    |> validate_number(:non_repeat_window_days,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: @max_repeat_window_days
    )
    |> validate_number(:protein_variety_min,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: @max_protein_variety
    )
    |> validate_number(:soup_max_per_month,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: @max_soups_per_month
    )
    |> unique_constraint([:profile_id, :meal_type])
  end

  def meal_types, do: @meal_types

  @doc "Struct-free projection used by `Mise.Planning.variety_tunables/1`."
  def to_map(nil, meal_type) do
    Profile.tunable_defaults(meal_type)
    |> Map.delete(:meal_type)
  end

  def to_map(%__MODULE__{} = tunables, _meal_type) do
    %{
      non_repeat_window_days: tunables.non_repeat_window_days,
      cuisine_max_per_week: tunables.cuisine_max_per_week || %{},
      protein_variety_min: tunables.protein_variety_min,
      soup_max_per_month: tunables.soup_max_per_month,
      batch_ok: tunables.batch_ok
    }
  end
end

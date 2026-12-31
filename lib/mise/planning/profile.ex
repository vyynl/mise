defmodule Mise.Planning.Profile do
  @moduledoc """
  A household member's optional planning profile (1:1 with a user).

  A user without a profile simply takes no part in plan generation. The profile
  holds what the planner filters on, skill, when the user eats, how long they
  can cook, variety tunables, plus an optional macro-goal block.

  ## Goals are opt-in and applied silently

  `goals_opt_in` is opt-in per user. When it is on, the planner uses the derived
  or explicit targets even if `show_nutrition` is off: hiding nutrition controls
  what the UI shows, not how the plan is computed. Goal *content* (targets,
  metric fields, goal language) is only ever rendered to a user who displays
  nutrition.

  ## Availability and time budgets

  Both are weekday maps (`mon`..`sun`). They describe the user's *defaults*;
  per-week deviations live on `Mise.WeekPlans.Slot.override_notes` and never
  write back here.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Mise.Planning.{Availability, TimeBudgets}

  @skill_range 1..5
  @goal_values [:maintain, :bulk, :cut]
  @sex_values [:female, :male]
  @leftover_values [:cook_own, :eat_leftovers]

  schema "planning_profiles" do
    field :skill_level, :integer, default: 1
    field :availability, Availability
    field :time_budget_minutes, TimeBudgets
    field :leftover_preference, Ecto.Enum, values: @leftover_values, default: :eat_leftovers
    field :goals_opt_in, :boolean, default: false
    field :goal, Ecto.Enum, values: @goal_values
    field :sex, Ecto.Enum, values: @sex_values
    field :age, :integer
    field :height_cm, :decimal
    field :weight_kg, :decimal
    field :target_kcal, :decimal
    field :target_protein_g, :decimal
    field :target_carbs_g, :decimal
    field :target_fat_g, :decimal
    field :strictness, Ecto.Enum, values: [:relaxed, :balanced, :strict], default: :balanced
    field :kcal_min, :decimal
    field :kcal_max, :decimal
    field :protein_min_g, :decimal
    field :protein_max_g, :decimal
    field :carbs_min_g, :decimal
    field :carbs_max_g, :decimal
    field :fat_min_g, :decimal
    field :fat_max_g, :decimal

    belongs_to :user, Mise.Accounts.User

    has_many :variety_tunables, Mise.Planning.VarietyTunables, foreign_key: :profile_id
    has_many :preference_statements, Mise.Planning.PreferenceStatement, foreign_key: :profile_id

    timestamps(type: :utc_datetime)
  end

  def changeset(profile, attrs) do
    profile
    |> cast(normalize_attrs(attrs), [
      :skill_level,
      :availability,
      :time_budget_minutes,
      :leftover_preference,
      :goals_opt_in,
      :goal,
      :sex,
      :age,
      :height_cm,
      :weight_kg,
      :target_kcal,
      :target_protein_g,
      :target_carbs_g,
      :target_fat_g,
      :strictness,
      :kcal_min,
      :kcal_max,
      :protein_min_g,
      :protein_max_g,
      :carbs_min_g,
      :carbs_max_g,
      :fat_min_g,
      :fat_max_g
    ])
    |> validate_required([
      :skill_level,
      :availability,
      :time_budget_minutes,
      :leftover_preference
    ])
    |> validate_inclusion(:skill_level, Enum.to_list(@skill_range))
    |> validate_number(:age, greater_than_or_equal_to: 13, less_than_or_equal_to: 120)
    |> validate_number(:height_cm, greater_than_or_equal_to: 50, less_than_or_equal_to: 250)
    |> validate_number(:weight_kg, greater_than_or_equal_to: 20, less_than_or_equal_to: 400)
    |> validate_number(:target_kcal, greater_than: 0)
    |> validate_number(:target_protein_g, greater_than_or_equal_to: 0)
    |> validate_number(:target_carbs_g, greater_than_or_equal_to: 0)
    |> validate_number(:target_fat_g, greater_than_or_equal_to: 0)
    |> validate_number(:kcal_min, greater_than: 0)
    |> validate_number(:kcal_max, greater_than: 0)
    |> validate_number(:protein_min_g, greater_than_or_equal_to: 0)
    |> validate_number(:protein_max_g, greater_than_or_equal_to: 0)
    |> validate_number(:carbs_min_g, greater_than_or_equal_to: 0)
    |> validate_number(:carbs_max_g, greater_than_or_equal_to: 0)
    |> validate_number(:fat_min_g, greater_than_or_equal_to: 0)
    |> validate_number(:fat_max_g, greater_than_or_equal_to: 0)
    |> validate_range_order()
    |> validate_goal_block()
    |> unique_constraint(:user_id)
  end

  @doc """
  Normalizes form-style string keys to schema field atoms through an allowlist.

  Unknown keys are dropped (never `String.to_atom/1`), so passing
  `%{"skill_level" => "3"}` from a controller or script is safe and does not
  produce the mixed-key `Ecto.CastError`.
  """
  def normalize_attrs(attrs) when is_map(attrs) do
    allowed = Map.new(__schema__(:fields), &{Atom.to_string(&1), &1})

    Enum.reduce(attrs, %{}, fn {key, value}, acc ->
      case key do
        key when is_atom(key) -> Map.put(acc, key, value)
        key when is_binary(key) -> maybe_put_known(acc, allowed, key, value)
        _other -> acc
      end
    end)
  end

  def normalize_attrs(_), do: %{}

  defp maybe_put_known(acc, allowed, key, value) do
    case Map.fetch(allowed, key) do
      {:ok, field} -> Map.put(acc, field, value)
      :error -> acc
    end
  end

  def strictness_values, do: [:relaxed, :balanced, :strict]

  @doc "Default profile attributes for a user who has not filled the form yet."
  def defaults do
    %{
      skill_level: 1,
      availability: Availability.default(),
      time_budget_minutes: TimeBudgets.default(),
      leftover_preference: :eat_leftovers,
      goals_opt_in: false,
      strictness: :balanced
    }
  end

  def skill_range, do: @skill_range
  def goal_values, do: @goal_values
  def sex_values, do: @sex_values
  def leftover_values, do: @leftover_values

  @doc "Default variety tunables for a meal type."
  def tunable_defaults(meal_type) when meal_type in [:breakfast, :lunch, :dinner, :snack] do
    %{
      meal_type: meal_type,
      non_repeat_window_days: 7,
      cuisine_max_per_week: %{},
      protein_variety_min: 2,
      soup_max_per_month: 4,
      batch_ok: true
    }
  end

  # A goal without a way to compute targets would be a lie: require either all
  # four explicit targets or a goal plus all four body metrics.
  defp validate_goal_block(changeset) do
    if get_field(changeset, :goals_opt_in) do
      if explicit_targets?(changeset) do
        changeset
      else
        changeset
        |> validate_required([:goal], message: "is required for the body-metric estimate")
        |> validate_target_source()
      end
    else
      changeset
    end
  end

  defp validate_target_source(changeset) do
    metrics? =
      Enum.all?([:sex, :age, :height_cm, :weight_kg], fn field ->
        not is_nil(get_field(changeset, field))
      end)

    if explicit_targets?(changeset) or metrics? do
      changeset
    else
      add_error(
        changeset,
        :goals_opt_in,
        "needs body metrics (sex, age, height, weight) or all four explicit macro targets"
      )
    end
  end

  defp validate_range_order(changeset) do
    Enum.reduce(
      [
        {:kcal_min, :kcal_max},
        {:protein_min_g, :protein_max_g},
        {:carbs_min_g, :carbs_max_g},
        {:fat_min_g, :fat_max_g}
      ],
      changeset,
      fn {min_field, max_field}, acc ->
        min = get_field(acc, min_field)
        max = get_field(acc, max_field)

        if min && max && Decimal.compare(min, max) == :gt do
          add_error(acc, max_field, "must be greater than or equal to the minimum")
        else
          acc
        end
      end
    )
  end

  defp explicit_targets?(changeset) do
    Enum.all?([:kcal, :protein_g, :carbs_g, :fat_g], fn metric ->
      single = target_field(metric)
      min_field = min_field(metric)
      max_field = max_field(metric)

      not is_nil(get_field(changeset, single)) or
        (not is_nil(get_field(changeset, min_field)) and
           not is_nil(get_field(changeset, max_field)))
    end)
  end

  defp target_field(:kcal), do: :target_kcal
  defp target_field(:protein_g), do: :target_protein_g
  defp target_field(:carbs_g), do: :target_carbs_g
  defp target_field(:fat_g), do: :target_fat_g
  defp min_field(:kcal), do: :kcal_min
  defp min_field(:protein_g), do: :protein_min_g
  defp min_field(:carbs_g), do: :carbs_min_g
  defp min_field(:fat_g), do: :fat_min_g
  defp max_field(:kcal), do: :kcal_max
  defp max_field(:protein_g), do: :protein_max_g
  defp max_field(:carbs_g), do: :carbs_max_g
  defp max_field(:fat_g), do: :fat_max_g
end

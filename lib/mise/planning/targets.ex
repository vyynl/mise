defmodule Mise.Planning.Targets do
  @moduledoc """
  Deterministic macro-target estimates for users who opted into goals.

  The planner needs protein and calorie bands; it must never invent them. This
  module derives a baseline from body metrics using the Mifflin-St Jeor resting
  energy estimate with a light-activity factor, then applies the goal:

  | Goal | Energy | Protein |
  |---|---|---|
  | `:maintain` | BMR × 1.4 | 1.6 g/kg |
  | `:bulk` | BMR × 1.4 × 1.10 | 2.0 g/kg |
  | `:cut` | BMR × 1.4 × 0.85 | 2.2 g/kg |

  Fat is 25% of energy, carbohydrate fills the remainder. Explicit user targets
  always win over a derived value; when neither an explicit complete target set
  nor complete metrics are available the result is `:incomplete`, targets are
  never guessed.

  Output is for the planner only. Targets are applied silently for opted-in
  users even when they hide nutrition; rendering is gated separately on
  `show_nutrition`.
  """

  alias Mise.Planning.Profile

  @activity_factor "1.4"
  @fat_energy_share "0.25"
  @kcal_per_g_protein "4"
  @kcal_per_g_fat "9"
  @kcal_per_g_carbs "4"

  @goal_energy_factor %{maintain: "1.0", bulk: "1.10", cut: "0.85"}
  @goal_protein_per_kg %{maintain: "1.6", bulk: "2.0", cut: "2.2"}

  @doc """
  Derives `%{kcal, protein_g, carbs_g, fat_g}` from a profile's body metrics,
  or `:incomplete` when a metric is missing.
  """
  def derive(%Profile{} = profile) do
    with {:ok, weight} <- decimal(profile.weight_kg),
         {:ok, height} <- decimal(profile.height_cm),
         {:ok, age} <- decimal(profile.age),
         {:ok, sex_offset} <- sex_offset(profile.sex),
         {:ok, energy_factor} <- Map.fetch(@goal_energy_factor, profile.goal),
         {:ok, protein_per_kg} <- Map.fetch(@goal_protein_per_kg, profile.goal) do
      bmr =
        weight
        |> Decimal.mult(Decimal.new("10"))
        |> Decimal.add(Decimal.mult(height, Decimal.new("6.25")))
        |> Decimal.sub(Decimal.mult(age, Decimal.new("5")))
        |> Decimal.add(sex_offset)

      kcal =
        bmr
        |> Decimal.mult(Decimal.new(@activity_factor))
        |> Decimal.mult(Decimal.new(energy_factor))
        |> Decimal.round(0)

      protein =
        weight
        |> Decimal.mult(Decimal.new(protein_per_kg))
        |> Decimal.round(1)

      fat =
        kcal
        |> Decimal.mult(Decimal.new(@fat_energy_share))
        |> Decimal.div(Decimal.new(@kcal_per_g_fat))
        |> Decimal.round(1)

      carbs =
        kcal
        |> Decimal.sub(Decimal.mult(protein, Decimal.new(@kcal_per_g_protein)))
        |> Decimal.sub(Decimal.mult(fat, Decimal.new(@kcal_per_g_fat)))
        |> Decimal.div(Decimal.new(@kcal_per_g_carbs))
        |> Decimal.max(Decimal.new(0))
        |> Decimal.round(1)

      {:ok, %{kcal: kcal, protein_g: protein, carbs_g: carbs, fat_g: fat}}
    else
      _ -> :incomplete
    end
  end

  @doc """
  Merges explicit profile targets over a derived baseline.

  Every one of the four values must be known; a partial set is `:incomplete`
  rather than a half-filled target the planner would silently clamp.
  """
  def resolve(%Profile{} = profile) do
    explicit = %{
      kcal: explicit_value(profile, :kcal),
      protein_g: explicit_value(profile, :protein_g),
      carbs_g: explicit_value(profile, :carbs_g),
      fat_g: explicit_value(profile, :fat_g)
    }

    base_result =
      if complete?(explicit) do
        {:ok, explicit}
      else
        case derive(profile) do
          {:ok, derived} -> {:ok, Map.merge(derived, compact(explicit))}
          :incomplete -> :incomplete
        end
      end

    with {:ok, base} <- base_result do
      {:ok, add_ranges(base, profile)}
    end
  end

  @doc "Tolerance applied to derived/single targets by strictness setting."
  def strictness_tolerance(:relaxed), do: Decimal.new("0.15")
  def strictness_tolerance(:strict), do: Decimal.new("0.05")
  def strictness_tolerance(_balanced), do: Decimal.new("0.10")

  defp explicit_value(profile, :kcal),
    do: profile.target_kcal || range_midpoint(profile.kcal_min, profile.kcal_max)

  defp explicit_value(profile, :protein_g),
    do: profile.target_protein_g || range_midpoint(profile.protein_min_g, profile.protein_max_g)

  defp explicit_value(profile, :carbs_g),
    do: profile.target_carbs_g || range_midpoint(profile.carbs_min_g, profile.carbs_max_g)

  defp explicit_value(profile, :fat_g),
    do: profile.target_fat_g || range_midpoint(profile.fat_min_g, profile.fat_max_g)

  defp range_midpoint(%Decimal{} = min, %Decimal{} = max) do
    Decimal.div(Decimal.add(min, max), Decimal.new(2)) |> Decimal.round(1)
  end

  defp range_midpoint(_, _), do: nil

  defp add_ranges(base, profile) do
    tolerance = strictness_tolerance(profile.strictness || :balanced)

    base
    |> put_range(:kcal, :kcal_min, :kcal_max, profile.kcal_min, profile.kcal_max, tolerance)
    |> put_range(
      :protein_g,
      :protein_min_g,
      :protein_max_g,
      profile.protein_min_g,
      profile.protein_max_g,
      tolerance
    )
    |> put_range(
      :carbs_g,
      :carbs_min_g,
      :carbs_max_g,
      profile.carbs_min_g,
      profile.carbs_max_g,
      tolerance
    )
    |> put_range(:fat_g, :fat_min_g, :fat_max_g, profile.fat_min_g, profile.fat_max_g, tolerance)
    |> Map.put(:strictness, profile.strictness || :balanced)
  end

  defp put_range(map, value_key, min_key, max_key, explicit_min, explicit_max, tolerance) do
    value = Map.fetch!(map, value_key)

    {min, max} =
      case {explicit_min, explicit_max} do
        {%Decimal{} = min, %Decimal{} = max} ->
          {min, max}

        {%Decimal{} = min, _} ->
          {min,
           Decimal.max(
             Decimal.mult(value, Decimal.add(Decimal.new(1), tolerance)) |> Decimal.round(1),
             min
           )}

        {_, %Decimal{} = max} ->
          {Decimal.max(
             Decimal.sub(value, Decimal.mult(value, tolerance)) |> Decimal.round(1),
             Decimal.new(0)
           ), max}

        _ ->
          min =
            value
            |> Decimal.mult(Decimal.sub(Decimal.new(1), tolerance))
            |> Decimal.round(1)
            |> Decimal.max(Decimal.new(0))

          max = value |> Decimal.mult(Decimal.add(Decimal.new(1), tolerance)) |> Decimal.round(1)
          {min, max}
      end

    map
    |> Map.put(min_key, min)
    |> Map.put(max_key, max)
  end

  defp complete?(map), do: Enum.all?(Map.values(map), &match?(%Decimal{}, &1))
  defp compact(map), do: Map.reject(map, fn {_key, value} -> is_nil(value) end)

  defp sex_offset(:male), do: {:ok, Decimal.new(5)}
  defp sex_offset(:female), do: {:ok, Decimal.new(-161)}
  defp sex_offset(_), do: :error

  defp decimal(%Decimal{} = value), do: {:ok, value}
  defp decimal(value) when is_integer(value) and value > 0, do: {:ok, Decimal.new(value)}

  defp decimal(value) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, ""} -> {:ok, decimal}
      _ -> :error
    end
  end

  defp decimal(_), do: :error
end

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
  nor complete metrics are available the result is `:incomplete` — targets are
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
      kcal: profile.target_kcal,
      protein_g: profile.target_protein_g,
      carbs_g: profile.target_carbs_g,
      fat_g: profile.target_fat_g
    }

    if complete?(explicit) do
      {:ok, explicit}
    else
      case derive(profile) do
        {:ok, derived} -> {:ok, Map.merge(derived, compact(explicit))}
        :incomplete -> :incomplete
      end
    end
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

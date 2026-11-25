defmodule Mise.Planner.AssumedIntake do
  @moduledoc """
  Fallback / assumed intake, independent of the solver.

  Given the meal types a user actually ate on a day and the profile's fallback
  rows, returns the assumed macros for the meals that were **not** eaten:

    * breakfast, lunch and dinner apply whenever that meal is skipped or has no
      slot at all;
    * snacks apply only when no snack was planned/eaten, so a real snack
      replaces the buffer for that day.

  Only enabled, complete rows contribute. This is a pure function so the
  contract can be unit-tested without running the solver. It is planner
  internals: callers compare the result to the user's target, never render it
  to anyone else.
  """

  @zero %{kcal: 0.0, protein_g: 0.0, carbs_g: 0.0, fat_g: 0.0}

  @doc """
  Assumed macros for the day.

  `consumed` is any enumerable of slot meal types that produced a recipe
  (`:breakfast`, `:lunch`, `:dinner`, `:snack`). `fallbacks` maps fallback meal
  types (`:breakfast`, `:lunch`, `:dinner`, `:snacks`) to rows or maps with
  `:enabled` and decimal/numeric macro fields.
  """
  def for_day(consumed, fallbacks) do
    consumed = consumed |> Enum.map(&normalize/1) |> MapSet.new()

    {macros, assumed} =
      Enum.reduce(fallback_types(), {@zero, []}, fn meal_type, {acc, assumed} ->
        row = Map.get(fallbacks, meal_type)

        if not MapSet.member?(consumed, meal_type) and complete?(row) do
          {add(acc, row), [meal_type | assumed]}
        else
          {acc, assumed}
        end
      end)

    %{macros: macros, assumed: Enum.reverse(assumed)}
  end

  @doc "Canonical fallback meal types."
  def fallback_types, do: [:breakfast, :lunch, :dinner, :snacks]

  defp normalize(:snack), do: :snacks
  defp normalize(meal_type), do: meal_type

  defp complete?(nil), do: false

  defp complete?(%{enabled: false}), do: false

  defp complete?(row) do
    Enum.all?([:kcal, :protein_g, :carbs_g, :fat_g], fn field ->
      not is_nil(fetch(row, field))
    end)
  end

  defp add(acc, row) do
    %{
      kcal: acc.kcal + number(fetch(row, :kcal)),
      protein_g: acc.protein_g + number(fetch(row, :protein_g)),
      carbs_g: acc.carbs_g + number(fetch(row, :carbs_g)),
      fat_g: acc.fat_g + number(fetch(row, :fat_g))
    }
  end

  defp fetch(row, field) when is_map(row), do: Map.get(row, field)
  defp fetch(_row, _field), do: nil

  defp number(%Decimal{} = value), do: Decimal.to_float(value)
  defp number(value) when is_number(value), do: value * 1.0
  defp number(_value), do: 0.0
end

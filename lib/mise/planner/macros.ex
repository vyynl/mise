defmodule Mise.Planner.Macros do
  @moduledoc """
  Per-serving recipe macros for planner scoring and the owner's dashboard.

  This is the same math the solver has always used: sum each structured
  ingredient line's per-100g macros scaled by grams, then divide by servings.
  Lines with an unknown quantity or unknown ingredient macros contribute
  nothing; a recipe is never guessed at. Values are floats **inside the
  computation only**, stored nutrition fields remain `Decimal`.
  """

  alias Mise.Ingredients.Ingredient
  alias Mise.Ingredients.InternalApi, as: IngredientsApi

  @keys [:kcal, :protein_g, :carbs_g, :fat_g, :fiber_g]
  @zero %{kcal: 0.0, protein_g: 0.0, carbs_g: 0.0, fat_g: 0.0, fiber_g: 0.0}

  def keys, do: @keys
  def zero, do: @zero

  @doc """
  Per-serving macros. Missing quantities/nutrition propagate `:unknown` per
  nutrient instead of silently contributing zero.
  """
  def for_recipe(recipe, lines) do
    total = Enum.reduce(lines, @zero, &add_line/2)
    servings = max(recipe.servings || 1, 1)

    Map.new(@keys, fn key ->
      value = Map.get(total, key, 0.0)

      if value == :unknown do
        {key, :unknown}
      else
        {key, value / servings}
      end
    end)
  end

  @doc "Adds two macro maps; unknown in either side stays unknown for that nutrient."
  def add(left, right) do
    Map.new(@keys, fn key ->
      {key, combine(Map.get(left, key, 0.0), Map.get(right, key, 0.0))}
    end)
  end

  def known?(value) when is_number(value), do: true
  def known?(_value), do: false

  defp combine(:unknown, _right), do: :unknown
  defp combine(_left, :unknown), do: :unknown
  defp combine(nil, right), do: right || 0.0
  defp combine(left, nil), do: left
  defp combine(left, right) when is_number(left) and is_number(right), do: left + right
  defp combine(_left, _right), do: :unknown

  defp add_line(%{ingredient: %Ingredient{} = ingredient, grams: grams} = line, acc)
       when not is_nil(grams) do
    factor = Decimal.to_float(grams) / 100 * consumption_factor(line)

    case IngredientsApi.planner_macros(ingredient) do
      {tag, macros} when tag in [:ok, :partial] ->
        accumulate(acc, macros, factor)

      :unknown ->
        unknown_all(acc)
    end
  end

  defp add_line(%{ingredient: %Ingredient{category: :spices}}, acc), do: acc
  defp add_line(_line, acc), do: unknown_all(acc)

  defp accumulate(acc, macros, factor) do
    Map.new(@keys, fn key ->
      current = Map.get(acc, key, 0.0)
      value = Map.get(macros, key, :unknown)

      if current == :unknown or value == :unknown or is_nil(value) do
        {key, :unknown}
      else
        {key, current + Decimal.to_float(value) * factor}
      end
    end)
  end

  defp unknown_all(_acc), do: Map.new(@keys, fn key -> {key, :unknown} end)

  defp consumption_factor(line) do
    if Map.get(line, :usage) == :frying_oil do
      :mise
      |> Application.get_env(:planner, [])
      |> Keyword.get(:frying_oil_fraction, 0.1)
    else
      1.0
    end
  end
end

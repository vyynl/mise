defmodule Mise.Planner.Macros do
  @moduledoc """
  Per-serving recipe macros for planner scoring and the owner's dashboard.

  This is the same math the solver has always used: sum each structured
  ingredient line's per-100g macros scaled by grams, then divide by servings.
  Lines with an unknown quantity or unknown ingredient macros contribute
  nothing; a recipe is never guessed at. Values are floats **inside the
  computation only** — stored nutrition fields remain `Decimal`.
  """

  alias Mise.Ingredients.Ingredient
  alias Mise.Ingredients.InternalApi, as: IngredientsApi

  @zero %{kcal: 0.0, protein_g: 0.0, carbs_g: 0.0, fat_g: 0.0}

  def zero, do: @zero

  def for_recipe(recipe, lines) do
    total = Enum.reduce(lines, @zero, &add_line/2)
    servings = max(recipe.servings || 1, 1)
    Map.new(total, fn {key, value} -> {key, value / servings} end)
  end

  defp add_line(%{ingredient: %Ingredient{} = ingredient, grams: grams}, acc)
       when not is_nil(grams) do
    case IngredientsApi.planner_macros(ingredient) do
      {:ok, macros} -> accumulate(acc, macros, Decimal.to_float(grams) / 100)
      :unknown -> acc
    end
  end

  defp add_line(_line, acc), do: acc

  defp accumulate(acc, macros, factor) do
    %{
      kcal: acc.kcal + Decimal.to_float(macros.kcal) * factor,
      protein_g: acc.protein_g + Decimal.to_float(macros.protein_g) * factor,
      carbs_g: acc.carbs_g + Decimal.to_float(macros.carbs_g) * factor,
      fat_g: acc.fat_g + Decimal.to_float(macros.fat_g) * factor
    }
  end
end

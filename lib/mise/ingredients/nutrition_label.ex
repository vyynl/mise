defmodule Mise.Ingredients.NutritionLabel do
  @moduledoc """
  Converts between a US Nutrition Facts panel and Mise's stored per-100g macros.

  The label is entered per serving: serving size in grams, servings per
  container, and the nutrient amounts for one serving. Stored macros stay per
  100g so planner math and comparison across products remain consistent. The
  optional sub-nutrients are display metadata only; planner math uses calories,
  protein, carbohydrate and total fat.
  """

  alias Mise.Ingredients.Ingredient

  @fields [
    {:kcal, "kcal_per_serving"},
    {:fat_g, "fat_g_per_serving"},
    {:saturated_fat_g, "saturated_fat_g_per_serving"},
    {:trans_fat_g, "trans_fat_g_per_serving"},
    {:cholesterol_mg, "cholesterol_mg_per_serving"},
    {:sodium_mg, "sodium_mg_per_serving"},
    {:carbs_g, "carbs_g_per_serving"},
    {:fiber_g, "fiber_g_per_serving"},
    {:sugars_g, "sugars_g_per_serving"},
    {:added_sugars_g, "added_sugars_g_per_serving"},
    {:protein_g, "protein_g_per_serving"}
  ]

  @macro_fields [:kcal, :protein_g, :carbs_g, :fat_g]

  def fields, do: @fields
  def macro_fields, do: @macro_fields

  @doc "True when the submitted form included label nutrition fields."
  def params?(params) do
    Map.has_key?(params, "serving_size_g") or Map.has_key?(params, "kcal_per_serving")
  end

  @doc """
  Builds ingredient attrs from label params. Returns nil nutrient values when
  the serving size in grams is blank, which keeps a count-only ingredient
  count-style.
  """
  def attrs(params) do
    serving = decimal(params["serving_size_g"])
    valid_serving? = serving && Decimal.compare(serving, Decimal.new(0)) == :gt

    nutrients =
      Map.new(@fields, fn {field, param} ->
        if valid_serving? do
          {field, per_100g(params[param], serving)}
        else
          {field, nil}
        end
      end)

    Map.merge(
      %{
        serving_size_g: serving,
        serving_units: decimal(params["serving_units"]),
        servings_per_container: decimal(params["servings_per_container"])
      },
      nutrients
    )
  end

  @doc "Per-serving display values for an existing ingredient."
  def values(nil) do
    Map.merge(
      %{"serving_size_g" => "", "serving_units" => "", "servings_per_container" => ""},
      Map.new(@fields, fn {field, _param} -> {Atom.to_string(field), ""} end)
    )
  end

  def values(%Ingredient{} = ingredient) do
    display_serving = display_serving(ingredient)

    nutrients =
      Map.new(@fields, fn {field, _param} ->
        value = Map.get(ingredient, field)
        {Atom.to_string(field), per_serving_string(value, display_serving)}
      end)

    Map.merge(
      %{
        "serving_size_g" => serving_size_string(ingredient, display_serving),
        "serving_units" => decimal_string(ingredient.serving_units),
        "servings_per_container" => decimal_string(ingredient.servings_per_container)
      },
      nutrients
    )
  end

  @doc "Prefills label values from provider per-100g data."
  def values_from_per_100g(per_100g, serving_size_g) do
    serving = serving_size_g || Decimal.new(100)

    nutrients =
      Map.new(@fields, fn {field, _param} ->
        {Atom.to_string(field), per_serving_string(Map.get(per_100g, field), serving)}
      end)

    Map.merge(
      %{
        "serving_size_g" => decimal_string(serving),
        "serving_units" => "",
        "servings_per_container" => ""
      },
      nutrients
    )
  end

  @doc """
  Grams for one purchase unit, treating the purchase unit as the package.

  A serving size makes the ingredient weighted: the purchase weight is serving
  grams times servings per container. A missing servings-per-container counts
  as one serving. Without a serving size the ingredient stays count-style and
  this returns nil.
  """
  def purchase_grams(%{serving_size_g: nil}), do: nil

  def purchase_grams(%{serving_size_g: serving} = attrs) do
    servings = Map.get(attrs, :servings_per_container) || Decimal.new(1)

    if Decimal.compare(serving, Decimal.new(0)) == :gt and
         Decimal.compare(servings, Decimal.new(0)) == :gt do
      Decimal.mult(serving, servings)
    end
  end

  @doc """
  Fills `default_grams_per_unit` from the label.

  A serving size makes the ingredient weighted; a blank serving size clears the
  purchase weight and keeps it count-style. A blank purchase unit becomes
  `"container"` when a weight is derived.
  """
  def with_purchase_weight(attrs) do
    grams = purchase_grams(attrs)
    attrs = Map.put(attrs, :default_grams_per_unit, grams)

    if grams && is_nil(Map.get(attrs, :default_unit)) do
      Map.put(attrs, :default_unit, "container")
    else
      attrs
    end
  end

  defp display_serving(ingredient) do
    ingredient.serving_size_g || if(any_macros?(ingredient), do: Decimal.new(100))
  end

  defp any_macros?(ingredient) do
    Enum.any?(@macro_fields, &(not is_nil(Map.get(ingredient, &1))))
  end

  defp serving_size_string(%Ingredient{serving_size_g: nil}, display_serving),
    do: decimal_string(display_serving)

  defp serving_size_string(%Ingredient{serving_size_g: serving}, _display_serving),
    do: decimal_string(serving)

  defp per_serving_string(nil, _serving), do: ""

  defp per_serving_string(value, %Decimal{} = serving) do
    if Decimal.compare(serving, Decimal.new(0)) == :gt do
      value
      |> Decimal.mult(serving)
      |> Decimal.div(Decimal.new(100))
      |> Decimal.round(2)
      |> decimal_string()
    end
  end

  defp per_serving_string(_value, _serving), do: ""

  defp per_100g(nil, _serving), do: nil

  defp per_100g(value, %Decimal{} = serving) do
    case decimal(value) do
      nil ->
        nil

      decimal ->
        decimal
        |> Decimal.mult(Decimal.div(Decimal.new(100), serving))
        |> Decimal.round(3)
    end
  end

  defp per_100g(_value, _serving), do: nil

  defp decimal(nil), do: nil
  defp decimal(""), do: nil
  defp decimal(%Decimal{} = value), do: value

  defp decimal(value) do
    case Decimal.parse(to_string(value)) do
      {decimal, _rest} -> decimal
      :error -> nil
    end
  end

  defp decimal_string(nil), do: ""

  defp decimal_string(%Decimal{} = value) do
    value
    |> Decimal.normalize()
    |> Decimal.to_string(:normal)
  end

  defp decimal_string(value), do: to_string(value)
end

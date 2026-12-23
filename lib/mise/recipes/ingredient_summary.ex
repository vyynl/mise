defmodule Mise.Recipes.IngredientSummary do
  @moduledoc """
  Builds one overall ingredient list for a recipe.

  Section lists stay separate, but cooks also want one combined checklist. This
  module folds repeated ingredient names into a single row, summing compatible
  amounts (same unit) and combining notes. Amounts with different units stay
  visible side by side rather than being guessed into an incompatible unit.
  """

  alias Mise.Recipes.{IngredientParser, RecipeIngredient}

  @type summary_line :: %{
          name: String.t(),
          text: String.t(),
          notes: String.t() | nil,
          grams: Decimal.t() | nil
        }

  @doc "Aggregates recipe ingredient lines into ordered unique summary rows."
  @spec summarize([RecipeIngredient.t()] | [map()]) :: [summary_line()]
  def summarize(lines) when is_list(lines) do
    {order, groups} =
      Enum.reduce(lines, {[], %{}}, fn line, {order, groups} ->
        key = key_for(line)

        if Map.has_key?(groups, key) do
          {order, Map.update!(groups, key, &(&1 ++ [line]))}
        else
          {order ++ [key], Map.put(groups, key, [line])}
        end
      end)

    Enum.map(order, fn key -> build_summary(Map.fetch!(groups, key)) end)
  end

  def summarize(_lines), do: []

  defp key_for(line) do
    cond do
      name = parsed_name(line) ->
        {:name, String.downcase(name)}

      name = ingredient_name(line) ->
        {:name, String.downcase(name)}

      id = ingredient_id(line) ->
        {:id, id}

      true ->
        {:raw, line |> raw_text() |> normalize() |> String.downcase()}
    end
  end

  defp build_summary([line]) do
    raw = line |> raw_text() |> normalize()
    name = display_name([line])
    %{name: name, text: if(raw == "", do: name, else: raw), notes: nil, grams: nil}
  end

  defp build_summary(lines) do
    name = display_name(lines)
    amount = amount_text(lines, name)
    notes = combined_notes(lines)
    grams = summed_grams(lines)
    text = if amount == "", do: fallback_text(lines, name), else: "#{amount} #{name}"

    %{name: name, text: String.trim(text), notes: notes, grams: grams}
  end

  defp display_name(lines) do
    (Enum.find_value(lines, fn line ->
       parsed_name(line) || ingredient_name(line)
     end) || lines |> List.first() |> raw_text() |> normalize())
    |> String.downcase()
  end

  defp fallback_text(lines, name) do
    Enum.find_value(lines, &nonblank_raw/1) || name
  end

  defp nonblank_raw(line) do
    case line |> raw_text() |> normalize() do
      "" -> nil
      raw -> raw
    end
  end

  defp amount_text(lines, name) do
    lines
    |> Enum.filter(&(Map.get(&1, :quantity) != nil))
    |> grouped_amounts()
    |> Enum.map_join(" + ", fn {unit, quantity} ->
      [RecipeIngredient.format_quantity(quantity), format_unit(unit, quantity, name)]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(" ")
    end)
  end

  defp grouped_amounts(lines) do
    {order, groups} =
      Enum.reduce(lines, {[], %{}}, fn line, {order, groups} ->
        key = {Map.get(line, :unit), Map.get(line, :amount_dimension)}

        if Map.has_key?(groups, key) do
          {order,
           Map.update!(groups, key, fn quantity ->
             Decimal.add(quantity, to_decimal(Map.get(line, :quantity)))
           end)}
        else
          {order ++ [key], Map.put(groups, key, to_decimal(Map.get(line, :quantity)))}
        end
      end)

    Enum.map(order, fn {unit, _dimension} = key ->
      {unit, Map.fetch!(groups, key)}
    end)
  end

  defp format_unit(nil, _quantity, _name), do: nil
  defp format_unit("each", _quantity, _name), do: nil

  defp format_unit(unit, quantity, name) do
    cond do
      String.contains?(String.downcase(name), unit) ->
        nil

      Decimal.compare(quantity, Decimal.new(1)) in [:eq, :lt] ->
        unit

      unit in ~w(g kg mg ml l oz lb tbsp tsp) ->
        unit

      String.ends_with?(unit, "s") ->
        unit

      true ->
        unit <> "s"
    end
  rescue
    _exception -> unit
  end

  defp combined_notes(lines) do
    lines
    |> Enum.map(&Map.get(&1, :notes))
    |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))
    |> Enum.map(&String.trim/1)
    |> Enum.uniq()
    |> case do
      [] -> nil
      notes -> Enum.join(notes, ", ")
    end
  end

  defp summed_grams(lines) do
    lines
    |> Enum.map(&Map.get(&1, :grams))
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      grams -> Enum.reduce(grams, Decimal.new(0), &Decimal.add(to_decimal(&1), &2))
    end
  end

  defp parsed_name(line) do
    case raw_text(line) do
      "" ->
        nil

      raw ->
        case IngredientParser.parse(raw) do
          %{name: name} when is_binary(name) -> blank_to_nil(normalize(name))
          _other -> nil
        end
    end
  end

  defp ingredient_name(line) do
    case Map.get(line, :ingredient) do
      %{canonical_name: name} when is_binary(name) -> blank_to_nil(normalize(name))
      _other -> nil
    end
  end

  defp ingredient_id(line), do: Map.get(line, :ingredient_id)

  defp raw_text(line) do
    line
    |> Map.get(:raw_text)
    |> case do
      nil -> line |> Map.get(:raw, "") |> to_string()
      value -> to_string(value)
    end
  end

  defp normalize(value) do
    value
    |> to_string()
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp to_decimal(%Decimal{} = value), do: value
  defp to_decimal(value) when is_integer(value), do: Decimal.new(value)
  defp to_decimal(value) when is_binary(value), do: Decimal.new(value)
end

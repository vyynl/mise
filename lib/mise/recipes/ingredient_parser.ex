defmodule Mise.Recipes.IngredientParser do
  @moduledoc """
  Best-effort parser for imported ingredient lines.

  Handles mixed numbers ("1 1/2"), unicode fractions ("½"), attached units
  ("250g"), and the unit vocabulary a recipe site is likely to use. The raw
  line is always preserved; a failed parse simply yields no quantity/unit.
  """

  @units %{
    "cup" => "cup",
    "cups" => "cup",
    "tablespoon" => "tbsp",
    "tablespoons" => "tbsp",
    "tbsp" => "tbsp",
    "tbs" => "tbsp",
    "teaspoon" => "tsp",
    "teaspoons" => "tsp",
    "tsp" => "tsp",
    "g" => "g",
    "gram" => "g",
    "grams" => "g",
    "kg" => "kg",
    "kilogram" => "kg",
    "kilograms" => "kg",
    "ml" => "ml",
    "milliliter" => "ml",
    "milliliters" => "ml",
    "l" => "l",
    "liter" => "l",
    "liters" => "l",
    "litre" => "l",
    "litres" => "l",
    "oz" => "oz",
    "ounce" => "oz",
    "ounces" => "oz",
    "lb" => "lb",
    "lbs" => "lb",
    "pound" => "lb",
    "pounds" => "lb",
    "clove" => "clove",
    "cloves" => "clove",
    "can" => "can",
    "cans" => "can",
    "bunch" => "bunch",
    "bunches" => "bunch",
    "head" => "head",
    "heads" => "head",
    "slice" => "slice",
    "slices" => "slice",
    "pinch" => "pinch",
    "pinches" => "pinch",
    "sprig" => "sprig",
    "sprigs" => "sprig",
    "piece" => "piece",
    "pieces" => "piece",
    "pack" => "pack",
    "packet" => "pack",
    "packets" => "pack",
    "each" => "each",
    "knob" => "knob"
  }

  @unicode_fractions %{
    "½" => {1, 2},
    "⅓" => {1, 3},
    "⅔" => {2, 3},
    "¼" => {1, 4},
    "¾" => {3, 4},
    "⅛" => {1, 8},
    "⅜" => {3, 8},
    "⅝" => {5, 8},
    "⅞" => {7, 8}
  }

  @doc """
  Parses a raw line into `%{raw, quantity, unit, name}`. Never raises.
  """
  def parse(raw) when is_binary(raw) do
    text =
      raw
      |> String.trim()
      |> String.replace(~r/^[-*•·]\s*/u, "")
      |> String.replace(~r/\s+/, " ")

    {quantity, rest} = take_quantity(text)
    {unit, rest} = take_unit(rest)

    %{raw: String.trim(raw), quantity: quantity, unit: unit, name: clean_name(rest)}
  end

  def parse(raw), do: %{raw: to_string(raw), quantity: nil, unit: nil, name: to_string(raw)}

  defp take_quantity(text) do
    case Regex.run(~r/^(\d+)\s+(\d+)\s*\/\s*(\d+)\b\s*(.*)$/u, text) do
      [_, whole, numerator, denominator, rest] ->
        quantity = Decimal.add(Decimal.new(whole), fraction(numerator, denominator))
        {quantity, rest}

      _ ->
        take_simple_quantity(text)
    end
  end

  defp take_simple_quantity(text) do
    case Regex.run(~r/^(\d+)\s*\/\s*(\d+)\b\s*(.*)$/u, text) do
      [_, numerator, denominator, rest] -> {fraction(numerator, denominator), rest}
      _ -> take_attached_quantity(text)
    end
  end

  defp take_attached_quantity(text) do
    case Regex.run(~r/^(\d+(?:[.,]\d+)?)\s*([a-zA-Z]+)\b\s*(.*)$/u, text) do
      [_, number, attached_unit, rest] ->
        maybe_attached_unit(number, attached_unit, rest, text)

      _ ->
        take_plain_quantity(text)
    end
  end

  defp maybe_attached_unit(number_value, attached_unit, rest, text) do
    case Map.fetch(@units, String.downcase(attached_unit)) do
      {:ok, unit} -> {number(number_value), "#{unit} #{rest}"}
      :error -> take_plain_quantity(text)
    end
  end

  defp take_plain_quantity(""), do: {nil, ""}

  defp take_plain_quantity(<<character::utf8, rest::binary>> = text) do
    case Map.fetch(@unicode_fractions, <<character::utf8>>) do
      {:ok, {numerator, denominator}} ->
        {fraction(numerator, denominator), String.trim_leading(rest)}

      :error ->
        take_ascii_quantity(text)
    end
  end

  defp take_ascii_quantity(text) do
    if String.starts_with?(text, ["a ", "an "]) do
      {Decimal.new(1), text |> String.split(" ", parts: 2) |> List.last()}
    else
      case Regex.run(~r/^(\d+(?:[.,]\d+)?)\b\s*(.*)$/u, text) do
        [_, number_string, rest] -> {number(number_string), rest}
        _ -> {nil, text}
      end
    end
  end

  defp take_unit(""), do: {nil, ""}

  defp take_unit(text) do
    case Regex.run(~r/^([a-zA-Z]+)\.?\s+(.*)$/u, text) do
      [_, word, rest] ->
        case Map.fetch(@units, String.downcase(word)) do
          {:ok, unit} -> {unit, rest}
          :error -> {nil, text}
        end

      _ ->
        {nil, text}
    end
  end

  defp clean_name(name) do
    name
    |> String.trim()
    |> String.replace(~r/^of\s+/i, "")
    |> String.trim_trailing(",")
    |> String.trim()
  end

  defp fraction(numerator, denominator) do
    Decimal.div(Decimal.new(numerator), Decimal.new(denominator))
  end

  defp number(value) do
    value |> String.replace(",", ".") |> Decimal.new()
  end
end

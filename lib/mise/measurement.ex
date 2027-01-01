defmodule Mise.Measurement do
  @moduledoc """
  Unit vocabulary and numeric parsing shared across contexts (recipes, pantry,
  planner and the recipe editor).

  The canonical dimensions are **mass** (grams) and **count** (the ingredient's
  count unit). Volume is an input/display unit: it is never converted to grams
  globally, only through an ingredient density or a per-ingredient conversion
  row. This module therefore classifies and scales units but does not invent
  cross-dimension conversions.
  """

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

  # canonical unit => dimension
  @units %{
    # mass
    "g" => :mass,
    "kg" => :mass,
    "mg" => :mass,
    "lb" => :mass,
    "oz" => :mass,
    # volume
    "ml" => :volume,
    "l" => :volume,
    "cup" => :volume,
    "tbsp" => :volume,
    "tsp" => :volume,
    # count
    "each" => :count,
    "clove" => :count,
    "breast" => :count,
    "thigh" => :count,
    "head" => :count,
    "bunch" => :count,
    "slice" => :count,
    "can" => :count,
    "pack" => :count,
    "piece" => :count,
    "pinch" => :count,
    "sprig" => :count,
    "knob" => :count,
    "stalk" => :count,
    "stick" => :count,
    "fillet" => :count,
    "leaf" => :count,
    "chop" => :count,
    "rib" => :count,
    "ear" => :count,
    "sheet" => :count,
    "skewer" => :count,
    "loaf" => :count,
    "handful" => :count,
    "dash" => :count
  }

  @aliases %{
    "g" => "g",
    "gr" => "g",
    "gm" => "g",
    "gram" => "g",
    "grams" => "g",
    "kg" => "kg",
    "kilogram" => "kg",
    "kilograms" => "kg",
    "mg" => "mg",
    "milligram" => "mg",
    "milligrams" => "mg",
    "lb" => "lb",
    "lbs" => "lb",
    "pound" => "lb",
    "pounds" => "lb",
    "oz" => "oz",
    "ounce" => "oz",
    "ounces" => "oz",
    "ml" => "ml",
    "milliliter" => "ml",
    "milliliters" => "ml",
    "millilitre" => "ml",
    "millilitres" => "ml",
    "l" => "l",
    "liter" => "l",
    "liters" => "l",
    "litre" => "l",
    "litres" => "l",
    "c" => "cup",
    "cup" => "cup",
    "cups" => "cup",
    "tbsp" => "tbsp",
    "tbs" => "tbsp",
    "tablespoon" => "tbsp",
    "tablespoons" => "tbsp",
    "tsp" => "tsp",
    "teaspoon" => "tsp",
    "teaspoons" => "tsp",
    "each" => "each",
    "clove" => "clove",
    "cloves" => "clove",
    "breast" => "breast",
    "breasts" => "breast",
    "thigh" => "thigh",
    "thighs" => "thigh",
    "head" => "head",
    "heads" => "head",
    "bunch" => "bunch",
    "bunches" => "bunch",
    "slice" => "slice",
    "slices" => "slice",
    "can" => "can",
    "cans" => "can",
    "pack" => "pack",
    "packs" => "pack",
    "packet" => "pack",
    "packets" => "pack",
    "piece" => "piece",
    "pieces" => "piece",
    "pinch" => "pinch",
    "pinches" => "pinch",
    "sprig" => "sprig",
    "sprigs" => "sprig",
    "knob" => "knob",
    "knobs" => "knob",
    "stalk" => "stalk",
    "stalks" => "stalk",
    "stick" => "stick",
    "sticks" => "stick",
    "fillet" => "fillet",
    "fillets" => "fillet",
    "leaf" => "leaf",
    "leaves" => "leaf",
    "chop" => "chop",
    "chops" => "chop",
    "rib" => "rib",
    "ribs" => "rib",
    "ear" => "ear",
    "ears" => "ear",
    "sheet" => "sheet",
    "sheets" => "sheet",
    "skewer" => "skewer",
    "skewers" => "skewer",
    "loaf" => "loaf",
    "loaves" => "loaf",
    "handful" => "handful",
    "handfuls" => "handful",
    "dash" => "dash",
    "dashes" => "dash"
  }

  @mass_factors %{
    "g" => Decimal.new(1),
    "kg" => Decimal.new(1000),
    "mg" => Decimal.new("0.001"),
    "lb" => Decimal.new("453.59237"),
    "oz" => Decimal.new("28.349523")
  }

  @volume_ml %{
    "ml" => Decimal.new(1),
    "l" => Decimal.new(1000),
    "cup" => Decimal.new("236.5882365"),
    "tbsp" => Decimal.new("14.7867648"),
    "tsp" => Decimal.new("4.92892159")
  }

  def units, do: @units
  def unicode_fractions, do: @unicode_fractions

  @doc "Canonicalizes a unit token, returning `{:ok, unit, dimension}`."
  def unit(token) when is_binary(token) do
    key = token |> String.downcase() |> String.trim() |> String.trim_trailing(".")

    case Map.fetch(@aliases, key) do
      {:ok, canonical} -> {:ok, canonical, Map.fetch!(@units, canonical)}
      :error -> :error
    end
  end

  def unit(_token), do: :error

  def dimension(unit) when is_binary(unit), do: Map.get(@units, unit)
  def dimension(_unit), do: nil

  @doc "Grams for a mass unit, or nil when the unit is not mass."
  def mass_in_grams(%Decimal{} = value, unit) do
    case Map.fetch(@mass_factors, unit || "") do
      {:ok, factor} -> Decimal.mult(value, factor)
      :error -> nil
    end
  end

  def mass_in_grams(_value, _unit), do: nil

  @doc "Millilitres for a volume unit, or nil when the unit is not volume."
  def volume_in_ml(%Decimal{} = value, unit) do
    case Map.fetch(@volume_ml, unit || "") do
      {:ok, factor} -> Decimal.mult(value, factor)
      :error -> nil
    end
  end

  def volume_in_ml(_value, _unit), do: nil

  def format(%Decimal{} = value) do
    value
    |> Decimal.normalize()
    |> Decimal.to_string(:normal)
  end

  def format(value), do: to_string(value)

  @doc """
  Parses a leading quantity, returning `{value, rest, meta}`.

  `meta` carries `:min`/`:max` for ranges; the value is the conservative upper
  bound so planner capacity never undercounts. Returns `{nil, text, %{}}` when
  the line does not start with a number.
  """
  def take_quantity(text) when is_binary(text) do
    text = String.trim_leading(text)

    cond do
      match = Regex.run(~r/^(\d+)\s+(\d+)\s*\/\s*(\d+)\b\s*(.*)$/u, text) ->
        [_, whole, numerator, denominator, rest] = match
        value = Decimal.add(Decimal.new(whole), fraction(numerator, denominator))
        {value, rest, %{}}

      match = Regex.run(~r/^(\d+)\s*\/\s*(\d+)\b\s*(.*)$/u, text) ->
        [_, numerator, denominator, rest] = match
        {fraction(numerator, denominator), rest, %{}}

      true ->
        take_simple_quantity(text)
    end
  end

  defp take_simple_quantity(text) do
    cond do
      # Unicode fraction, optionally preceded by a whole number ("1½").
      match = Regex.run(~r/^(\d+)?\s*([½⅓⅔¼¾⅛⅜⅝⅞])\s*(.*)$/u, text) ->
        [_, whole, glyph, rest] = match
        {numerator, denominator} = Map.fetch!(@unicode_fractions, glyph)
        value = fraction(numerator, denominator)

        value =
          if whole in [nil, ""] do
            value
          else
            Decimal.add(Decimal.new(whole), value)
          end

        {value, rest, %{}}

      # Numeric range: "1-2", "1 to 2", or an en-dash range.
      match =
          Regex.run(
            ~r/^(\d+(?:[.,]\d+)?|[.,]\d+)\s*(?:-|\x{2013}|to)\s*(\d+(?:[.,]\d+)?|[.,]\d+)(?![0-9])\s*(.*)$/u,
            text
          ) ->
        [_, low, high, rest] = match
        low = decimal(low)
        high = decimal(high)

        {high, rest, %{min: low, max: high, range: true}}

      # "a pinch", "an onion".
      match = Regex.run(~r/^(a|an)\s+(.*)$/u, text) ->
        [_, _article, rest] = match
        {Decimal.new(1), rest, %{}}

      match = Regex.run(~r/^(\d+(?:[.,]\d+)?|[.,]\d+)(.*)$/u, text) ->
        [_, value, rest] = match
        {decimal(value), rest, %{}}

      true ->
        {nil, text, %{}}
    end
  end

  @doc "Parses a standalone number (fraction, mixed, unicode, decimal)."
  def number(text) when is_binary(text) do
    {value, rest, _meta} = take_quantity(text)

    if value && String.trim(rest) == "" do
      {:ok, value}
    else
      :error
    end
  end

  def number(_text), do: :error

  defp fraction(numerator, denominator) do
    Decimal.div(Decimal.new(numerator), Decimal.new(denominator))
  end

  defp decimal(value) do
    value
    |> String.replace(",", ".")
    |> Decimal.new()
  end
end

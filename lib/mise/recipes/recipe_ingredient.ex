defmodule Mise.Recipes.RecipeIngredient do
  @moduledoc """
  One structured ingredient line on a recipe.

  `raw_text` is always preserved. `ingredient_id` is the resolved catalog entry
  (a generic stub when the importer created it). Pairings are not represented
  here, they live in `RecipeLink`, which keeps them out of core ingredients.

  ## Amount model

  `amount_dimension` is `:mass`, `:count` or `:volume` (nil when the line has no
  amount, e.g. "salt, to taste"). `quantity`/`unit` are the canonical display
  amount: grams for mass, the ingredient's count unit for count, and the source
  volume for volume. `grams` is the canonical mass only when it is known;
  `measurement_components` keeps the original additive/equivalent/range
  expression so a review screen can audit it.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Mise.Recipes.MeasurementComponents
  alias Mise.Text

  @dimensions [:mass, :count, :volume]
  @kinds [:additive, :equivalent, :range, :unknown]
  @conversion_sources [:explicit_grams, :density, :unit_table, :none]

  schema "recipe_ingredients" do
    field :raw_text, :string
    field :notes, :string
    field :group_name, :string
    field :quantity, :decimal
    field :unit, :string
    field :grams, :decimal
    field :amount_dimension, Ecto.Enum, values: @dimensions
    field :measurement_components, MeasurementComponents, default: []
    field :measurement_kind, Ecto.Enum, values: @kinds
    field :conversion_source, Ecto.Enum, values: @conversion_sources
    field :match_confidence, :float
    field :match_reason, :string
    field :display_order, :integer, default: 0
    field :usage, Ecto.Enum, values: [:normal, :frying_oil], default: :normal

    belongs_to :recipe, Mise.Recipes.Recipe
    belongs_to :ingredient, Mise.Ingredients.Ingredient

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(recipe_ingredient, attrs) do
    recipe_ingredient
    |> cast(attrs, [
      :recipe_id,
      :ingredient_id,
      :raw_text,
      :notes,
      :group_name,
      :quantity,
      :unit,
      :grams,
      :amount_dimension,
      :measurement_components,
      :measurement_kind,
      :conversion_source,
      :match_confidence,
      :match_reason,
      :display_order,
      :usage
    ])
    |> validate_required([:recipe_id, :raw_text])
    |> validate_number(:quantity, greater_than_or_equal_to: 0)
    |> validate_number(:grams, greater_than_or_equal_to: 0)
    |> validate_length(:unit, max: 40)
    |> validate_length(:notes, max: 500)
    |> validate_length(:group_name, max: 120)
  end

  def dimensions, do: @dimensions
  def kinds, do: @kinds
  def conversion_sources, do: @conversion_sources

  @doc """
  A readable ingredient line.

  Imported and manual recipes keep the cook's original phrasing in `raw_text`;
  preferring it preserves notes, weights and "or" options exactly as entered
  instead of scattering parsed columns. Structured fields remain the fallback
  when a line has no raw text.
  """
  def display(%__MODULE__{} = line) do
    case clean_raw_text(line.raw_text) do
      "" -> structured_display(line)
      raw -> raw
    end
  end

  defp structured_display(line) do
    name = display_name(line)

    if is_nil(line.quantity) or is_nil(name) or name == "" do
      clean_raw_text(line.raw_text)
    else
      [format_quantity(line.quantity), display_unit(line), name]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(" ")
    end
  end

  defp clean_raw_text(nil), do: ""

  defp clean_raw_text(text) do
    text
    |> to_string()
    |> Text.decode_entities()
    |> String.replace(~r/[\r\n\t]+/u, " ")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  @doc "Groups consecutive lines by their ingredient group, preserving order."
  def grouped(lines) when is_list(lines) do
    lines
    |> Enum.reduce([], fn line, groups ->
      key = line.group_name

      case groups do
        [{^key, acc} | rest] -> [{key, [line | acc]} | rest]
        _ -> [{key, [line]} | groups]
      end
    end)
    |> Enum.reverse()
    |> Enum.map(fn {key, lines} -> {key, Enum.reverse(lines)} end)
  end

  defp display_name(%__MODULE__{ingredient: %{canonical_name: name}}) when is_binary(name),
    do: name

  defp display_name(%__MODULE__{raw_text: raw}) when is_binary(raw) do
    raw
    |> String.replace(~r/^\s*[\d.,\/½⅓⅔¼¾⅛⅜⅝⅞]+\s*/u, "")
    |> String.trim()
  end

  defp display_name(_line), do: nil

  defp display_unit(%__MODULE__{unit: nil}), do: nil

  defp display_unit(%__MODULE__{unit: "each"}), do: nil

  defp display_unit(%__MODULE__{unit: unit, quantity: quantity, ingredient: ingredient}) do
    name = display_name(%__MODULE__{ingredient: ingredient, raw_text: ""}) || ""

    if String.contains?(String.downcase(name), unit) do
      nil
    else
      display_quantity_unit(unit, quantity)
    end
  end

  defp display_quantity_unit(unit, quantity) when is_struct(quantity, Decimal) do
    if Decimal.compare(quantity, Decimal.new(1)) in [:eq, :lt] do
      unit
    else
      plural_unit(unit)
    end
  end

  defp display_quantity_unit(unit, _quantity), do: plural_unit(unit)

  defp plural_unit(unit) do
    cond do
      unit in ~w(g kg mg ml l oz lb tbsp tsp) -> unit
      String.ends_with?(unit, "s") -> unit
      true -> unit <> "s"
    end
  end

  @doc "Formats a quantity with common fractions where possible."
  def format_quantity(%Decimal{} = quantity) do
    value = Decimal.to_string(quantity, :normal)

    whole? = Decimal.equal?(quantity, Decimal.round(quantity, 0))

    case {value, whole?} do
      {"0.25", _} -> "¼"
      {"0.5", _} -> "½"
      {"0.75", _} -> "¾"
      {"0.3333333333", _} -> "⅓"
      {"0.6666666667", _} -> "⅔"
      {_value, true} -> value
      _other -> trim_decimal(value)
    end
  end

  def format_quantity(value), do: to_string(value)

  defp trim_decimal(value) do
    if String.contains?(value, ".") do
      value
      |> String.trim_trailing("0")
      |> String.trim_trailing(".")
    else
      value
    end
  end
end

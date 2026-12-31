defmodule Mise.Ingredients.Ingredient do
  @moduledoc """
  A canonical pantry ingredient.

  Per-100g values are the single source for nutrition math. Spices are real
  ingredients with real rows, but they are **zeroed for planner math**, see
  `planner_macros/1`. Ingredients created on demand by the recipe importer are
  marked `:generic_pending_review` until a human confirms them.

  `serving_size_g` is the label serving size a human reads from a US Nutrition
  Facts panel. The editor accepts per-serving values and converts them to
  per-100g on save, so planner math and stored fields stay per-100g. The
  optional label sub-nutrients (`saturated_fat_g`, `trans_fat_g`,
  `cholesterol_mg`, `sodium_mg`, `fiber_g`, `sugars_g`, `added_sugars_g`) are
  display metadata only; planner math uses the four main macros.

  `is_perishable` describes the ingredient. `waste_tracked` is the household's
  planning policy: when false, leftover purchase units of this ingredient are
  not a blocking waste row (garlic, pantry staples). It defaults to true so
  existing behavior is unchanged until someone opts out.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Mise.Ingredients.{AliasList, IngredientUnitConversion}
  alias Mise.Recipes.Measurement

  @count_units ~w(clove breast thigh head bunch slice can pack piece sprig stalk stick
                  fillet leaf leaves chop rib ear sheet skewer knob)

  @categories [
    :produce,
    :meat,
    :cold,
    :freezer,
    :dry_goods,
    :health_beauty,
    :drinks,
    :snacks,
    :spices,
    :baking,
    :misc
  ]
  @sources [:off, :usda, :manual, :generic_pending_review, :manual_over_off]

  schema "ingredients" do
    field :canonical_name, :string
    field :name_key, :string
    field :aliases, AliasList, default: []
    field :category, Ecto.Enum, values: @categories
    field :is_perishable, :boolean, default: false
    field :waste_tracked, :boolean, default: true
    field :kcal, :decimal
    field :protein_g, :decimal
    field :carbs_g, :decimal
    field :fat_g, :decimal
    field :saturated_fat_g, :decimal
    field :trans_fat_g, :decimal
    field :cholesterol_mg, :decimal
    field :sodium_mg, :decimal
    field :fiber_g, :decimal
    field :sugars_g, :decimal
    field :added_sugars_g, :decimal
    field :serving_size_g, :decimal
    field :serving_units, :decimal
    field :servings_per_container, :decimal
    field :density_g_per_ml, :decimal
    field :source, Ecto.Enum, values: @sources, default: :manual
    field :default_unit, :string
    field :default_grams_per_unit, :decimal
    field :display_unit, :string
    field :grams_per_count_unit, :decimal
    field :count_per_purchase_unit, :decimal
    field :barcode, :string
    field :prefill_source, :string

    has_many :unit_conversions, IngredientUnitConversion

    timestamps(type: :utc_datetime)
  end

  def changeset(ingredient, attrs) do
    ingredient
    |> cast(attrs, [
      :canonical_name,
      :aliases,
      :category,
      :is_perishable,
      :waste_tracked,
      :kcal,
      :protein_g,
      :carbs_g,
      :fat_g,
      :saturated_fat_g,
      :trans_fat_g,
      :cholesterol_mg,
      :sodium_mg,
      :fiber_g,
      :sugars_g,
      :added_sugars_g,
      :serving_size_g,
      :serving_units,
      :servings_per_container,
      :density_g_per_ml,
      :source,
      :default_unit,
      :default_grams_per_unit,
      :display_unit,
      :grams_per_count_unit,
      :count_per_purchase_unit,
      :barcode,
      :prefill_source
    ])
    |> put_name_key()
    |> trim_name()
    |> validate_required([:canonical_name, :name_key, :category])
    |> validate_length(:canonical_name, min: 1, max: 120)
    |> validate_length(:default_unit, max: 40)
    |> validate_length(:display_unit, max: 40)
    |> validate_number(:kcal, greater_than_or_equal_to: 0)
    |> validate_number(:protein_g, greater_than_or_equal_to: 0)
    |> validate_number(:carbs_g, greater_than_or_equal_to: 0)
    |> validate_number(:fat_g, greater_than_or_equal_to: 0)
    |> validate_number(:saturated_fat_g, greater_than_or_equal_to: 0)
    |> validate_number(:trans_fat_g, greater_than_or_equal_to: 0)
    |> validate_number(:cholesterol_mg, greater_than_or_equal_to: 0)
    |> validate_number(:sodium_mg, greater_than_or_equal_to: 0)
    |> validate_number(:fiber_g, greater_than_or_equal_to: 0)
    |> validate_number(:sugars_g, greater_than_or_equal_to: 0)
    |> validate_number(:added_sugars_g, greater_than_or_equal_to: 0)
    |> validate_number(:serving_size_g, greater_than: 0)
    |> validate_number(:serving_units, greater_than: 0)
    |> validate_number(:servings_per_container, greater_than: 0)
    |> validate_number(:density_g_per_ml, greater_than: 0)
    |> validate_number(:default_grams_per_unit, greater_than: 0)
    |> validate_number(:grams_per_count_unit, greater_than: 0)
    |> validate_number(:count_per_purchase_unit, greater_than: 0)
    |> validate_format(:barcode, ~r/^\d{8,14}$/, message: "must be an 8-14 digit GTIN/EAN")
    |> unique_constraint(:name_key)
    |> unique_constraint(:barcode)
  end

  @doc """
  Macros used by the planner. Spices always return zeros, regardless of any
  stored values (spec §3: "spices zeroed from macro math").
  """
  def planner_macros(%__MODULE__{category: :spices}) do
    {:ok,
     %{
       kcal: Decimal.new(0),
       protein_g: Decimal.new(0),
       carbs_g: Decimal.new(0),
       fat_g: Decimal.new(0),
       fiber_g: Decimal.new(0)
     }}
  end

  def planner_macros(%__MODULE__{} = ingredient) do
    core = %{
      kcal: ingredient.kcal,
      protein_g: ingredient.protein_g,
      carbs_g: ingredient.carbs_g,
      fat_g: ingredient.fat_g
    }

    if Enum.all?(Map.values(core), &is_nil/1) do
      :unknown
    else
      values = Map.new(core, fn {key, value} -> {key, value || :unknown} end)
      values = Map.put(values, :fiber_g, ingredient.fiber_g || :unknown)

      if Enum.any?(Map.values(core), &is_nil/1) do
        {:partial, values}
      else
        {:ok, values}
      end
    end
  end

  def categories, do: @categories
  def sources, do: @sources
  def count_units, do: @count_units

  @doc "True when `unit` is a count noun (clove, breast, head, …)."
  def count_unit?(unit) when is_binary(unit), do: unit in @count_units
  def count_unit?(_unit), do: false

  @doc """
  True when a purchase unit is countable packaging, so
  `count_per_purchase_unit` is meaningful for it.

  A blank unit, `"container"` and the mass and volume units are not countable
  packaging. Unknown words such as `"carton"`, `"dozen"` or `"tub"` are, which
  is how package labels name count packaging.
  """
  def countable_packaging?(unit) when is_binary(unit) do
    unit = unit |> String.trim() |> String.downcase()

    unit != "" and unit != "container" and
      Measurement.dimension(unit) not in [:mass, :volume]
  end

  def countable_packaging?(_unit), do: false

  @doc """
  True when the ingredient editor should offer count-unit packaging.

  It depends on the purchase unit being typed, so pass the live form value and
  the stored count (`nil` when creating or when no packaging is configured).
  """
  def count_packaging?(unit, count) do
    countable_packaging?(unit) or not is_nil(count)
  end

  def normalize_name(name) when is_binary(name) do
    name |> String.trim() |> String.replace(~r/\s+/, " ") |> String.downcase()
  end

  def normalize_name(_), do: ""

  defp trim_name(changeset) do
    update_change(changeset, :canonical_name, fn name ->
      name |> String.trim() |> String.replace(~r/\s+/, " ")
    end)
  end

  defp put_name_key(changeset) do
    case get_change(changeset, :canonical_name) do
      nil -> changeset
      name -> put_change(changeset, :name_key, normalize_name(name))
    end
  end
end

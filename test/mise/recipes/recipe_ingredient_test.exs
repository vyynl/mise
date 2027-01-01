defmodule Mise.Recipes.RecipeIngredientTest do
  use ExUnit.Case, async: true

  alias Mise.Recipes.RecipeIngredient

  test "prefers decoded raw text for display" do
    line = %RecipeIngredient{raw_text: "1 &amp; 2   onions\nfinely chopped"}

    assert RecipeIngredient.display(line) == "1 & 2 onions finely chopped"
  end

  test "falls back to structured fields when raw text is blank" do
    line = %RecipeIngredient{
      raw_text: "  ",
      ingredient: %{canonical_name: "onion"},
      quantity: Decimal.new(2),
      unit: "each"
    }

    assert RecipeIngredient.display(line) == "2 onion"

    grams = %RecipeIngredient{
      raw_text: nil,
      ingredient: %{canonical_name: "flour"},
      quantity: Decimal.new("1.5"),
      unit: "g"
    }

    assert RecipeIngredient.display(grams) == "1.5 g flour"

    count_unit = %RecipeIngredient{
      raw_text: nil,
      ingredient: %{canonical_name: "garlic"},
      quantity: Decimal.new(2),
      unit: "clove"
    }

    assert RecipeIngredient.display(count_unit) == "2 cloves garlic"

    repeated = %RecipeIngredient{
      raw_text: nil,
      ingredient: %{canonical_name: "garlic clove"},
      quantity: Decimal.new(2),
      unit: "clove"
    }

    assert RecipeIngredient.display(repeated) == "2 garlic clove"
  end

  test "strips a leading amount when there is no linked ingredient" do
    line = %RecipeIngredient{raw_text: "2 onions", quantity: Decimal.new(2)}
    assert RecipeIngredient.display(line) == "2 onions"

    bare = %RecipeIngredient{raw_text: "salt, to taste"}
    assert RecipeIngredient.display(bare) == "salt, to taste"
  end

  test "groups consecutive lines by group name" do
    lines = [
      %RecipeIngredient{raw_text: "a", group_name: nil},
      %RecipeIngredient{raw_text: "b", group_name: "Sauce"},
      %RecipeIngredient{raw_text: "c", group_name: "Sauce"},
      %RecipeIngredient{raw_text: "d", group_name: nil}
    ]

    assert Enum.map(RecipeIngredient.grouped(lines), fn {key, ls} ->
             {key, Enum.map(ls, & &1.raw_text)}
           end) == [{nil, ["a"]}, {"Sauce", ["b", "c"]}, {nil, ["d"]}]
  end

  test "formats quantities as fractions where possible" do
    assert RecipeIngredient.format_quantity(Decimal.new("0.25")) == "¼"
    assert RecipeIngredient.format_quantity(Decimal.new("0.5")) == "½"
    assert RecipeIngredient.format_quantity(Decimal.new("0.75")) == "¾"
    assert RecipeIngredient.format_quantity(Decimal.new("0.3333333333")) == "⅓"
    assert RecipeIngredient.format_quantity(Decimal.new("0.6666666667")) == "⅔"
    assert RecipeIngredient.format_quantity(Decimal.new(2)) == "2"
    assert RecipeIngredient.format_quantity(Decimal.new("1.500")) == "1.5"
    assert RecipeIngredient.format_quantity(3) == "3"
  end

  test "changeset validates required fields and non-negative amounts" do
    invalid = RecipeIngredient.changeset(%RecipeIngredient{}, %{})
    assert invalid.errors[:recipe_id]
    assert invalid.errors[:raw_text]

    valid =
      RecipeIngredient.changeset(%RecipeIngredient{}, %{
        recipe_id: 1,
        raw_text: "1 onion",
        quantity: Decimal.new(1),
        grams: Decimal.new(100),
        unit: "each",
        amount_dimension: :count,
        measurement_kind: :additive,
        conversion_source: :unit_table
      })

    assert valid.valid?
    assert Ecto.Changeset.get_field(valid, :display_order) == 0
    assert Ecto.Changeset.get_field(valid, :usage) == :normal

    negative =
      RecipeIngredient.changeset(%RecipeIngredient{}, %{
        recipe_id: 1,
        raw_text: "x",
        quantity: Decimal.new(-1),
        grams: Decimal.new(-1)
      })

    assert negative.errors[:quantity]
    assert negative.errors[:grams]
  end

  test "exposes the schema vocabularies" do
    assert :mass in RecipeIngredient.dimensions()
    assert :range in RecipeIngredient.kinds()
    assert :density in RecipeIngredient.conversion_sources()
  end
end

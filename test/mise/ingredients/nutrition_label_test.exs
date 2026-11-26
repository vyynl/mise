defmodule Mise.Ingredients.NutritionLabelTest do
  use ExUnit.Case, async: true

  alias Mise.Ingredients.NutritionLabel

  describe "values_from_per_100g/2" do
    test "prefills every label row relative to the serving size" do
      values =
        NutritionLabel.values_from_per_100g(
          %{
            kcal: Decimal.new(200),
            protein_g: Decimal.new(10),
            carbs_g: Decimal.new(20),
            fat_g: Decimal.new(8),
            saturated_fat_g: Decimal.new(4),
            trans_fat_g: Decimal.new("0.5"),
            cholesterol_mg: Decimal.new(15),
            sodium_mg: Decimal.new(300),
            fiber_g: Decimal.new(2),
            sugars_g: Decimal.new(5),
            added_sugars_g: Decimal.new(1)
          },
          Decimal.new(50)
        )

      assert values["serving_size_g"] == "50"
      assert values["kcal"] == "100"
      assert values["saturated_fat_g"] == "2"
      assert values["trans_fat_g"] == "0.25"
      assert values["cholesterol_mg"] == "7.5"
      assert values["sodium_mg"] == "150"
      assert values["fiber_g"] == "1"
      assert values["sugars_g"] == "2.5"
      assert values["added_sugars_g"] == "0.5"
    end

    test "leaves missing sub-nutrients blank" do
      values = NutritionLabel.values_from_per_100g(%{kcal: Decimal.new(100)}, Decimal.new(100))

      assert values["kcal"] == "100"
      assert values["saturated_fat_g"] == ""
      assert values["sodium_mg"] == ""
    end
  end

  describe "attrs/1" do
    test "converts per-serving sub-nutrients back to per-100g" do
      attrs =
        NutritionLabel.attrs(%{
          "serving_size_g" => "50",
          "saturated_fat_g_per_serving" => "2",
          "cholesterol_mg_per_serving" => "7.5",
          "sodium_mg_per_serving" => "150",
          "added_sugars_g_per_serving" => "0.5"
        })

      assert Decimal.equal?(attrs.saturated_fat_g, Decimal.new(4))
      assert Decimal.equal?(attrs.cholesterol_mg, Decimal.new(15))
      assert Decimal.equal?(attrs.sodium_mg, Decimal.new(300))
      assert Decimal.equal?(attrs.added_sugars_g, Decimal.new(1))
    end
  end

  describe "with_purchase_weight/1" do
    test "derives package weight and defaults a blank unit to container" do
      attrs =
        NutritionLabel.with_purchase_weight(%{
          serving_size_g: Decimal.new(55),
          servings_per_container: Decimal.new(8),
          default_unit: nil
        })

      assert Decimal.equal?(attrs.default_grams_per_unit, Decimal.new(440))
      assert attrs.default_unit == "container"
    end

    test "keeps a named unit and uses one serving when container count is blank" do
      attrs =
        NutritionLabel.with_purchase_weight(%{
          serving_size_g: Decimal.new(30),
          servings_per_container: nil,
          default_unit: "bag"
        })

      assert Decimal.equal?(attrs.default_grams_per_unit, Decimal.new(30))
      assert attrs.default_unit == "bag"
    end

    test "clears purchase weight without a serving size" do
      attrs =
        NutritionLabel.with_purchase_weight(%{
          serving_size_g: nil,
          default_grams_per_unit: Decimal.new(500),
          default_unit: "each"
        })

      assert attrs.default_grams_per_unit == nil
      assert attrs.default_unit == "each"
    end
  end
end

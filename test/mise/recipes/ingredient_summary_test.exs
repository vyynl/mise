defmodule Mise.Recipes.IngredientSummaryTest do
  use ExUnit.Case, async: true

  alias Mise.Recipes.{IngredientSummary, RecipeIngredient}

  test "folds repeated ingredients from different sections into one row" do
    soy_first = %RecipeIngredient{
      raw_text: "1 tbsp soy sauce",
      ingredient_id: 10,
      quantity: Decimal.new(1),
      unit: "tbsp",
      amount_dimension: :volume
    }

    soy_second = %RecipeIngredient{
      raw_text: "1 1/2 tbsp soy sauce",
      ingredient_id: 10,
      quantity: Decimal.new("1.5"),
      unit: "tbsp",
      amount_dimension: :volume
    }

    stock = %RecipeIngredient{
      raw_text: "2 cups pork stock",
      ingredient_id: 11,
      quantity: Decimal.new(2),
      unit: "cup",
      amount_dimension: :volume
    }

    summary = IngredientSummary.summarize([soy_first, stock, soy_second])

    assert length(summary) == 2
    soy = Enum.find(summary, &(&1.name == "soy sauce"))
    assert soy.text =~ "2.5"
    assert soy.text =~ "soy sauce"

    stock_line = Enum.find(summary, &(&1.name == "pork stock"))
    assert stock_line.text =~ "pork stock"
  end

  test "keeps incompatible units visible instead of guessing a conversion" do
    oil = %RecipeIngredient{
      raw_text: "2 tsp chili oil",
      ingredient_id: 12,
      quantity: Decimal.new(2),
      unit: "tsp",
      amount_dimension: :volume
    }

    garnish = %RecipeIngredient{
      raw_text: "Chili oil, to garnish",
      ingredient_id: 12,
      notes: "to garnish"
    }

    assert [summary] = IngredientSummary.summarize([oil, garnish])
    assert summary.name == "chili oil"
    assert summary.text =~ "2"
    assert summary.notes == "to garnish"
  end

  test "returns an empty list for non-list input" do
    assert IngredientSummary.summarize(nil) == []
  end

  test "handles a single raw line, id-only lines and linked ingredient names" do
    assert [salt] = IngredientSummary.summarize([%{raw_text: "Salt, to taste"}])
    assert salt.text == "Salt, to taste"
    assert salt.name == "salt"

    assert [linked] =
             IngredientSummary.summarize([
               %{raw_text: "", ingredient: %{canonical_name: "Black Pepper"}}
             ])

    assert linked.name == "black pepper"
    assert linked.text == "black pepper"

    assert [raw] = IngredientSummary.summarize([%{raw: "2 eggs"}])
    assert raw.text == "2 eggs"

    assert [by_id] = IngredientSummary.summarize([%{ingredient_id: 9, raw_text: nil, raw: ""}])
    assert by_id.name == ""
  end

  test "formats combined amounts across units and notes" do
    oil_lines = [
      %RecipeIngredient{
        raw_text: "2 tbsp oil",
        ingredient_id: 30,
        quantity: Decimal.new(2),
        unit: "tbsp",
        amount_dimension: :volume,
        notes: "  "
      },
      %RecipeIngredient{
        raw_text: "1 tbsp oil",
        ingredient_id: 30,
        quantity: Decimal.new(1),
        unit: "tbsp",
        amount_dimension: :volume,
        notes: "divided"
      },
      %RecipeIngredient{
        raw_text: "1 tsp oil",
        ingredient_id: 30,
        quantity: Decimal.new(1),
        unit: "tsp",
        amount_dimension: :volume,
        notes: "divided"
      }
    ]

    [oil] = IngredientSummary.summarize(oil_lines)
    assert oil.text == "3 tbsp + 1 tsp oil"
    assert oil.notes == "divided"

    pair = fn id, name, unit, qty1, qty2 ->
      base = %{
        raw_text: "",
        ingredient: %{canonical_name: name},
        ingredient_id: id,
        unit: unit,
        amount_dimension: :volume
      }

      [Map.put(base, :quantity, qty1), Map.put(base, :quantity, qty2)]
    end

    lines =
      pair.(31, "garlic", "clove", Decimal.new(1), Decimal.new(1)) ++
        pair.(32, "clove garlic", "clove", Decimal.new(1), Decimal.new(1)) ++
        pair.(33, "rice", "g", Decimal.new(1), Decimal.new(1)) ++
        pair.(34, "tapioca", "cups", Decimal.new(1), Decimal.new(1)) ++
        pair.(35, "cornmeal", "cup", Decimal.new("0.5"), Decimal.new("0.5")) ++
        pair.(36, "quinoa", "each", Decimal.new(1), Decimal.new(1)) ++
        pair.(37, "barley", nil, Decimal.new(1), Decimal.new(1)) ++
        pair.(38, "rescue food", 1, Decimal.new(1), Decimal.new(1))

    summary = IngredientSummary.summarize(lines)

    assert Enum.find(summary, &(&1.name == "garlic")).text == "2 cloves garlic"
    assert Enum.find(summary, &(&1.name == "clove garlic")).text == "2 clove garlic"
    assert Enum.find(summary, &(&1.name == "rice")).text == "2 g rice"
    assert Enum.find(summary, &(&1.name == "tapioca")).text == "2 cups tapioca"
    assert Enum.find(summary, &(&1.name == "cornmeal")).text == "1.0 cup cornmeal"
    assert Enum.find(summary, &(&1.name == "quinoa")).text == "2 quinoa"
    assert Enum.find(summary, &(&1.name == "barley")).text == "2 barley"
    assert Enum.find(summary, &(&1.name == "rescue food")).text == "2 1 rescue food"
  end

  test "sums grams from integers, decimals and strings" do
    base = %{ingredient_id: 40, quantity: Decimal.new(1), unit: "g", amount_dimension: :mass}

    lines = [
      Map.merge(base, %{raw_text: "1 g thing", grams: 100}),
      Map.merge(base, %{raw_text: "1 g thing", grams: Decimal.new("50")}),
      Map.merge(base, %{raw_text: "1 g thing", grams: "25"})
    ]

    assert [summary] = IngredientSummary.summarize(lines)
    assert Decimal.equal?(summary.grams, Decimal.new(175))
  end
end

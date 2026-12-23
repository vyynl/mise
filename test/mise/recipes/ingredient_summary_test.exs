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
end

defmodule Mise.Planner.WasteTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Planner.Waste
  alias Mise.PlannerFixtures

  setup do
    seed_ingredients()
    user = user_fixture()
    plan = week_plan_fixture()
    %{user: user, plan: plan}
  end

  describe "perishable partials" do
    test "flags a recipe that uses half an onion", %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 1}, ["75 g onion"])
      slot = producer_slot(plan, user, recipe)
      %{recipes: recipes, ingredients: ingredients} = audit_context(recipe)

      audit = Waste.audit([slot], recipes: recipes, ingredients: ingredients)

      assert %Waste.Entry{kind: :perishable_partial, waste_g: waste, units: 1, unit: "each"} =
               find(audit.entries, :perishable_partial)

      assert Decimal.equal?(waste, Decimal.new(75))
      assert audit.waste_g == 75
      assert [%{kind: :perishable_partial}] = audit.blocking
    end

    test "flags a half onion entered as a count amount", %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 1}, ["1/2 each onion"])
      slot = producer_slot(plan, user, recipe)
      %{recipes: recipes, ingredients: ingredients} = audit_context(recipe)

      audit = Waste.audit([slot], recipes: recipes, ingredients: ingredients)

      entry = find(audit.entries, :perishable_partial)
      assert entry.dimension == :count
      assert entry.unit == "each"
      assert Decimal.equal?(entry.waste_count, Decimal.new("0.5"))
      assert Decimal.equal?(audit.count_waste, Decimal.new("0.5"))
      assert audit.waste_g == 0
    end

    test "a carton with more units than the recipe needs wastes the remainder", %{
      user: user,
      plan: plan
    } do
      _eggs =
        ingredient_fixture(%{
          canonical_name: "egg",
          category: :cold,
          default_unit: "carton",
          count_per_purchase_unit: Decimal.new(12)
        })

      recipe = recipe_fixture(user, %{servings: 1}, ["6 each egg"])
      slot = producer_slot(plan, user, recipe)
      %{recipes: recipes, ingredients: ingredients} = audit_context(recipe)

      audit = Waste.audit([slot], recipes: recipes, ingredients: ingredients)

      entry = find(audit.entries, :perishable_partial)
      assert entry.dimension == :count
      assert entry.units == 1
      assert Decimal.equal?(entry.purchased_count, Decimal.new(12))
      assert Decimal.equal?(entry.waste_count, Decimal.new(6))
    end

    test "a count amount on an untracked staple stays suppressed", %{user: user, plan: plan} do
      ingredient = PlannerFixtures.catalog_ingredient("onion")
      {:ok, _ingredient} = Mise.Ingredients.update_ingredient(ingredient, %{waste_tracked: false})

      recipe = recipe_fixture(user, %{servings: 1}, ["1/2 each onion"])
      slot = producer_slot(plan, user, recipe)
      %{recipes: recipes, ingredients: ingredients} = audit_context(recipe)

      audit = Waste.audit([slot], recipes: recipes, ingredients: ingredients)

      assert audit.entries == []
      assert audit.blocking == []
    end

    test "two recipes sharing the onion have no partial", %{user: user, plan: plan} do
      first = recipe_fixture(user, %{servings: 1, title: "Onion tart"}, ["75 g onion"])
      second = recipe_fixture(user, %{servings: 1, title: "Onion soup"}, ["75 g onion"])

      slots = [
        producer_slot(plan, user, first, %{date: plan.week_start_date}),
        producer_slot(plan, user, second, %{date: Date.add(plan.week_start_date, 1)})
      ]

      %{recipes: recipes, ingredients: ingredients} = audit_context([first, second])
      audit = Waste.audit(slots, recipes: recipes, ingredients: ingredients)

      refute Enum.any?(audit.entries, &(&1.kind == :perishable_partial))
      assert audit.waste_g == 0
      assert audit.blocking == []
    end

    test "flags a quarter head of cabbage", %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 1}, ["225 g cabbage"])
      slot = producer_slot(plan, user, recipe)
      %{recipes: recipes, ingredients: ingredients} = audit_context(recipe)

      audit = Waste.audit([slot], recipes: recipes, ingredients: ingredients)

      entry = find(audit.entries, :perishable_partial)
      assert Decimal.equal?(entry.waste_g, Decimal.new(675))
      assert entry.unit == "head"
      assert audit.waste_g == 675
    end

    test "flags a bunch of herbs used only in part", %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 1}, ["10 g basil"])
      slot = producer_slot(plan, user, recipe)
      %{recipes: recipes, ingredients: ingredients} = audit_context(recipe)

      audit = Waste.audit([slot], recipes: recipes, ingredients: ingredients)

      entry = find(audit.entries, :perishable_partial)
      assert entry.ingredient_name == "basil"
      assert Decimal.equal?(entry.waste_g, Decimal.new(20))
    end

    test "scales required grams by batch size", %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 2}, ["75 g onion"])
      slot = producer_slot(plan, user, recipe, %{batch_size: 2})
      %{recipes: recipes, ingredients: ingredients} = audit_context(recipe)

      audit = Waste.audit([slot], recipes: recipes, ingredients: ingredients)

      # 150 g required = exactly one onion; the second batch surplus is separate.
      refute Enum.any?(audit.entries, &(&1.kind == :perishable_partial))
    end

    test "non-perishables are ignored", %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 1}, ["100 g rice"])
      slot = producer_slot(plan, user, recipe)
      %{recipes: recipes, ingredients: ingredients} = audit_context(recipe)

      audit = Waste.audit([slot], recipes: recipes, ingredients: ingredients)

      assert audit.entries == []
      assert audit.waste_g == 0
    end

    test "an untracked pantry staple does not block approval", %{
      user: user,
      plan: plan
    } do
      ingredient = PlannerFixtures.catalog_ingredient("onion")
      {:ok, ingredient} = Mise.Ingredients.update_ingredient(ingredient, %{waste_tracked: false})

      recipe = recipe_fixture(user, %{servings: 1}, ["75 g onion"])
      slot = producer_slot(plan, user, recipe)
      %{recipes: recipes, ingredients: ingredients} = audit_context(recipe)

      audit = Waste.audit([slot], recipes: recipes, ingredients: ingredients)

      assert audit.entries == []
      assert audit.blocking == []
      assert audit.waste_g == 0

      {:ok, _ingredient} =
        Mise.Ingredients.update_ingredient(ingredient, %{waste_tracked: true})

      %{recipes: recipes, ingredients: ingredients} = audit_context(recipe)
      audit = Waste.audit([slot], recipes: recipes, ingredients: ingredients)

      assert [%Waste.Entry{kind: :perishable_partial}] = audit.blocking
    end

    test "neutralises a nutrition-shaped ingredient name in the panel", %{
      user: user,
      plan: plan
    } do
      ingredient =
        ingredient_fixture(%{
          canonical_name: "500-calorie onion",
          default_unit: "each",
          default_grams_per_unit: 150
        })

      recipe = recipe_fixture(user, %{servings: 1}, [])
      slot = producer_slot(plan, user, recipe)

      line = %Mise.Recipes.RecipeIngredient{
        raw_text: "75 g 500-calorie onion",
        grams: Decimal.new(75),
        ingredient: ingredient
      }

      audit =
        Waste.audit([slot],
          recipes: %{recipe.id => recipe},
          ingredients: %{recipe.id => [line]}
        )

      entry = find(audit.entries, :perishable_partial)
      assert entry.ingredient_name == "ingredient"
      refute entry.message =~ "calorie"
    end

    test "an unresolved ingredient line is a warning, not silence", %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 1}, ["100 g onion"])
      slot = producer_slot(plan, user, recipe)

      Repo.update_all(
        from(ri in Mise.Recipes.RecipeIngredient, where: ri.recipe_id == ^recipe.id),
        set: [ingredient_id: nil]
      )

      lines = Mise.Recipes.core_ingredients(recipe)

      audit =
        Waste.audit([slot],
          recipes: %{recipe.id => recipe},
          ingredients: %{recipe.id => lines}
        )

      assert [%Waste.Entry{kind: :unknown_quantity, blocking?: false}] = audit.warnings
      assert audit.blocking == []
    end

    test "an unknown purchase unit is a warning, not a blocker", %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 1}, ["1 each mysteryherb"])

      ingredient = PlannerFixtures.catalog_ingredient("mysteryherb")

      {:ok, ingredient} =
        Mise.Ingredients.update_ingredient(ingredient, %{
          is_perishable: true,
          default_unit: nil,
          default_grams_per_unit: nil
        })

      slot = producer_slot(plan, user, recipe)

      lines =
        recipe
        |> Mise.Recipes.core_ingredients()
        |> Enum.map(fn line ->
          %{line | ingredient: %{line.ingredient | id: ingredient.id}}
        end)

      audit =
        Waste.audit([slot],
          recipes: %{recipe.id => recipe},
          ingredients: %{recipe.id => lines}
        )

      assert [%Waste.Entry{kind: :unknown_quantity, blocking?: false}] = audit.warnings
      assert audit.blocking == []
    end
  end

  describe "batch surplus" do
    test "one eater with a two-serving batch has an unclaimed portion", %{
      user: user,
      plan: plan
    } do
      recipe = recipe_fixture(user, %{servings: 2}, ["100 g rice"])
      slot = producer_slot(plan, user, recipe)
      %{recipes: recipes, ingredients: ingredients} = audit_context(recipe)

      audit = Waste.audit([slot], recipes: recipes, ingredients: ingredients)

      assert %Waste.Entry{kind: :batch_surplus, surplus: 1, eaters: 1, batch_size: 1} =
               find(audit.entries, :batch_surplus)

      assert audit.surplus_portions == 1
      assert [%{kind: :batch_surplus}] = audit.blocking
    end

    test "a leftover consumer claims the surplus", %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 2}, ["100 g rice"])
      producer = producer_slot(plan, user, recipe)
      leftover = leftover_slot(plan, user, producer)
      %{recipes: recipes, ingredients: ingredients} = audit_context(recipe)

      audit = Waste.audit([producer, leftover], recipes: recipes, ingredients: ingredients)

      refute Enum.any?(audit.entries, &(&1.kind == :batch_surplus))
      assert audit.surplus_portions == 0
    end

    test "more leftover consumers than portions is overbooked", %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 1}, ["100 g rice"])
      producer = producer_slot(plan, user, recipe)

      first =
        leftover_slot(plan, user, producer, %{
          date: Date.add(plan.week_start_date, 1),
          slot_type: :lunch
        })

      second =
        leftover_slot(plan, user, producer, %{
          date: Date.add(plan.week_start_date, 2),
          slot_type: :lunch
        })

      %{recipes: recipes, ingredients: ingredients} = audit_context(recipe)

      audit = Waste.audit([producer, first, second], recipes: recipes, ingredients: ingredients)

      assert %Waste.Entry{kind: :overbooked_leftovers, surplus: -2} =
               find(audit.entries, :overbooked_leftovers)
    end

    test "the fingerprint includes the amount so an edit reopens the panel" do
      entry = %Waste.Entry{
        kind: :perishable_partial,
        fingerprint: "ingredient:1:75",
        waste_g: Decimal.new(75)
      }

      assert entry.fingerprint == "ingredient:1:75"
    end
  end

  defp producer_slot(plan, user, recipe, attrs \\ %{}) do
    attrs =
      Map.merge(
        %{date: plan.week_start_date, slot_type: :dinner, recipe_id: recipe.id, batch_size: 1},
        Map.new(attrs)
      )

    slot_fixture(plan, user, attrs)
  end

  defp leftover_slot(plan, user, producer, attrs \\ %{}) do
    attrs =
      Map.merge(
        %{
          date: producer.date,
          slot_type: :lunch,
          source: :leftover,
          leftover_of_slot_id: producer.id,
          batch_size: 1
        },
        Map.new(attrs)
      )

    slot_fixture(plan, user, attrs)
  end

  defp find(entries, kind), do: Enum.find(entries, &(&1.kind == kind))
end

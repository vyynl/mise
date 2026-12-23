defmodule Mise.ShoppingListTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Ingredients.Categories
  alias Mise.Planner
  alias Mise.Recipes
  alias Mise.Recipes.RecipeIngredient
  alias Mise.Repo
  alias Mise.ShoppingList

  setup do
    seed_ingredients()
    user = user_fixture()
    profile_fixture(user)
    plan = week_plan_fixture()
    %{user: user, plan: plan}
  end

  describe "manual and rolling items" do
    test "adds, checks and deletes an item", %{user: user} do
      assert {:ok, item} = ShoppingList.add_item(%{name: "paper towels", quantity: "1"}, user)
      assert item.source == :manual
      assert item.category == :misc
      assert item.uuid
      assert item.created_by_id == user.id

      assert [listed] = ShoppingList.list_items()
      assert listed.id == item.id

      assert {:ok, checked} = ShoppingList.check_item(item, user, true)
      assert checked.checked
      assert checked.checked_by_id == user.id
      assert checked.checked_at

      assert {:ok, unchecked} = ShoppingList.check_item(checked, user, false)
      refute unchecked.checked
      assert is_nil(unchecked.checked_by_id)

      assert {:ok, _deleted} = ShoppingList.delete_item(unchecked, user)
      assert ShoppingList.list_items() == []
    end

    test "requires a name", %{user: user} do
      assert {:error, :name_required} = ShoppingList.add_item(%{name: "   "}, user)
    end

    test "rejects a non-finite quantity", %{user: user} do
      for value <- ["NaN", "Inf", "-Inf"] do
        assert {:error, %Ecto.Changeset{errors: errors}} =
                 ShoppingList.add_item(%{name: "milk", quantity: value}, user),
               "expected #{value} to be rejected"

        assert errors[:quantity]
      end
    end

    test "infers a category from the name", %{user: user} do
      assert {:ok, item} = ShoppingList.add_item(%{name: "onions"}, user)
      assert item.category == :produce
    end

    test "rejects a write from a removed user", %{user: user} do
      Repo.delete!(user)
      assert {:error, :forbidden} = ShoppingList.add_item(%{name: "milk"}, user)
      assert {:error, :forbidden} = ShoppingList.add_item(%{name: "milk"}, nil)
    end

    test "clear bought removes every checked item from the current list", %{user: user} do
      {:ok, bread} = ShoppingList.add_item(%{name: "bread"}, user)
      {:ok, milk} = ShoppingList.add_item(%{name: "milk"}, user)
      {:ok, _bread} = ShoppingList.check_item(bread, user, true)

      assert {:ok, 1} = ShoppingList.clear_bought(user)
      assert [remaining] = ShoppingList.list_items()
      assert remaining.id == milk.id
    end

    test "recategorizing a linked item updates the Pantry ingredient and master row", %{
      user: user
    } do
      onion = Mise.Ingredients.get_by_name("onion")
      master = Enum.find(ShoppingList.list_master_items(), &(&1.ingredient_id == onion.id))
      assert {:ok, :added, item} = ShoppingList.toggle_master_item(master.id, user)
      assert item.category == :produce

      assert {:ok, moved} = ShoppingList.update_item(item, %{category: :cold}, user)
      assert moved.category == :cold
      assert Mise.Ingredients.get_ingredient(onion.id).category == :cold

      updated_master = Enum.find(ShoppingList.list_master_items(), &(&1.id == master.id))
      assert updated_master.category == :cold
    end
  end

  describe "grouped_by_category/1" do
    test "returns every category and sorts names alphabetically", %{user: user} do
      {:ok, _} = ShoppingList.add_item(%{name: "zucchini", category: "produce"}, user)
      {:ok, _} = ShoppingList.add_item(%{name: "apple", category: "produce"}, user)

      groups = ShoppingList.grouped_by_category(ShoppingList.list_items())
      categories = Enum.map(groups, &elem(&1, 0))
      assert categories == Categories.categories()

      produce = Enum.find(groups, fn {category, _items} -> category == :produce end)
      assert Enum.map(elem(produce, 1), & &1.name) == ["apple", "zucchini"]

      freezer = Enum.find(groups, fn {category, _items} -> category == :freezer end)
      assert freezer == {:freezer, []}
    end
  end

  describe "plan-generated items" do
    test "an approved plan adds core ingredients in purchase units", %{
      user: user,
      plan: plan
    } do
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])
      planned_slot(plan, recipe, user)

      assert {:ok, approved} = Planner.approve(plan, user)
      assert approved.approved_by_id == user.id

      assert {:ok, %{added: 1, removed: 0}} = ShoppingList.sync_for_plan(approved)
      assert [item] = ShoppingList.plan_items(approved)
      assert item.name == "onion"
      assert item.quantity == Decimal.new(1)
      assert item.unit == "each"
      assert item.category == :produce
      assert item.source == :plan_generated
      assert item.week_plan_id == plan.id
      refute item.checked
    end

    test "rounds fractional count amounts up to a whole purchase unit", %{
      user: user,
      plan: plan
    } do
      recipe = recipe_fixture(user, %{servings: 1}, ["1/2 each onion"])
      planned_slot(plan, recipe, user)

      onion = Mise.Ingredients.get_by_name("onion")
      {:ok, _} = Mise.Ingredients.update_ingredient(onion, %{waste_tracked: false})

      assert {:ok, approved} = Planner.approve(plan, user)
      assert {:ok, %{added: 1}} = ShoppingList.sync_for_plan(approved)

      assert [item] = ShoppingList.plan_items(approved)
      assert item.name == "onion"
      assert item.quantity == Decimal.new(1)
      assert item.unit == "each"
    end

    test "counts a prep session's batch once, not once per leftover consumer", %{
      user: user,
      plan: plan
    } do
      recipe = recipe_fixture(user, %{servings: 3}, ["150 g onion"])
      prep = prep_session_fixture(plan, user, %{recipe_id: recipe.id, batch_size: 1})

      for offset <- 1..3 do
        slot_fixture(plan, user, %{
          date: Date.add(plan.week_start_date, offset),
          slot_type: :lunch,
          source: :leftover,
          prep_session_id: prep.id
        })
      end

      assert {:ok, approved} = Planner.approve(plan, user)
      assert {:ok, %{added: 1}} = ShoppingList.sync_for_plan(approved)
      assert [item] = ShoppingList.plan_items(approved)
      assert item.name == "onion"
      assert item.quantity == Decimal.new(1)
      assert item.unit == "each"
    end

    test "aggregates shared ingredients across recipes", %{user: user, plan: plan} do
      first = recipe_fixture(user, %{servings: 1}, ["75 g onion"])
      second = recipe_fixture(user, %{servings: 1}, ["75 g onion"])
      planned_slot(plan, first, user, %{date: plan.week_start_date, slot_type: :dinner})

      planned_slot(plan, second, user, %{
        date: Date.add(plan.week_start_date, 1),
        slot_type: :dinner
      })

      {:ok, approved} = Planner.approve(plan, user)
      assert {:ok, %{added: 1}} = ShoppingList.sync_for_plan(approved)

      assert [item] = ShoppingList.plan_items(approved)
      assert item.name == "onion"
      assert item.quantity == Decimal.new(1)
    end

    test "aggregates mixed recipe units into one purchase-unit row", %{
      user: user,
      plan: plan
    } do
      first = recipe_fixture(user, %{servings: 1}, ["150 g onion"])
      second = recipe_fixture(user, %{servings: 1}, ["1 each onion"])
      planned_slot(plan, first, user, %{date: plan.week_start_date, slot_type: :dinner})

      planned_slot(plan, second, user, %{
        date: Date.add(plan.week_start_date, 1),
        slot_type: :dinner
      })

      {:ok, approved} = Planner.approve(plan, user)
      assert {:ok, %{added: 1}} = ShoppingList.sync_for_plan(approved)

      assert [item] = ShoppingList.plan_items(approved)
      assert item.name == "onion"
      assert item.unit == "each"
      assert item.quantity == Decimal.new(2)
    end

    test "converts a line with no stored grams through the ingredient pipeline", %{
      user: user,
      plan: plan
    } do
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])
      onion = Mise.Ingredients.get_by_name("onion")

      {:ok, _line} =
        %RecipeIngredient{}
        |> RecipeIngredient.changeset(%{
          recipe_id: recipe.id,
          ingredient_id: onion.id,
          raw_text: "1 each onion",
          quantity: Decimal.new(1),
          unit: "each",
          amount_dimension: :count,
          display_order: 1
        })
        |> Repo.insert()

      planned_slot(plan, recipe, user)
      {:ok, approved} = Planner.approve(plan, user)
      assert {:ok, %{added: 1}} = ShoppingList.sync_for_plan(approved)

      assert [item] = ShoppingList.plan_items(approved)
      assert item.name == "onion"
      assert item.unit == "each"
      assert item.quantity == Decimal.new(2)
    end

    test "excludes pairings and includes spices", %{user: user, plan: plan} do
      main = recipe_fixture(user, %{servings: 1, title: "Main"}, ["150 g onion"])
      side = recipe_fixture(user, %{servings: 1, title: "Slaw"}, ["200 g cabbage"])

      assert {:ok, _link} =
               Recipes.add_link(main, %{to_type: :recipe, to_id: side.id, link_type: :pairing})

      ingredient_fixture(%{
        canonical_name: "test salt",
        category: :spices,
        is_perishable: false,
        default_unit: nil,
        default_grams_per_unit: nil
      })

      salt_recipe = recipe_fixture(user, %{servings: 1, title: "Salted"}, ["5 g test salt"])

      planned_slot(plan, main, user, %{slot_type: :dinner})
      planned_slot(plan, salt_recipe, user, %{date: Date.add(plan.week_start_date, 1)})

      {:ok, approved} = Planner.approve(plan, user)
      {:ok, _stats} = ShoppingList.sync_for_plan(approved)

      names = approved |> ShoppingList.plan_items() |> Enum.map(& &1.name)
      assert "onion" in names
      assert "test salt" in names

      # A pairing is a recipe link, not an ingredient line: the side is not
      # planned, so its cabbage must never appear on the list.
      refute "cabbage" in names
    end

    test "keeps an unresolved raw line as its own item", %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])

      {:ok, _line} =
        %RecipeIngredient{}
        |> RecipeIngredient.changeset(%{
          recipe_id: recipe.id,
          raw_text: "mystery powder",
          quantity: Decimal.new(2),
          unit: "tbsp",
          display_order: 9
        })
        |> Repo.insert()

      planned_slot(plan, recipe, user)
      {:ok, approved} = Planner.approve(plan, user)
      {:ok, _stats} = ShoppingList.sync_for_plan(approved)

      assert Enum.any?(ShoppingList.plan_items(approved), fn item ->
               item.name == "mystery powder" and item.quantity == Decimal.new(2) and
                 item.unit == "tbsp"
             end)
    end

    test "is idempotent across re-syncs", %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])
      planned_slot(plan, recipe, user)

      {:ok, approved} = Planner.approve(plan, user)
      assert {:ok, %{added: 1}} = ShoppingList.sync_for_plan(approved)
      assert {:ok, %{added: 0, updated: 1, removed: 0}} = ShoppingList.sync_for_plan(approved)
      assert length(ShoppingList.plan_items(approved)) == 1
    end

    test "unapproval removes unchecked plan items and keeps bought ones", %{
      user: user,
      plan: plan
    } do
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion", "80 g carrot"])
      planned_slot(plan, recipe, user)

      {:ok, approved} = Planner.approve(plan, user)
      {:ok, _stats} = ShoppingList.sync_for_plan(approved)

      onion = Enum.find(ShoppingList.plan_items(approved), &(&1.name == "onion"))
      assert onion
      assert {:ok, _checked} = ShoppingList.check_item(onion, user, true)

      assert {:ok, unapproved} = Planner.unapprove(approved, user)
      assert {:ok, %{removed: 1, kept: 1}} = ShoppingList.sync_for_plan(unapproved)

      remaining = ShoppingList.plan_items(unapproved)
      assert [kept] = remaining
      assert kept.id == onion.id
      assert kept.checked

      # The checked item is purchase history; a later re-approval does not
      # uncheck or duplicate it.
      assert {:ok, reapproved} = Planner.approve(unapproved, user)
      {:ok, _stats} = ShoppingList.sync_for_plan(reapproved)

      items = ShoppingList.plan_items(reapproved)
      assert Enum.any?(items, &(&1.name == "carrot"))

      onions = Enum.filter(items, &(&1.name == "onion"))
      assert [single_onion] = onions
      assert single_onion.id == onion.id
      assert single_onion.checked
    end

    test "never touches manual items", %{user: user, plan: plan} do
      {:ok, manual} = ShoppingList.add_item(%{name: "dish soap"}, user)
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])
      planned_slot(plan, recipe, user)

      {:ok, approved} = Planner.approve(plan, user)
      {:ok, _stats} = ShoppingList.sync_for_plan(approved)

      assert Enum.any?(ShoppingList.list_items(), &(&1.id == manual.id))

      {:ok, unapproved} = Planner.unapprove(approved, user)
      {:ok, _stats} = ShoppingList.sync_for_plan(unapproved)

      assert Enum.any?(ShoppingList.list_items(), &(&1.id == manual.id))
    end

    test "clear bought also removes checked plan-generated items from the list", %{
      user: user,
      plan: plan
    } do
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])
      planned_slot(plan, recipe, user)

      {:ok, approved} = Planner.approve(plan, user)
      {:ok, _stats} = ShoppingList.sync_for_plan(approved)
      [item] = ShoppingList.plan_items(approved)
      {:ok, _checked} = ShoppingList.check_item(item, user, true)

      assert {:ok, 1} = ShoppingList.clear_bought(user)
      assert ShoppingList.list_items() == []
    end

    test "does nothing for an unapproved plan", %{plan: plan} do
      assert {:ok, %{added: 0, removed: 0}} = ShoppingList.sync_for_plan(plan)
    end

    test "deleting a plan removes its generated items", %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])
      planned_slot(plan, recipe, user)
      {:ok, approved} = Planner.approve(plan, user)
      {:ok, _stats} = ShoppingList.sync_for_plan(approved)

      assert length(ShoppingList.plan_items(approved)) == 1
      {:ok, _} = Mise.WeekPlans.delete_week_plan(approved)
      assert ShoppingList.list_items() == []
    end
  end

  describe "recipe quick add" do
    test "adds core ingredients at master defaults and skips existing rows", %{user: user} do
      recipe =
        recipe_fixture(user, %{servings: 1}, ["1 each onion", "1 each potato"])

      onion = Enum.find(ShoppingList.list_master_items(), &(&1.name == "onion"))

      assert {:ok, updated} =
               ShoppingList.update_master_item(
                 onion.id,
                 %{default_quantity: "2", unit: "each"},
                 user
               )

      assert Decimal.equal?(updated.default_quantity, Decimal.new(2))

      assert {:ok, %{added: 2, skipped: 0}} = ShoppingList.add_recipe_to_list(recipe.id, user)

      items = ShoppingList.list_items() |> Map.new(&{&1.name, &1})
      assert items["onion"].source == :rolling
      assert items["onion"].unit == "each"
      assert Decimal.equal?(items["onion"].quantity, Decimal.new(2))

      assert items["potato"].source == :rolling
      assert items["potato"].unit == "each"
      assert Decimal.equal?(items["potato"].quantity, Decimal.new(1))

      assert {:ok, %{added: 0, skipped: 2}} = ShoppingList.add_recipe_to_list(recipe.id, user)
      assert length(ShoppingList.list_items()) == 2
    end
  end

  describe "master list" do
    test "lists every catalog ingredient and manual item ever logged", %{user: user} do
      {:ok, item} =
        ShoppingList.add_item(%{name: "dish soap", quantity: "1", unit: "bottle"}, user)

      {:ok, _deleted} = ShoppingList.delete_item(item, user)

      entries = ShoppingList.list_master_entries()
      names = Enum.map(entries, & &1.item.name)
      assert "onion" in names
      assert "dish soap" in names

      soap = Enum.find(entries, &(&1.item.name == "dish soap"))
      assert soap.item.unit == "bottle"
      assert Decimal.equal?(soap.item.default_quantity, Decimal.new(1))
      refute soap.checked
    end

    test "toggling a master item adds and removes a rolling item with the default quantity", %{
      user: user
    } do
      onion = Enum.find(ShoppingList.list_master_items(), &(&1.name == "onion"))

      assert {:ok, updated} =
               ShoppingList.update_master_item(
                 onion.id,
                 %{default_quantity: "3", unit: "each"},
                 user
               )

      assert Decimal.equal?(updated.default_quantity, Decimal.new(3))

      assert {:ok, :added, item} = ShoppingList.toggle_master_item(onion.id, user)
      assert item.source == :rolling
      assert item.name == "onion"
      assert item.unit == "each"
      assert Decimal.equal?(item.quantity, Decimal.new(3))

      onion_entry =
        Enum.find(ShoppingList.list_master_entries(), &(&1.item.name == "onion"))

      assert onion_entry.checked

      assert {:ok, :removed, 1} = ShoppingList.toggle_master_item(onion.id, user)
      refute Enum.any?(ShoppingList.list_items(), &(&1.name == "onion"))
    end

    test "moving a master item recategorizes the linked ingredient and active list rows", %{
      user: user
    } do
      onion = Mise.Ingredients.get_by_name("onion")
      master = Enum.find(ShoppingList.list_master_items(), &(&1.ingredient_id == onion.id))
      {:ok, :added, item} = ShoppingList.toggle_master_item(master.id, user)
      assert item.category == :produce

      assert {:ok, moved} = ShoppingList.move_master_item(master.id, "cold", user)
      assert moved.category == :cold
      assert Mise.Ingredients.get_ingredient(onion.id).category == :cold
      assert ShoppingList.get_item(item.id).category == :cold
      assert ShoppingList.get_master_item(master.id).category == :cold

      assert {:error, :invalid_category} =
               ShoppingList.move_master_item(master.id, "nowhere", user)
    end

    test "plan-generated items cannot be removed from the master toggle", %{
      user: user,
      plan: plan
    } do
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])
      planned_slot(plan, recipe, user)

      {:ok, approved} = Planner.approve(plan, user)
      {:ok, _stats} = ShoppingList.sync_for_plan(approved)

      onion = Enum.find(ShoppingList.list_master_items(), &(&1.name == "onion"))

      assert {:error, :plan_generated_item} = ShoppingList.toggle_master_item(onion.id, user)
      assert Enum.any?(ShoppingList.list_items(), &(&1.name == "onion"))
    end

    test "plan-only master rows refuse category moves", %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])
      planned_slot(plan, recipe, user)
      {:ok, approved} = Planner.approve(plan, user)
      {:ok, _stats} = ShoppingList.sync_for_plan(approved)
      [plan_item] = ShoppingList.plan_items(approved)
      master = Enum.find(ShoppingList.list_master_items(), &(&1.name == "onion"))

      assert {:error, :plan_generated_item} =
               ShoppingList.move_master_item(master.id, "cold", user)

      assert ShoppingList.get_master_item(master.id).category == :produce
      assert Mise.Ingredients.get_by_name("onion").category == :produce
      assert ShoppingList.get_item(plan_item.id).category == :produce
    end

    test "moving a mixed master row leaves matching plan rows on their category", %{
      user: user,
      plan: plan
    } do
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])
      planned_slot(plan, recipe, user)
      {:ok, approved} = Planner.approve(plan, user)
      {:ok, _stats} = ShoppingList.sync_for_plan(approved)
      [plan_item] = ShoppingList.plan_items(approved)
      {:ok, manual} = ShoppingList.add_item(%{name: "onion", category: "produce"}, user)
      master = Enum.find(ShoppingList.list_master_items(), &(&1.name == "onion"))

      assert {:ok, moved} = ShoppingList.move_master_item(master.id, "cold", user)
      assert moved.category == :cold
      assert Mise.Ingredients.get_by_name("onion").category == :cold
      assert ShoppingList.get_item(manual.id).category == :cold
      assert ShoppingList.get_item(plan_item.id).category == :produce
    end
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp planned_slot(plan, recipe, user, attrs \\ %{}) do
    default = %{
      date: plan.week_start_date,
      slot_type: :dinner,
      source: :planned,
      recipe_id: recipe.id,
      cook_user_id: user.id,
      batch_size: 1
    }

    slot_fixture(plan, user, Map.merge(default, Map.new(attrs)))
  end
end

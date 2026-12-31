defmodule Mise.IngredientsTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures

  alias Mise.Ingredients
  alias Mise.Ingredients.Ingredient
  alias Mise.Recipes
  alias Mise.Recipes.RecipeIngredient
  alias Mise.Repo
  alias Mise.ShoppingList

  describe "count packaging" do
    test "a countable purchase unit makes count_per_purchase_unit meaningful" do
      assert Ingredient.countable_packaging?("carton")
      assert Ingredient.countable_packaging?("each")
      assert Ingredient.countable_packaging?("dozen")
      refute Ingredient.countable_packaging?("g")
      refute Ingredient.countable_packaging?("cup")
      refute Ingredient.countable_packaging?("container")
      refute Ingredient.countable_packaging?("")
      refute Ingredient.countable_packaging?(nil)
    end

    test "the editor offers packaging for a count unit or a stored count" do
      assert Ingredient.count_packaging?("carton", nil)
      refute Ingredient.count_packaging?("kg", nil)
      assert Ingredient.count_packaging?("kg", Decimal.new(12))
    end
  end

  describe "conversion" do
    test "converts a volume unit through a per-ingredient table" do
      {:ok, flour} =
        Ingredients.create_ingredient(%{
          canonical_name: "test flour",
          category: :baking,
          display_unit: "cup"
        })

      {:ok, _} = Ingredients.put_unit_conversion(flour, "cup", Decimal.new(120))
      flour = Ingredients.get_ingredient!(flour.id)

      assert {grams, :unit_table} =
               Ingredients.grams_for(flour, Decimal.new("1.5"), "cup", :volume)

      assert Decimal.equal?(grams, Decimal.new(180))
    end

    test "converts millilitres through density" do
      {:ok, milk} =
        Ingredients.create_ingredient(%{
          canonical_name: "test milk",
          category: :cold,
          density_g_per_ml: Decimal.new("1.03")
        })

      {grams, :density} =
        Ingredients.grams_for(milk, Decimal.new(1), "cup", :volume)

      assert Decimal.compare(grams, Decimal.new(240)) == :gt
    end

    test "leaves a count amount without a conversion as unknown" do
      {:ok, chicken} =
        Ingredients.create_ingredient(%{
          canonical_name: "test chicken breast",
          category: :meat,
          default_unit: "pack",
          default_grams_per_unit: Decimal.new(500)
        })

      assert {nil, :none} = Ingredients.grams_for(chicken, Decimal.new(1), "breast", :count)
    end
  end

  describe "catalog maintenance" do
    test "merges a duplicate into the target and moves every reference" do
      user = user_fixture()

      {:ok, source} =
        Ingredients.create_ingredient(%{
          canonical_name: "Merge Source",
          category: :produce,
          default_unit: "each",
          default_grams_per_unit: Decimal.new(100)
        })

      {:ok, target} =
        Ingredients.create_ingredient(%{
          canonical_name: "Merge Target",
          category: :produce,
          aliases: ["target alias"]
        })

      {:ok, recipe} =
        Recipes.create_recipe(
          %{title: "Merge Soup", raw_ingredients: "1 Merge Source"},
          user
        )

      [line] = Recipes.core_ingredients(recipe)

      assert {:ok, _link} =
               Recipes.add_link(recipe, %{
                 to_type: :ingredient,
                 to_id: source.id,
                 link_type: :served_with
               })

      assert {:ok, item} =
               ShoppingList.add_item(
                 %{name: source.canonical_name, ingredient_id: source.id},
                 user
               )

      assert {:ok, _conversion} =
               Ingredients.put_unit_conversion(source, "cup", Decimal.new(100))

      assert {:ok, merged} = Ingredients.merge_ingredients(source, target)
      assert merged.id == target.id
      assert Ingredients.get_ingredient(source.id) == nil

      merged = Ingredients.get_ingredient!(target.id)
      assert source.canonical_name in merged.aliases
      assert "target alias" in merged.aliases

      assert Repo.get!(RecipeIngredient, line.id).ingredient_id == target.id
      assert [%{target: %Ingredient{id: target_id}}] = Recipes.recommendations(recipe)
      assert target_id == target.id
      assert ShoppingList.get_item(item.id).ingredient_id == target.id
      assert Enum.any?(Ingredients.unit_conversions(merged), &(&1.unit == "cup"))
    end

    test "deletes an ingredient and removes links without losing raw text" do
      user = user_fixture()

      {:ok, ingredient} =
        Ingredients.create_ingredient(%{canonical_name: "Delete Me", category: :produce})

      {:ok, recipe} =
        Recipes.create_recipe(%{title: "Delete Soup", raw_ingredients: "1 Delete Me"}, user)

      [line] = Recipes.core_ingredients(recipe)
      assert line.ingredient_id == ingredient.id

      assert {:ok, _link} =
               Recipes.add_link(recipe, %{
                 to_type: :ingredient,
                 to_id: ingredient.id,
                 link_type: :served_with
               })

      assert {:ok, item} =
               ShoppingList.add_item(
                 %{name: ingredient.canonical_name, ingredient_id: ingredient.id},
                 user
               )

      assert {:ok, _deleted} = Ingredients.delete_ingredient(ingredient)
      assert Ingredients.get_ingredient(ingredient.id) == nil

      kept = Repo.get!(RecipeIngredient, line.id)
      assert kept.ingredient_id == nil
      assert kept.raw_text == "1 Delete Me"
      assert Recipes.recommendations(recipe) == []
      assert ShoppingList.get_item(item.id).ingredient_id == nil
    end

    test "deletes several ingredients at once and reports missing ids" do
      {:ok, first} =
        Ingredients.create_ingredient(%{canonical_name: "Bulk First", category: :produce})

      {:ok, second} =
        Ingredients.create_ingredient(%{canonical_name: "Bulk Second", category: :misc})

      {:ok, kept} =
        Ingredients.create_ingredient(%{canonical_name: "Bulk Kept", category: :misc})

      {deleted, failed} = Ingredients.delete_ingredients([first.id, second.id, 999_999])

      assert Enum.map(deleted, & &1.id) |> Enum.sort() == Enum.sort([first.id, second.id])
      assert failed == [999_999]
      assert Ingredients.get_ingredient(first.id) == nil
      assert Ingredients.get_ingredient(second.id) == nil
      assert Ingredients.get_ingredient(kept.id) != nil
    end
  end

  describe "changesets" do
    test "creates a manual ingredient and derives perishability" do
      assert {:ok, ingredient} =
               Ingredients.create_ingredient(%{
                 canonical_name: "Onion",
                 category: :produce
               })

      assert ingredient.name_key == "onion"
      assert ingredient.is_perishable
      assert ingredient.waste_tracked
      assert ingredient.source == :manual
      assert ingredient.aliases == []
    end

    test "rejects invalid categories, barcodes and negative macros" do
      assert {:error, changeset} =
               Ingredients.create_ingredient(%{canonical_name: "X", category: :nonsense})

      assert errors_on(changeset).category

      assert {:error, changeset} =
               Ingredients.create_ingredient(%{
                 canonical_name: "Y",
                 category: :misc,
                 barcode: "abc"
               })

      assert errors_on(changeset).barcode

      assert {:error, changeset} =
               Ingredients.create_ingredient(%{
                 canonical_name: "Z",
                 category: :misc,
                 kcal: -1
               })

      assert errors_on(changeset).kcal
    end

    test "normalizes the name key and keeps aliases as a list" do
      assert {:ok, ingredient} =
               Ingredients.create_ingredient(%{
                 canonical_name: "  Green   Onion ",
                 aliases: ["scallion", " spring onion ", ""],
                 category: :produce
               })

      assert ingredient.canonical_name == "Green Onion"
      assert ingredient.name_key == "green onion"
      assert ingredient.aliases == ["scallion", "spring onion"]
    end
  end

  describe "reads" do
    test "finds by canonical name and alias" do
      {:ok, onion} =
        Ingredients.create_ingredient(%{
          canonical_name: "Onion",
          aliases: ["yellow onion"],
          category: :produce
        })

      assert Ingredients.get_by_name("onion").id == onion.id
      assert Ingredients.get_by_name("YELLOW ONION").id == onion.id
      assert Ingredients.get_by_name("onions") == nil
    end

    test "searches names and aliases, and filters by category" do
      {:ok, _onion} =
        Ingredients.create_ingredient(%{
          canonical_name: "Onion",
          aliases: ["yellow onion"],
          category: :produce
        })

      {:ok, _rice} =
        Ingredients.create_ingredient(%{canonical_name: "Basmati Rice", category: :dry_goods})

      names = fn opts -> Ingredients.list_ingredients(opts) |> Enum.map(& &1.canonical_name) end

      assert names.(query: "onion") == ["Onion"]
      assert names.(query: "yellow") == ["Onion"]
      assert names.(category: :dry_goods) == ["Basmati Rice"]
      assert names.(category: "produce") == ["Onion"]
      assert length(names.(category: "bogus")) == 2
    end
  end

  describe "planner math" do
    test "spices are zeroed even when macros are stored" do
      {:ok, spice} =
        Ingredients.create_ingredient(%{
          canonical_name: "Smoked Paprika",
          category: :spices,
          kcal: 282,
          protein_g: 14,
          carbs_g: 54,
          fat_g: 13
        })

      assert {:ok, macros} = Ingredient.planner_macros(spice)
      assert Decimal.equal?(macros.kcal, Decimal.new(0))
      assert Decimal.equal?(macros.protein_g, Decimal.new(0))
      assert Decimal.equal?(macros.carbs_g, Decimal.new(0))
      assert Decimal.equal?(macros.fat_g, Decimal.new(0))
    end

    test "unknown macros stay unknown rather than becoming zero" do
      {:ok, stub} =
        Ingredients.create_ingredient(%{canonical_name: "Mystery", category: :misc})

      assert Ingredient.planner_macros(stub) == :unknown
    end

    test "partial macros keep missing nutrients unknown, not zero" do
      {:ok, ingredient} =
        Ingredients.create_ingredient(%{
          canonical_name: "Chicken Breast",
          category: :meat,
          kcal: 165,
          protein_g: 31
        })

      assert {:partial, macros} = Ingredient.planner_macros(ingredient)
      assert Decimal.equal?(macros.kcal, Decimal.new("165"))
      assert Decimal.equal?(macros.protein_g, Decimal.new("31"))
      assert macros.fat_g == :unknown
      assert macros.carbs_g == :unknown
    end

    test "complete macros are returned as decimals" do
      {:ok, ingredient} =
        Ingredients.create_ingredient(%{
          canonical_name: "Complete Chicken",
          category: :meat,
          kcal: 165,
          protein_g: 31,
          carbs_g: 0,
          fat_g: 4,
          fiber_g: 0
        })

      assert {:ok, macros} = Ingredient.planner_macros(ingredient)
      assert Decimal.equal?(macros.kcal, Decimal.new("165"))
      assert Decimal.equal?(macros.protein_g, Decimal.new("31"))
      assert Decimal.equal?(macros.fat_g, Decimal.new(4))
    end
  end

  describe "generic seeding" do
    test "creates a pending-review stub with an inferred category" do
      assert {:ok, stub} = Ingredients.find_or_create_stub("Red Onion")

      assert stub.source == :generic_pending_review
      assert stub.category == :produce
      assert stub.is_perishable
      assert Ingredients.list_pending_review() |> Enum.map(& &1.id) == [stub.id]
    end

    test "is idempotent, including through aliases" do
      {:ok, stub} = Ingredients.find_or_create_stub("Cilantro", aliases: ["coriander leaves"])

      assert {:ok, same} = Ingredients.find_or_create_stub("cilantro")
      assert same.id == stub.id

      assert {:ok, via_alias} = Ingredients.find_or_create_stub("Coriander Leaves")
      assert via_alias.id == stub.id
    end

    test "does not downgrade an existing curated record" do
      {:ok, curated} =
        Ingredients.create_ingredient(%{canonical_name: "Onion", category: :produce})

      assert {:ok, found} = Ingredients.find_or_create_stub("onion")
      assert found.id == curated.id
      assert found.source == :manual
    end

    test "confirming a stub promotes it to manual" do
      {:ok, stub} = Ingredients.find_or_create_stub("Cabbage")

      assert {:ok, confirmed} =
               Ingredients.confirm_ingredient(stub, %{
                 kcal: 25,
                 default_unit: "head",
                 default_grams_per_unit: "900"
               })

      assert confirmed.source == :manual
      assert Decimal.equal?(confirmed.kcal, Decimal.new("25"))
    end

    test "confirming an OFF record keeps the manual_over_off audit marker" do
      {:ok, ingredient} =
        Ingredients.create_ingredient(%{
          canonical_name: "Oat Milk",
          category: :drinks,
          source: :off
        })

      assert {:ok, confirmed} = Ingredients.confirm_ingredient(ingredient, %{kcal: 45})
      assert confirmed.source == :manual_over_off
    end
  end

  describe "barcode saves" do
    test "creates on first save and updates the same record on rescan" do
      barcode = "1234567890123"

      assert {:ok, first} =
               Ingredients.save_scanned(barcode, %{
                 canonical_name: "Oat Milk",
                 category: :drinks,
                 source: :off,
                 kcal: 45
               })

      assert first.barcode == barcode

      assert {:ok, second} =
               Ingredients.save_scanned(barcode, %{
                 canonical_name: "Oat Milk Barista",
                 category: :drinks,
                 source: :manual_over_off,
                 kcal: 60
               })

      assert second.id == first.id
      assert second.canonical_name == "Oat Milk Barista"
      assert second.source == :manual_over_off
      assert length(Ingredients.list_ingredients()) == 1
    end
  end

  describe "purchase unit seeds" do
    test "seed onion, cabbage and herbs with sensible defaults" do
      assert Ingredients.seed_defaults() > 0

      onion = Ingredients.get_by_name("onion")
      assert onion.default_unit == "each"
      assert Decimal.equal?(onion.default_grams_per_unit, Decimal.new(150))

      cabbage = Ingredients.get_by_name("cabbage")
      assert cabbage.default_unit == "head"

      basil = Ingredients.get_by_name("basil")
      assert basil.default_unit == "bunch"
      assert basil.category == :produce
    end

    test "seeding is idempotent and fills missing defaults" do
      {:ok, onion} = Ingredients.create_ingredient(%{canonical_name: "Onion", category: :produce})

      Ingredients.seed_defaults()
      assert Ingredients.seed_defaults() == 0

      updated = Ingredients.get_ingredient!(onion.id)
      assert updated.default_unit == "each"
    end
  end
end

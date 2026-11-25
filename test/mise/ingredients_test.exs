defmodule Mise.IngredientsTest do
  use Mise.DataCase, async: false

  alias Mise.Ingredients
  alias Mise.Ingredients.Ingredient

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

    test "known macros are returned as decimals" do
      {:ok, ingredient} =
        Ingredients.create_ingredient(%{
          canonical_name: "Chicken Breast",
          category: :meat,
          kcal: 165,
          protein_g: 31
        })

      assert {:ok, macros} = Ingredient.planner_macros(ingredient)
      assert Decimal.equal?(macros.kcal, Decimal.new("165"))
      assert Decimal.equal?(macros.protein_g, Decimal.new("31"))
      assert Decimal.equal?(macros.fat_g, Decimal.new(0))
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

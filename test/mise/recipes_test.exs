defmodule Mise.RecipesTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures

  alias Mise.Ingredients
  alias Mise.Ingredients.Ingredient
  alias Mise.Recipes
  alias Mise.Recipes.{IngredientParser, Recipe}

  setup do
    Ingredients.seed_defaults()
    user = user_fixture()
    %{user: user}
  end

  describe "manual recipes" do
    test "creates structured ingredient lines and resolves catalog stubs", %{user: user} do
      assert {:ok, recipe} =
               Recipes.create_recipe(
                 %{
                   title: "Onion Soup",
                   role: "entree",
                   servings: 2,
                   raw_ingredients: "2 each onion\n1 tsp salt",
                   instructions: "Cook the onions.\n\nAdd salt."
                 },
                 user
               )

      assert recipe.slug == "onion-soup"
      assert recipe.created_by == user.id
      assert recipe.raw_ingredients == ["2 each onion", "1 tsp salt"]

      lines = Recipes.core_ingredients(recipe)
      assert length(lines) == 2

      onion_line = Enum.find(lines, &(&1.raw_text == "2 each onion"))
      assert Decimal.equal?(onion_line.quantity, Decimal.new(2))
      assert onion_line.unit == "each"
      assert onion_line.ingredient.canonical_name == "onion"
      assert Decimal.equal?(onion_line.grams, Decimal.new(300))

      salt_line = Enum.find(lines, &(&1.raw_text == "1 tsp salt"))
      assert salt_line.ingredient.category == :spices
      assert {:ok, macros} = Ingredient.planner_macros(salt_line.ingredient)
      assert Decimal.equal?(macros.kcal, Decimal.new(0))
    end

    test "generates unique slugs for duplicate titles", %{user: user} do
      assert {:ok, first} = Recipes.create_recipe(%{title: "Flatbread"}, user)
      assert {:ok, second} = Recipes.create_recipe(%{title: "Flatbread"}, user)

      refute first.slug == second.slug
      assert second.slug =~ "flatbread-"
    end

    test "validates role, servings and title", %{user: user} do
      assert {:error, changeset} = Recipes.create_recipe(%{title: "", role: "entree"}, user)
      assert errors_on(changeset).title

      assert {:error, changeset} = Recipes.create_recipe(%{title: "X", role: "nonsense"}, user)
      assert errors_on(changeset).role

      assert {:error, changeset} = Recipes.create_recipe(%{title: "X", servings: 0}, user)
      assert errors_on(changeset).servings
    end

    test "updates fields and replaces ingredient lines when provided", %{user: user} do
      {:ok, recipe} = Recipes.create_recipe(%{title: "Soup", raw_ingredients: "1 onion"}, user)

      assert {:ok, updated} =
               Recipes.update_recipe(recipe, %{
                 title: "Better Soup",
                 raw_ingredients: "2 carrots\n1 onion"
               })

      assert updated.title == "Better Soup"
      assert length(Recipes.core_ingredients(updated)) == 2
    end
  end

  describe "weight model" do
    test "cooked override wins over raw × yield", %{user: user} do
      {:ok, recipe} =
        Recipes.create_recipe(
          %{
            title: "Rice",
            servings: 2,
            raw_weight_per_serving_g: 100,
            yield_multiplier_cooked: "2.5",
            cooked_weight_per_serving_g: 220
          },
          user
        )

      assert {:ok, grams} = Recipes.portion_weight(recipe)
      assert Decimal.equal?(grams, Decimal.new(220))
    end

    test "raw × yield is the fallback", %{user: user} do
      {:ok, recipe} =
        Recipes.create_recipe(
          %{
            title: "Rice",
            servings: 2,
            raw_weight_per_serving_g: 100,
            yield_multiplier_cooked: "2.5"
          },
          user
        )

      assert {:ok, grams} = Recipes.portion_weight(recipe)
      assert Decimal.equal?(grams, Decimal.new(250))
    end

    test "unknown weights are never guessed", %{user: user} do
      {:ok, recipe} = Recipes.create_recipe(%{title: "Mystery"}, user)
      assert Recipes.portion_weight(recipe) == :unknown
    end
  end

  describe "composition graph" do
    test "components are included by title and pairings are excluded from JSON-LD", %{user: user} do
      {:ok, parent} =
        Recipes.create_recipe(
          %{title: "Koftas", raw_ingredients: "500 g lamb mince", servings: 4},
          user
        )

      {:ok, slaw} = Recipes.create_recipe(%{title: "Cabbage Slaw", role: "component"}, user)
      {:ok, rice} = Recipes.create_recipe(%{title: "Basmati Rice", role: "side"}, user)

      assert {:ok, _} =
               Recipes.add_link(slaw, %{
                 to_type: :recipe,
                 to_id: parent.id,
                 link_type: :component_of
               })

      assert {:ok, _} =
               Recipes.add_link(parent, %{
                 to_type: :recipe,
                 to_id: rice.id,
                 link_type: :pairing
               })

      assert [%{recipe: component}] = Recipes.components(parent)
      assert component.id == slaw.id

      assert [%{target: %Recipe{} = pairing}] = Recipes.recommendations(parent)
      assert pairing.id == rice.id

      json_ld = Recipes.json_ld(parent, "https://mise.test")
      assert "Cabbage Slaw" in json_ld["recipeIngredient"]
      refute "Basmati Rice" in json_ld["recipeIngredient"]
      assert json_ld["url"] == "https://mise.test/r/#{parent.slug}"
    end

    test "self-links are rejected", %{user: user} do
      {:ok, recipe} = Recipes.create_recipe(%{title: "Solo"}, user)

      assert {:error, :self_link} =
               Recipes.add_link(recipe, %{
                 to_type: :recipe,
                 to_id: recipe.id,
                 link_type: :pairing
               })
    end

    test "pairings can target ingredients", %{user: user} do
      {:ok, recipe} = Recipes.create_recipe(%{title: "Curry"}, user)
      {:ok, rice_ingredient} = Ingredients.find_or_create_stub("Basmati Rice")

      assert {:ok, _} =
               Recipes.add_link(recipe, %{
                 to_type: :ingredient,
                 to_id: rice_ingredient.id,
                 link_type: :served_with
               })

      assert [%{target: %Ingredient{}}] = Recipes.recommendations(recipe)
    end
  end

  describe "meal tags" do
    test "tags, not role, decide slot eligibility" do
      assert Recipes.slot_compatible?(%Recipe{meal_lunch: true, meal_dinner: true}, :dinner)
      assert Recipes.slot_compatible?(%Recipe{meal_lunch: true, meal_dinner: true}, :lunch)
      refute Recipes.slot_compatible?(%Recipe{meal_snacks: true}, :dinner)
      refute Recipes.slot_compatible?(%Recipe{}, :dinner)
      assert Recipes.slot_compatible?(%Recipe{meal_snacks: true}, :snack)
    end

    test "new recipes default their tags from the culinary role" do
      entree = recipe_fixture_role(:entree)
      assert entree.meal_lunch
      assert entree.meal_dinner
      refute entree.meal_breakfast
      refute entree.meal_snacks

      snack = recipe_fixture_role(:snack)
      assert snack.meal_lunch
      assert snack.meal_snacks
      refute snack.meal_dinner

      component = recipe_fixture_role(:component)
      refute component.meal_breakfast
      refute component.meal_lunch
      refute component.meal_dinner
      refute component.meal_snacks
    end

    test "explicit tag fields override the role defaults, including none" do
      user = user_fixture()

      {:ok, recipe} =
        Recipes.create_recipe(
          %{
            title: "Tagged by hand",
            role: :entree,
            meal_breakfast: true,
            meal_lunch: false,
            meal_dinner: false,
            meal_snacks: true
          },
          user
        )

      assert recipe.meal_breakfast
      refute recipe.meal_lunch
      refute recipe.meal_dinner
      assert recipe.meal_snacks
    end
  end

  defp recipe_fixture_role(role) do
    user = user_fixture()
    {:ok, recipe} = Recipes.create_recipe(%{title: "Role #{role}", role: role}, user)
    recipe
  end

  describe "import commit" do
    test "creates the parent and opt-in component recipes", %{user: user} do
      proposal = %{
        title: "Koftas with Slaw",
        role: :entree,
        servings: 4,
        instructions: "Make the koftas.\n\nMake the slaw.",
        raw_ingredients: ["500 g lamb mince", "1 head cabbage"],
        source_url: "https://example.com/koftas",
        components: [
          %{
            title: "Koftas",
            role: :component,
            instructions: "Roll and grill.",
            raw_ingredients: []
          },
          %{
            title: "Slaw",
            role: :component,
            instructions: "Shred and dress.",
            raw_ingredients: []
          }
        ]
      }

      assert {:ok, recipe} =
               Recipes.commit_import(proposal, user, public: true)

      assert recipe.public
      assert recipe.source_url == "https://example.com/koftas"
      assert length(Recipes.core_ingredients(recipe)) == 2

      components = Recipes.components(recipe)
      assert Enum.map(components, & &1.recipe.title) |> Enum.sort() == ["Koftas", "Slaw"]
      assert Enum.all?(components, &(&1.link.link_type == :component_of))
      assert Enum.all?(components, &(&1.recipe.parent_recipe_id == recipe.id))
    end

    test "commits several selected proposals as separate recipes in one transaction", %{
      user: user
    } do
      proposals = [
        %{
          title: "First Soup",
          instructions: "Simmer the first soup.",
          raw_ingredients: ["1 onion"]
        },
        %{
          title: "Second Soup",
          instructions: "Simmer the second soup.",
          raw_ingredients: ["2 carrots", "1 tsp salt"]
        }
      ]

      assert {:ok, [first, second]} = Recipes.commit_import_many(proposals, user)
      assert first.title == "First Soup"
      assert second.title == "Second Soup"
      assert first.id != second.id
      assert length(Recipes.core_ingredients(first)) == 1
      assert length(Recipes.core_ingredients(second)) == 2
      assert Recipes.components(first) == []
      assert Recipes.components(second) == []

      assert Recipes.list_recipes() |> Enum.map(& &1.title) |> Enum.sort() == [
               "First Soup",
               "Second Soup"
             ]
    end

    test "rolls back every selected recipe when one proposal is invalid", %{user: user} do
      proposals = [
        %{title: "Valid Soup", raw_ingredients: ["1 onion"]},
        %{title: "", raw_ingredients: ["1 carrot"]}
      ]

      assert {:error, %Ecto.Changeset{}} = Recipes.commit_import_many(proposals, user)
      assert Recipes.list_recipes() == []
    end

    test "stores the imported description in recipe notes", %{user: user} do
      proposal = %{
        title: "Described Soup",
        notes: "A bright, herby bowl.",
        raw_ingredients: ["1 onion"]
      }

      assert {:ok, recipe} = Recipes.commit_import(proposal, user)
      assert recipe.notes == "A bright, herby bowl."
    end

    test "commits the active-minute override from the import review", %{user: user} do
      proposal = %{
        title: "Hands-on soup",
        raw_ingredients: ["1 onion"],
        prep_minutes: 10,
        cook_minutes: 40,
        active_minutes: 18
      }

      assert {:ok, recipe} = Recipes.commit_import(proposal, user)
      assert recipe.prep_minutes == 10
      assert recipe.cook_minutes == 40
      assert recipe.active_minutes == 18
      assert Recipe.active_minutes(recipe) == 18
      assert Recipe.elapsed_minutes(recipe) == 50
    end

    test "rejecting the split commits only the parent", %{user: user} do
      proposal = %{
        title: "Composite",
        raw_ingredients: ["1 onion"],
        components: [%{title: "Part", role: :component}]
      }

      assert {:ok, recipe} = Recipes.commit_import(proposal, user, components: [])
      assert Recipes.components(recipe) == []
    end

    test "commits structured rows, resolves aliases, and keeps count amounts", %{user: user} do
      {:ok, lamb} =
        Ingredients.create_ingredient(%{canonical_name: "lamb mince", category: :meat})

      {:ok, salt} =
        Ingredients.create_ingredient(%{
          canonical_name: "salt",
          aliases: ["kosher salt"],
          category: :spices
        })

      raw = [
        "1 lb / 500 g   lamb mince ((ground lamb))",
        "1 tsp cooking / kosher salt",
        "1/2 large onion",
        "2 cloves garlic"
      ]

      proposal = %{
        title: "Structured Import",
        raw_ingredients: raw,
        ingredients: Enum.map(raw, &IngredientParser.parse/1)
      }

      assert {:ok, recipe} = Recipes.commit_import(proposal, user)
      lines = Recipes.core_ingredients(recipe)

      lamb_line = Enum.find(lines, &(&1.raw_text =~ "lamb mince"))
      assert lamb_line.ingredient_id == lamb.id
      assert Decimal.equal?(lamb_line.grams, Decimal.new(500))
      assert lamb_line.amount_dimension == :mass
      assert lamb_line.measurement_kind == :equivalent
      assert lamb_line.notes == "ground lamb"
      assert length(lamb_line.measurement_components) == 2

      salt_line = Enum.find(lines, &(&1.raw_text =~ "kosher salt"))
      assert salt_line.ingredient_id == salt.id

      onion_line = Enum.find(lines, &(&1.raw_text =~ "onion"))
      assert Decimal.equal?(onion_line.quantity, Decimal.new("0.5"))
      assert onion_line.unit == "each"
      assert onion_line.amount_dimension == :count
      assert onion_line.notes == "large"

      garlic_line = Enum.find(lines, &(&1.raw_text =~ "garlic"))
      assert garlic_line.unit == "clove"
      assert garlic_line.amount_dimension == :count

      refute Ingredients.get_by_name("/ 500 g lamb mince ((ground lamb))")
    end
  end

  describe "search" do
    test "matches title, cuisine and raw ingredient text", %{user: user} do
      {:ok, chicken} =
        Recipes.create_recipe(
          %{
            title: "Lemon Chicken",
            cuisine: "Mediterranean",
            raw_ingredients: "200 g chicken\n1 lemon"
          },
          user
        )

      {:ok, soup} =
        Recipes.create_recipe(
          %{title: "Tomato Soup", raw_ingredients: "500 g tomatoes"},
          user
        )

      assert [%{id: chicken_id}] = Recipes.search_recipes("chicken")
      assert chicken_id == chicken.id

      assert [%{id: ^chicken_id}] = Recipes.search_recipes("mediterranean")

      assert [%{id: soup_id}] = Recipes.search_recipes("tomatoes")
      assert soup_id == soup.id

      assert Recipes.search_recipes("dragon fruit") == []
    end
  end

  describe "public catalog" do
    test "only public recipes are listed", %{user: user} do
      {:ok, _private} = Recipes.create_recipe(%{title: "Secret Soup"}, user)
      {:ok, public} = Recipes.create_recipe(%{title: "Public Soup", public: true}, user)

      assert Enum.map(Recipes.list_public_recipes(), & &1.id) == [public.id]
      assert length(Recipes.list_recipes()) == 2
    end

    test "cuisines are distinct and sorted", %{user: user} do
      Recipes.create_recipe(%{title: "A", cuisine: "Thai"}, user)
      Recipes.create_recipe(%{title: "B", cuisine: "Thai"}, user)
      Recipes.create_recipe(%{title: "C", cuisine: "Italian"}, user)

      assert Recipes.list_cuisines() == ["Italian", "Thai"]
    end
  end

  describe "deletion" do
    test "removes ingredient lines and links", %{user: user} do
      {:ok, parent} = Recipes.create_recipe(%{title: "Parent", raw_ingredients: "1 onion"}, user)
      {:ok, child} = Recipes.create_recipe(%{title: "Child", role: "component"}, user)

      Recipes.add_link(child, %{to_type: :recipe, to_id: parent.id, link_type: :component_of})

      assert {:ok, _} = Recipes.delete_recipe(parent)
      assert Recipes.get_recipe(parent.id) == nil
      assert Recipes.components(parent) == []
    end
  end
end

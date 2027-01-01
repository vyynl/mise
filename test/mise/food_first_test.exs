defmodule Mise.FoodFirstTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Cookbooks
  alias Mise.Dashboard
  alias Mise.Freezer
  alias Mise.Ingredients
  alias Mise.Ingredients.Ingredient
  alias Mise.Llm
  alias Mise.Llm.{Decider, Decisions}
  alias Mise.Measurement
  alias Mise.Planner
  alias Mise.Planner.Macros
  alias Mise.Planning
  alias Mise.Recipes
  alias Mise.Recipes.{Importer, IngredientParser, Recipe}
  alias Mise.Router.Handlers
  alias Mise.ShoppingList
  alias Mise.WeekPlans

  setup do
    seed_ingredients()
    user = user_fixture()
    %{user: user}
  end

  describe "import fixes and defaults" do
    test "decodes HTML entities in titles, ingredients and steps" do
      html = """
      <html><head><script type="application/ld+json">
      {"@type":"Recipe","name":"Mom&#39;s Chicken","recipeIngredient":["1 tbsp Mom&#39;s sauce"],
       "recipeInstructions":[{"@type":"HowToStep","text":"Add Mom&#39;s sauce &amp; stir."}]}
      </script></head><body></body></html>
      """

      assert {:ok, proposal} = Importer.parse(html)
      assert proposal.title == "Mom's Chicken"
      assert hd(proposal.ingredients).name =~ "Mom's"
      assert proposal.instructions =~ "Mom's sauce & stir."
    end

    test "accepts leading-dot decimals and cup shorthand" do
      assert assert {:ok, decimal} = Measurement.number(".5")
      assert Decimal.equal?(decimal, Decimal.new("0.5"))

      parsed = IngredientParser.parse(".5c sugar")
      assert Decimal.equal?(parsed.quantity, Decimal.new("0.5"))
      assert parsed.unit == "cup"
      assert parsed.name == "sugar"
    end

    test "import purchase defaults prefer count, then spice volume, then grams" do
      assert Ingredients.import_defaults("onion", IngredientParser.parse("1 onion"))[
               :default_unit
             ] == "each"

      assert Ingredients.import_defaults("sugar", IngredientParser.parse(".5c sugar"))[
               :default_unit
             ] == "g"

      assert Ingredients.import_defaults("oregano", IngredientParser.parse("1 tsp oregano"))[
               :default_unit
             ] == "tsp"

      assert Ingredients.import_defaults(
               "chicken breast",
               IngredientParser.parse("200 g chicken breast")
             )[:default_unit] == "g"
    end

    test "usda prefill keeps pending review source", %{user: user} do
      {:ok, stub} = Ingredients.find_or_create_stub("Mystery Lentils")

      Req.Test.stub(:usda_prefill, fn conn ->
        assert conn.request_path == "/fdc/v1/foods/search"

        Req.Test.json(conn, %{
          "foods" => [
            %{
              "fdcId" => 123,
              "description" => "Lentils raw",
              "foodNutrients" => [
                %{"nutrientName" => "Energy", "unitName" => "KCAL", "value" => 352},
                %{"nutrientName" => "Protein", "unitName" => "G", "value" => 25},
                %{
                  "nutrientName" => "Carbohydrate, by difference",
                  "unitName" => "G",
                  "value" => 60
                },
                %{"nutrientName" => "Total lipid (fat)", "unitName" => "G", "value" => 1}
              ]
            }
          ]
        })
      end)

      assert {:ok, updated} =
               Ingredients.prefill_from_usda(stub,
                 api_key: "test",
                 base_url: "https://api.nal.usda.gov",
                 req_options: [plug: {Req.Test, :usda_prefill}]
               )

      assert updated.source == :generic_pending_review
      assert updated.prefill_source == "usda"
      assert Decimal.equal?(updated.kcal, Decimal.new(352))
      assert updated.protein_g
      assert user.id
    end
  end

  describe "tags, meal review and unknown nutrition" do
    test "entrees default to dinner only and manual tag edits lock", %{user: user} do
      {:ok, recipe} =
        Recipes.create_recipe(%{title: "Roast Chicken", role: :entree, cuisine: "French"}, user)

      assert recipe.meal_dinner
      refute recipe.meal_lunch
      assert Recipe.manual_tag?(recipe, :cuisine)

      assert {:ok, updated} =
               Recipes.apply_auto_tags(recipe, %{cuisine: "Italian", main_protein: "chicken"})

      assert updated.cuisine == "French"
      assert updated.main_protein == "chicken"
    end

    test "old lunch defaults enter bulk review and resolve without silent removal", %{user: user} do
      {:ok, recipe} =
        Recipes.create_recipe(
          %{title: "Legacy Lunch", role: :entree, meal_lunch: true, meal_dinner: true},
          user
        )

      Repo.update_all(
        from(r in Recipe, where: r.id == ^recipe.id),
        set: [meal_tag_default_version: 1]
      )

      assert [%Recipe{id: id}] = Recipes.list_meal_tag_review()
      assert id == recipe.id
      assert {:ok, 1} = Recipes.resolve_meal_tag_review([id], :remove_lunch)
      assert Recipes.get_recipe(id).meal_lunch == false
      assert Recipes.list_meal_tag_review() == []
    end

    test "incomplete macros stay unknown rather than zero", %{user: user} do
      {:ok, ingredient} =
        Ingredients.create_ingredient(%{
          canonical_name: "Partial Oats",
          category: :misc,
          kcal: 100
        })

      assert {:partial, macros} = Ingredient.planner_macros(ingredient)
      assert Decimal.equal?(macros.kcal, Decimal.new(100))
      assert macros.protein_g == :unknown

      {:ok, recipe} =
        Recipes.create_recipe(
          %{title: "Unknown Oats", raw_ingredients: "100 g partial oats"},
          user
        )

      aliased = Recipes.core_ingredients(recipe) |> hd()
      assert aliased.ingredient.canonical_name == "Partial Oats"
    end
  end

  describe "planner ranges, multi-dish, components and oil" do
    test "goal ranges derive from strictness and explicit ranges win", %{user: user} do
      profile =
        profile_fixture(user, %{
          goals_opt_in: true,
          target_kcal: 2000,
          target_protein_g: 120,
          target_carbs_g: 200,
          target_fat_g: 60,
          strictness: :strict
        })

      assert {:ok, targets} = Planning.macro_targets(profile)
      assert Decimal.equal?(targets.kcal_min, Decimal.new(1900))
      assert Decimal.equal?(targets.kcal_max, Decimal.new(2100))

      assert {:ok, profile} =
               Planning.update_profile(profile, %{kcal_min: 1700, kcal_max: 2300})

      assert {:ok, targets} = Planning.macro_targets(profile)
      assert Decimal.equal?(targets.kcal_min, Decimal.new(1700))
      assert Decimal.equal?(targets.kcal_max, Decimal.new(2300))
    end

    test "multi-dish slots count every dish and require a main for lunch/dinner", %{user: user} do
      entree =
        recipe_fixture(
          user,
          %{title: "Main", role: :entree, meal_lunch: true, meal_dinner: true},
          ["100 g rice"]
        )

      side =
        recipe_fixture(user, %{title: "Side", role: :side, meal_lunch: true, meal_dinner: true}, [
          "100 g carrot"
        ])

      plan = week_plan_fixture()
      slot = slot_fixture(plan, user, %{slot_type: :dinner, cook_user_id: user.id})

      assert {:ok, _} =
               WeekPlans.set_slot_dishes(slot, [
                 %{recipe_id: entree.id, part: :main, batch_size: 1},
                 %{recipe_id: side.id, part: :side, batch_size: 1}
               ])

      dishes = WeekPlans.list_dishes(plan)[slot.id]
      assert Enum.map(dishes, & &1.recipe_id) == [entree.id, side.id]
      assert WeekPlans.readiness_blockers(plan) == []

      {:ok, side_only} =
        WeekPlans.set_slot_dishes(slot, [%{recipe_id: side.id, part: :side, batch_size: 1}])

      assert {:ok, _} =
               WeekPlans.set_slot_dishes(side_only, [
                 %{recipe_id: side.id, part: :side, batch_size: 1}
               ])

      assert Enum.any?(WeekPlans.readiness_blockers(plan), fn {_slot, reason} ->
               reason == :needs_main
             end)
    end

    test "component recipes add scaled ingredients once to shopping", %{user: user} do
      parent = recipe_fixture(user, %{title: "Plate", role: :entree, servings: 2}, ["200 g rice"])

      child =
        recipe_fixture(user, %{title: "Slaw Component", role: :component, servings: 1}, [
          "100 g onion"
        ])

      {:ok, _} =
        Recipes.add_link(child, %{to_type: :recipe, to_id: parent.id, link_type: :component_of})

      entries = Recipes.expanded_ingredients(parent)
      onion = Enum.find(entries, &(&1.line.ingredient.canonical_name == "onion"))
      assert onion
      assert Decimal.equal?(onion.factor, Decimal.new(2))
    end

    test "frying oil contributes only an absorbed fraction to eaten macros", %{user: user} do
      {:ok, _oil} =
        Ingredients.create_ingredient(%{
          canonical_name: "Frying Oil Test",
          category: :dry_goods,
          kcal: 884,
          protein_g: 0,
          carbs_g: 0,
          fat_g: 100,
          fiber_g: 0
        })

      {:ok, recipe} =
        Recipes.create_recipe(
          %{
            title: "Fried Thing",
            servings: 1,
            raw_ingredients: "100 g frying oil test (for frying)"
          },
          user
        )

      oil_line =
        Enum.find(
          Recipes.core_ingredients(recipe),
          &(&1.ingredient.canonical_name == "Frying Oil Test")
        )

      assert oil_line.usage == :frying_oil
      macros = Macros.for_recipe(recipe, Recipes.core_ingredients(recipe))
      assert is_number(macros.fat_g)
      assert macros.fat_g < 100
    end
  end

  describe "freezer portions and shopping" do
    test "approval deducts once, revocation returns future portions, and shopping skips freezer dish",
         %{user: user} do
      main =
        recipe_fixture(
          user,
          %{
            title: "Frozen Chili",
            role: :entree,
            servings: 1,
            meal_lunch: true,
            meal_dinner: true
          },
          ["100 g onion"]
        )

      _side_ingredient =
        ingredient_fixture(%{canonical_name: "freezer side rice", is_perishable: false})

      side =
        recipe_fixture(
          user,
          %{title: "Fresh Slaw", role: :side, servings: 1, meal_lunch: true, meal_dinner: true},
          ["100 g freezer side rice"]
        )

      {:ok, batch} =
        Freezer.create_batch(
          %{recipe_id: main.id, name: main.title, portions: 2, cooked_on: Date.utc_today()},
          user
        )

      future = Date.add(Date.utc_today(), 2)
      plan = week_plan_fixture(%{week_start_date: Mise.Week.start(future)})
      slot = slot_fixture(plan, user, %{date: future, slot_type: :dinner, cook_user_id: user.id})

      assert {:ok, _slot} =
               WeekPlans.set_slot_dishes(slot, [
                 %{recipe_id: main.id, source: :freezer, freezer_batch_id: batch.id, part: :main},
                 %{recipe_id: side.id, source: :cooked, part: :side, batch_size: 1}
               ])

      assert {:ok, _} = Planner.approve(plan, user)
      assert Freezer.get_batch(batch.id).portions_remaining == 1

      # Shopping skip freezer main, keep fresh side.
      assert {:ok, _stats} = ShoppingList.sync_for_plan(plan)
      names = ShoppingList.list_items() |> Enum.map(& &1.name)
      assert Enum.any?(names, &(&1 =~ "freezer side rice"))
      refute Enum.any?(names, &(&1 =~ "onion"))

      # Revoking returns the future portion; re-approving deducts once again.
      assert {:ok, _} = Planner.unapprove(plan, user)
      assert Freezer.get_batch(batch.id).portions_remaining == 2
      assert {:ok, _} = Planner.approve(plan, user)
      assert Freezer.get_batch(batch.id).portions_remaining == 1
    end

    test "freezer suggestion subtracts eaten portions" do
      assert Freezer.suggest_remaining(4, batch_size: 1, eaters: 1) == 3
      assert Freezer.suggest_remaining(2, eaters: 2) == 0
    end
  end

  describe "decider adapter and features" do
    test "decision model defaults are inactive without a key and use DECISION_MODEL_* config" do
      previous = Application.get_env(:mise, :decider, [])
      on_exit(fn -> Application.put_env(:mise, :decider, previous) end)

      Application.put_env(
        :mise,
        :decider,
        Keyword.merge(previous,
          adapter: Mise.Llm.Decisions,
          api_key: nil,
          base_url: "https://openrouter.ai/api/v1"
        )
      )

      refute Llm.decider_available?()
      assert Llm.connection_for("router.classify") == :llm
    end

    test "openrouter decisions adapter posts model/state/questions and parses answers" do
      previous = Application.get_env(:mise, :decider, [])
      on_exit(fn -> Application.put_env(:mise, :decider, previous) end)

      Application.put_env(
        :mise,
        :decider,
        Keyword.merge(previous,
          api_key: "test-key",
          base_url: "https://openrouter.ai/api/v1",
          model: "perplexity/pplx-decider-flash-v1.3",
          req_options: [plug: {Req.Test, :decider}]
        )
      )

      Req.Test.stub(:decider, fn conn ->
        assert conn.request_path == "/api/v1/decisions"

        Req.Test.json(conn, %{
          "model" => "perplexity/pplx-decider-flash-v1.3",
          "answers" => %{
            "intent" => %{"type" => "choice", "choice" => "qa.general", "confidence" => 0.91},
            "entities_json" => %{"type" => "extract_text", "value" => "{}"}
          },
          "usage" => %{"input_tokens" => 50, "output_tokens" => 0}
        })
      end)

      request = %Llm.Request{
        intent: "router.classify",
        user: "User message: how do I crisp potatoes?",
        model: "perplexity/pplx-decider-flash-v1.3",
        connection: :decider,
        decider:
          Decider.build(
            "router.classify",
            %{show_nutrition: false, input: "how do I crisp potatoes?"},
            %Llm.Request{user: "how do I crisp potatoes?"}
          )
      }

      assert {:ok, response} = Decisions.complete(request)
      decoded = Jason.decode!(response.content)
      assert decoded["intent"] == "qa.general"
      assert_in_delta decoded["confidence"], 0.91, 0.001
      assert response.tokens_in == 50
    end

    test "perplexity decider request uses typed questions and returns validated payload" do
      request =
        Llm.build_request("recipe.tag", %{
          show_nutrition: false,
          input: "Lemon chicken\n500 g chicken\n1 lemon"
        })

      assert {:ok, request} = request
      assert request.connection == :decider
      assert request.decider.questions["main_protein"]["type"] == "choice"
      assert request.decider.questions["skill_level"]["type"] == "score"

      body = %{
        "model" => "perplexity/pplx-decider-flash-v1.3",
        "answers" => %{
          "cuisine" => %{"type" => "extract_text", "value" => "Mediterranean"},
          "main_protein" => %{"type" => "choice", "choice" => "chicken", "confidence" => 0.95},
          "skill_level" => %{"type" => "score", "score" => 2.0, "confidence" => 0.9},
          "meal_breakfast" => %{"type" => "noul", "noul" => 0.05},
          "meal_lunch" => %{"type" => "noul", "noul" => 0.4},
          "meal_dinner" => %{"type" => "noul", "noul" => 0.95},
          "meal_snacks" => %{"type" => "noul", "noul" => 0.1}
        },
        "usage" => %{"input_tokens" => 100, "output_tokens" => 10}
      }

      assert {:ok, json} = Decider.decode_payload("recipe.tag", body)
      assert Jason.decode!(json)["meal_dinner"] == true
      assert Jason.decode!(json)["main_protein"] == "chicken"
    end

    test "open-ended chat request finds quick different recipes", %{user: user} do
      quick =
        recipe_fixture(
          user,
          %{
            title: "Quick Pasta",
            role: :entree,
            meal_dinner: true,
            prep_minutes: 5,
            cook_minutes: 10
          },
          [
            "100 g rice"
          ]
        )

      _slow =
        recipe_fixture(
          user,
          %{
            title: "Long Stew",
            role: :entree,
            meal_dinner: true,
            prep_minutes: 30,
            cook_minutes: 120
          },
          [
            "100 g rice"
          ]
        )

      ctx = %{
        actor: user,
        show_nutrition: false,
        handlers: Handlers.map(),
        state: %{}
      }

      assert {:commit, %Mise.Router.Action{result: result}} =
               Mise.Router.handle("something different that won't take too long", ctx)

      assert result.kind == :recipe_matches
      assert Enum.any?(result.data.recipes, &(&1.id == quick.id))
    end

    test "discover weekly rotates recipes and auto cookbook filters tags", %{user: user} do
      chicken =
        recipe_fixture(
          user,
          %{
            title: "Chicken Dinner",
            role: :entree,
            cuisine: "Thai",
            main_protein: "chicken",
            skill_level: 2,
            meal_dinner: true,
            public: true
          },
          ["100 g rice"]
        )

      recipe_fixture(
        user,
        %{title: "Beef Dinner", role: :entree, main_protein: "beef", meal_dinner: true},
        ["100 g rice"]
      )

      assert %{discover_weekly: weekly} = Dashboard.summary(user)
      assert Enum.any?(weekly, &(&1.id == chicken.id))

      assert {:ok, cookbook} =
               Cookbooks.create_auto_cookbook(
                 %{
                   title: "Chicken",
                   public: true,
                   auto_tags: %{main_protein: "chicken", role: "entree"}
                 },
                 user
               )

      assert [%{id: id}] = Cookbooks.contents(cookbook).unassigned
      assert id == chicken.id
    end
  end
end

defmodule Mise.Router.HandlersTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Llm.Fixture
  alias Mise.Planner
  alias Mise.Recipes.Recipe
  alias Mise.Repo
  alias Mise.Router
  alias Mise.Router.{Action, Handlers, Validator}
  alias Mise.Router.Handlers.Result
  alias Mise.ShoppingList
  alias Mise.ShoppingList.Item
  alias Mise.Week
  alias Mise.WeekPlans

  setup do
    Fixture.reset()
    previous = Application.get_env(:mise, :llm_fixture, %{})

    on_exit(fn ->
      Application.put_env(:mise, :llm_fixture, previous)
      Fixture.reset()
    end)

    Application.put_env(:mise, :llm_fixture, %{})
    :ok
  end

  describe "shopping" do
    test "adds an item through the router and returns a typed result" do
      user = user_fixture()

      assert {:commit, %Action{intent: "shopping.add", result: %Result{} = result}} =
               Router.handle("add 2 kg onions", context(user))

      assert result.kind == :shopping_added
      assert result.data.name == "onions"
      assert result.data.unit == "kg"

      item = Repo.get_by(Item, name: "onions")
      assert item.source == :manual
      assert Decimal.equal?(item.quantity, Decimal.new("2"))
    end

    test "checks an unchecked item and never unchecks a bought one" do
      user = user_fixture()
      {:ok, item} = ShoppingList.add_item(%{name: "milk"}, user)

      assert {:commit, %Action{result: result}} = Router.handle("check off milk", context(user))
      assert result.kind == :shopping_checked
      assert result.data.status == :checked
      assert ShoppingList.get_item(item.id).checked
      assert ShoppingList.get_item(item.id).checked_by_id == user.id

      assert {:commit, %Action{result: result}} = Router.handle("check off milk", context(user))
      assert result.data.status == :already_checked
      assert ShoppingList.get_item(item.id).checked
    end

    test "removes a manual item but refuses a plan-generated row" do
      user = user_fixture()
      {:ok, item} = ShoppingList.add_item(%{name: "milk"}, user)

      assert {:commit, %Action{result: result}} = Router.handle("remove milk", context(user))
      assert result.kind == :shopping_removed
      assert ShoppingList.get_item(item.id) == nil

      {user, plan} = approved_week("Onion")
      plan_item = plan |> ShoppingList.plan_items() |> List.first()

      assert {:clarify, :plan_generated_item} =
               Router.handle("remove #{plan_item.name}", context(user))

      assert ShoppingList.get_item(plan_item.id)
      assert WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end

    test "moves a manual item between catalog categories only" do
      user = user_fixture()
      {:ok, item} = ShoppingList.add_item(%{name: "milk"}, user)

      assert {:commit, %Action{result: result}} =
               Router.handle("move milk to cold", context(user))

      assert result.kind == :shopping_moved
      assert ShoppingList.get_item(item.id).category == :cold

      assert {:clarify, :unknown_category} =
               Router.handle("move milk to dairy", context(user))
    end

    test "a plan-generated row cannot be re-categorised" do
      {user, _plan} = approved_week("Onion")
      plan_item = ShoppingList.list_items() |> List.first()

      assert {:clarify, :plan_generated_item} =
               Router.handle("move #{plan_item.name} to spices", context(user))
    end

    test "an unknown item clarifies instead of guessing" do
      user = user_fixture()
      assert {:clarify, :item_not_found} = Router.handle("check off milk", context(user))
    end

    test "neutralises a nutrition-shaped item name for a hidden viewer" do
      hidden = user_fixture(%{show_nutrition: false})

      assert {:commit, %Action{result: %Result{data: data}}} =
               Router.handle("add protein target bars", context(hidden))

      assert data.name == "item"

      visible = user_fixture(%{show_nutrition: true})

      assert {:commit, %Action{result: %Result{data: data}}} =
               Router.handle("add protein target bars", context(visible))

      assert data.name == "protein target bars"
    end

    test "two items with the same name clarify instead of picking one" do
      user = user_fixture()
      {:ok, _first} = ShoppingList.add_item(%{name: "milk"}, user)
      {:ok, second} = ShoppingList.add_item(%{name: "milk"}, user)

      assert {:clarify, {:ambiguous_item, 2}} = Router.handle("check off milk", context(user))
      refute ShoppingList.get_item(second.id).checked
    end
  end

  describe "plan.propose" do
    test "returns a proposal without writing slots or approving" do
      {user, plan} = planned_week(%{servings: 1}, ["1 each onion"])

      assert {:commit, %Action{intent: "plan.propose", result: %Result{} = result}} =
               Router.handle("plan next week", context(user))

      assert result.kind == :plan_proposal
      assert %Planner.Proposal{} = result.value
      assert result.data.week_plan_id == plan.id
      assert result.data.meals != []

      slot = plan |> WeekPlans.list_slots() |> List.first()
      assert is_nil(slot.recipe_id)
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end

    test "a confirmation applies the held proposal but still does not approve" do
      {user, plan} = planned_week(%{servings: 1}, ["1 each onion"])

      assert {:commit, %Action{result: %Result{value: proposal}}} =
               Router.handle("plan next week", context(user))

      ctx =
        context(user, %{
          state: %{
            last_intent: "plan.propose",
            proposal_pending: true,
            week_start: plan.week_start_date,
            week_plan_id: plan.id
          },
          pending_proposal: proposal
        })

      assert {:commit, %Action{intent: "plan.propose", result: %Result{} = applied}} =
               Router.handle("yes", ctx)

      assert applied.kind == :plan_applied
      assert applied.data.week_plan_id == plan.id

      slot = plan |> WeekPlans.list_slots() |> List.first()
      assert slot.recipe_id

      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end

    test "a confirmation without a held proposal clarifies instead of applying" do
      user = user_fixture()

      ctx =
        context(user, %{
          state: %{last_intent: "plan.propose", proposal_pending: true, week_start: next_monday()}
        })

      assert {:clarify, :no_pending_proposal} = Router.handle("yes", ctx)
    end

    test "a model-classified apply flag clarifies instead of writing" do
      {user, _plan} = planned_week(%{servings: 1}, ["1 each onion"])

      action =
        action("plan.propose", %{week_start: next_monday(), apply: true})
        |> Map.put(:source, :llm)

      assert {:clarify, :apply_needs_confirmation} = Handlers.commit(action, context(user))
    end

    test "applying a proposal whose plan disappeared clarifies" do
      {user, plan} = planned_week(%{servings: 1}, ["1 each onion"])

      assert {:commit, %Action{result: %Result{value: proposal}}} =
               Router.handle("plan next week", context(user))

      {:ok, _deleted} = WeekPlans.delete_week_plan(plan)

      assert {:clarify, :week_plan_not_found} = Handlers.apply_proposal(proposal, user)
    end
  end

  describe "plan.approve" do
    test "is gated by the waste audit and unlocks only after an explicit accept" do
      {user, plan} = planned_week(%{servings: 1}, ["75 g onion"])

      assert {:commit, %Action{result: %Result{value: proposal}}} =
               Router.handle("plan next week", context(user))

      assert {:ok, %Result{kind: :plan_applied}} = Handlers.apply_proposal(proposal, user)

      assert {:clarify, {:approval_blocked, rows}} =
               Router.handle("approve the plan", context(user, %{state: state(plan)}))

      assert Enum.any?(rows, &(&1.kind == :waste))
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))

      assert {:commit, %Action{result: %Result{} = resolved}} =
               Router.handle("accept the waste", context(user, %{state: state(plan)}))

      assert resolved.kind == :waste_resolved
      assert resolved.data.accepted == 1

      assert {:commit, %Action{result: %Result{} = approved}} =
               Router.handle("approve the plan", context(user, %{state: state(plan)}))

      assert approved.kind == :plan_approved
      assert approved.data.shopping.status == :ok
      assert WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
      assert ShoppingList.plan_items(plan) != []
    end

    test "an ambiguous blanket accept shows the panel instead of accepting rows unseen" do
      {user, plan} = planned_week(%{servings: 1}, ["75 g onion", "75 g cabbage"])

      assert {:commit, %Action{result: %Result{value: proposal}}} =
               Router.handle("plan next week", context(user))

      assert {:ok, %Result{kind: :plan_applied}} = Handlers.apply_proposal(proposal, user)

      assert {:clarify, {:ambiguous_waste, rows}} =
               Router.handle("accept the waste", context(user, %{state: state(plan)}))

      assert length(rows) > 1
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end

    test "a missing plan clarifies" do
      user = user_fixture()

      assert {:clarify, :week_plan_not_found} =
               Router.handle(
                 "approve the plan",
                 context(user, %{state: %{week_plan_id: 999_999}})
               )
    end

    test "readiness-only blockers surface as rows" do
      seed_ingredients()
      user = user_fixture()
      profile_fixture(user)
      plan = week_plan_fixture()
      recipe = recipe_fixture(user, %{servings: 1, title: "Plain rice"}, [])

      # A recipe but no cook: the waste audit is clean, readiness is not.
      slot_fixture(plan, user, %{
        date: plan.week_start_date,
        slot_type: :dinner,
        source: :planned,
        batch_size: 1,
        recipe_id: recipe.id
      })

      assert {:clarify, {:approval_blocked, rows}} =
               Router.handle("approve the plan", context(user, %{state: state(plan)}))

      assert Enum.any?(rows, &(&1.kind == :readiness))
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end
  end

  describe "plan.edit_slot" do
    test "an unrelated member is refused" do
      {_owner, slot, _plan} = slot_week()
      other = user_fixture()

      assert {:error, :forbidden} = edit_slot(slot, %{"batch_size" => 2}, other)
    end

    test "an admin edit clears approval and reconciles the shopping list" do
      {owner, slot, plan} = slot_week()
      admin = admin_fixture()

      assert {:ok, _approved} = Planner.approve(plan, owner)
      assert WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))

      assert {:ok, %Result{} = result} = edit_slot(slot, %{"batch_size" => 2}, admin)
      assert result.kind == :slot_updated
      assert result.data.approval_cleared
      assert result.data.shopping.status == :ok

      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
      assert WeekPlans.get_slot(slot.id).batch_size == 2
    end

    test "an unknown slot clarifies" do
      user = user_fixture()

      assert {:clarify, :slot_not_found} =
               Handlers.commit(
                 action("plan.edit_slot", %{slot_id: 999_999, changes: %{}}),
                 context(user)
               )
    end

    test "reports that no approval was cleared when the plan was a draft" do
      {_owner, slot, _plan} = slot_week()
      admin = admin_fixture()

      assert {:ok, %Result{data: data}} = edit_slot(slot, %{"batch_size" => 2}, admin)
      refute data.approval_cleared
    end
  end

  describe "availability" do
    test "adds this week's slots without touching the profile defaults" do
      user = user_fixture()
      plan = week_plan_fixture(%{week_start_date: Week.start(Date.utc_today())})

      assert {:commit, %Action{intent: "availability.set", result: %Result{} = result}} =
               Router.handle("I'm cooking dinner Tue/Thu", context(user))

      assert result.kind == :availability_set
      assert result.data.added == 2

      slots = WeekPlans.list_slots(plan)

      assert Enum.map(slots, &{Date.to_iso8601(&1.date), &1.slot_type, &1.user_id}) |> Enum.sort() ==
               [
                 {Date.to_iso8601(Week.date_for(plan.week_start_date, "tue")), :dinner, user.id},
                 {Date.to_iso8601(Week.date_for(plan.week_start_date, "thu")), :dinner, user.id}
               ]

      assert Mise.Planning.get_profile_by_user(user.id) == nil
    end

    test "skips this week's matching slot and clears approval" do
      user = user_fixture()
      plan = week_plan_fixture(%{week_start_date: Week.start(Date.utc_today())})

      slot =
        slot_fixture(plan, user, %{
          date: Week.date_for(plan.week_start_date, "fri"),
          slot_type: :breakfast
        })

      assert {:commit, %Action{result: %Result{} = result}} =
               Router.handle("skip breakfast Friday", context(user))

      assert result.kind == :availability_overridden
      assert result.data.changed == 1
      assert WeekPlans.get_slot(slot.id).source == :skip
    end

    test "skips only the actor's own matching slots" do
      user = user_fixture()
      other = user_fixture()
      plan = week_plan_fixture(%{week_start_date: Week.start(Date.utc_today())})
      date = Week.date_for(plan.week_start_date, "fri")

      mine = slot_fixture(plan, user, %{date: date, slot_type: :breakfast})
      theirs = slot_fixture(plan, other, %{date: date, slot_type: :breakfast})

      assert {:commit, %Action{result: %Result{data: %{changed: 1}}}} =
               Router.handle("skip breakfast Friday", context(user))

      assert WeekPlans.get_slot(mine.id).source == :skip
      assert WeekPlans.get_slot(theirs.id).source == :planned
    end

    test "a missing slot clarifies instead of creating a skip row" do
      user = user_fixture()
      plan = week_plan_fixture(%{week_start_date: Week.start(Date.utc_today())})
      slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})

      assert {:clarify, :no_matching_slots} =
               Router.handle("skip breakfast Friday", context(user))

      assert length(WeekPlans.list_slots(plan)) == 1
    end

    test "a deleted week plan clarifies and writes nothing" do
      user = user_fixture()
      plan = week_plan_fixture(%{week_start_date: Week.start(Date.utc_today())})
      {:ok, _deleted} = WeekPlans.delete_week_plan(plan)

      assert {:clarify, :week_plan_not_found} =
               Router.handle("I'm cooking dinner Tuesday", context(user))
    end

    test "an unknown day or meal is rejected by the validator" do
      user = user_fixture()
      _plan = week_plan_fixture(%{week_start_date: Week.start(Date.utc_today())})

      assert {:clarify, {:invalid_action, errors}} =
               Router.handle("skip breakfast Funday", context(user))

      assert Map.has_key?(errors, :days)
    end
  end

  describe "recipe import" do
    test "a valid URL returns an import link and fetches nothing" do
      user = user_fixture()

      assert {:commit, %Action{result: %Result{} = result}} =
               Router.handle("import https://example.com/curry", context(user))

      assert result.kind == :import_url_ready
      assert result.data.url == "https://example.com/curry"
      assert Repo.all(Recipe) == []
    end

    test "a private URL clarifies instead of linking to an internal host" do
      user = user_fixture()

      assert {:clarify, {:recipe_url_rejected, :private_host}} =
               Router.handle("import http://127.0.0.1/recipe", context(user))
    end

    test "a photo request points at the import page with no upload required" do
      user = user_fixture()

      assert {:commit, %Action{result: %Result{kind: :import_photo_ready}}} =
               Router.handle("import a photo of a cookbook page", context(user))
    end
  end

  describe "recipe.discover" do
    test "web discovery returns validated links and writes nothing" do
      user = user_fixture()

      Application.put_env(:mise, :llm_fixture, %{
        "recipe.web_discover" => %{
          "candidates" => [
            %{
              "url" => "https://example.com/curry",
              "title" => "Weeknight Curry",
              "why" => "quick and warming"
            },
            %{
              "url" => "javascript:alert(1)",
              "title" => "Bad link",
              "why" => "not a real page"
            },
            %{
              "url" => "http://127.0.0.1/recipe",
              "title" => "Private page",
              "why" => "loopback"
            }
          ],
          "confidence" => 0.9
        }
      })

      before = Repo.aggregate(Recipe, :count, :id)

      assert {:commit, %Action{result: %Result{} = result}} =
               Router.handle("find me a curry recipe online", context(user))

      assert result.kind == :web_recipe_matches

      assert [%{url: "https://example.com/curry", title: "Weeknight Curry"}] =
               result.data.candidates

      assert Repo.aggregate(Recipe, :count, :id) == before
    end

    test "a missing model clarifies without writing" do
      user = user_fixture()

      Application.put_env(:mise, :llm_fixture, %{
        "recipe.web_discover" => {:error, :offline}
      })

      assert {:clarify, :web_discovery_unavailable} =
               Router.handle("find me a curry recipe online", context(user))

      assert Repo.all(Recipe) == []
    end

    test "local discovery prefers higher-rated recipes" do
      user = user_fixture()
      plain = recipe_fixture(user, %{title: "Chicken plain"}, ["200 g chicken"])
      favorite = recipe_fixture(user, %{title: "Chicken favorite"}, ["200 g chicken"])

      {:ok, _} =
        Mise.Recipes.rate_recipe(favorite, user, %{
          "rating" => "5",
          "comment" => "Perfect weeknight dinner."
        })

      assert {:commit, %Action{result: %Result{kind: :recipe_matches, data: data}}} =
               Router.handle("find me a chicken recipe", context(user))

      assert Enum.map(data.recipes, & &1.id) == [favorite.id, plain.id]
      assert %{rating_average: 5.0, rating_count: 1} = hd(data.recipes)
    end
  end

  describe "recipe.adapt" do
    test "scales ingredient amounts and writes nothing" do
      user = user_fixture()

      recipe =
        recipe_fixture(user, %{title: "Onion Soup", servings: 2}, [
          "400 g onion",
          "2 each garlic"
        ])

      before = Repo.aggregate(Mise.Recipes.RecipeIngredient, :count, :id)

      assert {:commit, %Action{result: %Result{} = result}} =
               Router.handle("scale the onion soup to 4 servings", context(user))

      assert result.kind == :recipe_adapted
      assert result.data.recipe_id == recipe.id
      assert result.data.base_servings == 2
      assert result.data.target_servings == 4

      rows = Map.new(result.data.rows, &{&1.name, &1})
      assert rows["onion"].quantity == "800"
      assert rows["onion"].unit == "g"
      assert rows["garlic"].quantity == "4"

      assert Repo.aggregate(Mise.Recipes.RecipeIngredient, :count, :id) == before
      assert Repo.get!(Mise.Recipes.Recipe, recipe.id).servings == 2
    end

    test "an ambiguous recipe name clarifies instead of guessing" do
      user = user_fixture()
      recipe_fixture(user, %{title: "Onion Soup", servings: 2}, ["200 g onion"])
      recipe_fixture(user, %{title: "Tomato Soup", servings: 2}, ["200 g tomato"])

      assert {:clarify, {:ambiguous_recipe, titles}} =
               Router.handle("scale soup to 4 servings", context(user))

      assert Enum.sort(titles) == ["Onion Soup", "Tomato Soup"]
    end

    test "an unknown recipe clarifies" do
      user = user_fixture()
      recipe_fixture(user, %{title: "Onion Soup", servings: 2}, ["200 g onion"])

      assert {:clarify, :no_recipe_matches} =
               Router.handle("scale dragon fruit stew to 4 servings", context(user))
    end
  end

  describe "recipe edits" do
    test "renames a recipe through a typed card" do
      user = user_fixture()
      recipe = recipe_fixture(user, %{title: "Onion Soup"}, ["200 g onion"])

      assert {:commit, %Action{result: %Result{} = result}} =
               Router.handle("rename onion soup to Onion Stew", context(user))

      assert result.kind == :recipe_updated
      assert result.data.fields == ["title"]
      assert Mise.Recipes.get_recipe(recipe.id).title == "Onion Stew"
    end

    test "changes servings" do
      user = user_fixture()
      recipe = recipe_fixture(user, %{title: "Onion Soup", servings: 2}, ["200 g onion"])

      assert {:commit, %Action{result: %Result{kind: :recipe_updated}}} =
               Router.handle("change onion soup servings to 6", context(user))

      assert Mise.Recipes.get_recipe(recipe.id).servings == 6
    end

    test "pairs two recipes" do
      user = user_fixture()
      soup = recipe_fixture(user, %{title: "Onion Soup"}, ["200 g onion"])
      bread = recipe_fixture(user, %{title: "Garlic Bread"}, ["1 each garlic"])

      assert {:commit, %Action{result: %Result{kind: :recipe_paired}}} =
               Router.handle("pair onion soup with garlic bread", context(user))

      assert [%{target: %{id: bread_id}}] = Mise.Recipes.recommendations(soup)
      assert bread_id == bread.id
    end

    test "splits a recipe into component recipes" do
      user = user_fixture()
      parent = recipe_fixture(user, %{title: "Lasagna", servings: 4}, ["200 g pasta"])

      assert {:commit, %Action{result: %Result{kind: :recipe_split, data: data}}} =
               Router.handle("split lasagna into pasta and sauce", context(user))

      assert data.components == ["pasta", "sauce"]

      components = Mise.Recipes.components(parent)
      assert Enum.map(components, & &1.recipe.title) == ["pasta", "sauce"]
      assert Enum.all?(components, &(&1.recipe.role == :component))
      assert Enum.all?(components, &(&1.recipe.servings == 4))
    end

    test "an ambiguous source name clarifies" do
      user = user_fixture()
      recipe_fixture(user, %{title: "Onion Soup"}, ["200 g onion"])
      recipe_fixture(user, %{title: "Tomato Soup"}, ["200 g tomato"])

      assert {:clarify, {:ambiguous_recipe, titles}} =
               Router.handle("rename soup to soup deluxe", context(user))

      assert Enum.sort(titles) == ["Onion Soup", "Tomato Soup"]
    end
  end

  describe "profile.prefs_capture" do
    test "drafts a statement and writes nothing until approval" do
      user = user_fixture()

      Application.put_env(:mise, :llm_fixture, %{
        "profile.prefs_draft" => %{
          "body" => "I like quick vegetarian dinners.",
          "confidence" => 0.9
        }
      })

      assert {:commit, %Action{result: %Result{} = result}} =
               Router.handle("set my dinner preferences to quick vegetarian", context(user))

      assert result.kind == :preference_draft
      assert result.data.body == "I like quick vegetarian dinners."

      profile = Mise.Planning.get_profile_by_user(user.id)
      assert Mise.Planning.current_statement(profile) == nil

      assert {:ok, _statement} = Handlers.approve_preference(result.data.body, user)

      profile = Mise.Planning.get_profile_by_user(user.id)
      assert Mise.Planning.current_statement(profile).body == "I like quick vegetarian dinners."
    end

    test "falls back to the structured statement when the model is unavailable" do
      user = user_fixture()

      assert {:commit, %Action{result: %Result{data: %{body: body}}}} =
               Router.handle("set my dinner style", context(user))

      assert body =~ "I'm comfortable cooking"
      assert Mise.Planning.current_statement(Mise.Planning.get_profile_by_user(user.id)) == nil
    end

    test "uses the user's text when a model-classified capture omits the message" do
      user = user_fixture()

      Application.put_env(:mise, :llm_fixture, %{
        "router.classify" => %{
          "intent" => "profile.prefs_capture",
          "confidence" => 0.9,
          "entities" => %{}
        },
        "profile.prefs_draft" => %{
          "body" => "I like quick vegetarian dinners.",
          "confidence" => 0.9
        }
      })

      assert {:commit, %Action{intent: "profile.prefs_capture", result: %Result{} = result}} =
               Router.handle("I like quick vegetarian dinners", context(user))

      assert result.kind == :preference_draft
      assert result.data.body == "I like quick vegetarian dinners."
      assert Mise.Planning.current_statement(Mise.Planning.get_profile_by_user(user.id)) == nil
    end
  end

  describe "profile.goals_set" do
    test "sets a goal when the profile already has body metrics" do
      user = user_fixture(%{show_nutrition: true})

      profile_fixture(user, %{
        sex: :female,
        age: 35,
        height_cm: 170,
        weight_kg: 65
      })

      assert {:commit, %Action{result: %Result{} = result}} =
               Router.handle("my goal is to lose fat", context(user))

      assert result.kind == :profile_goals_set
      assert result.data.goal == "cut"

      profile = Mise.Planning.get_profile_by_user(user.id)
      assert profile.goals_opt_in
      assert profile.goal == :cut
    end

    test "sets a goal when the profile already has manual targets" do
      user = user_fixture(%{show_nutrition: true})

      profile_fixture(user, %{
        target_kcal: 2_100,
        target_protein_g: 130,
        target_carbs_g: 220,
        target_fat_g: 70
      })

      assert {:commit, %Action{result: %Result{} = result}} =
               Router.handle("my goal is to lose fat", context(user))

      assert result.kind == :profile_goals_set

      profile = Mise.Planning.get_profile_by_user(user.id)
      assert profile.goals_opt_in
      assert profile.goal == :cut
    end

    test "clarifies when the profile lacks metrics and targets" do
      user = user_fixture(%{show_nutrition: true})

      assert {:clarify, :goal_profile_incomplete} =
               Router.handle("my goal is to lose fat", context(user))

      profile = Mise.Planning.get_profile_by_user(user.id)
      refute profile.goals_opt_in
      assert is_nil(profile.goal)
    end
  end

  describe "authorization and the empty-handler guarantee" do
    test "a deleted actor never writes" do
      user = user_fixture()
      Repo.delete!(user)

      assert {:reject, :forbidden} = Router.handle("add milk", context(user))
      assert Repo.all(Item) == []
    end

    test "an intent without a handler still clarifies" do
      user = user_fixture(%{show_nutrition: true})

      assert {:clarify, :handler_unavailable} =
               Router.handle("my goal is to lose fat", context(user, %{handlers: %{}}))
    end
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp context(user, extra \\ %{}) do
    Map.merge(
      %{actor: user, show_nutrition: user.show_nutrition, handlers: Handlers.map()},
      extra
    )
  end

  defp state(plan) do
    %{last_intent: "plan.approve", week_plan_id: plan.id, week_start: plan.week_start_date}
  end

  defp next_monday, do: week_start_fixture(1)

  defp planned_week(recipe_attrs, lines) do
    {user, plan, _recipe} = week_with_recipe(recipe_attrs, lines)

    slot_fixture(plan, user, %{
      date: plan.week_start_date,
      slot_type: :dinner,
      source: :planned,
      batch_size: 1
    })

    {user, plan}
  end

  defp week_with_recipe(recipe_attrs, lines) do
    seed_ingredients()
    user = user_fixture()
    profile_fixture(user)
    plan = week_plan_fixture()
    recipe = recipe_fixture(user, Map.merge(%{title: "Onion"}, Map.new(recipe_attrs)), lines)

    {user, plan, recipe}
  end

  # A cooked, complete week with no perishable lines: approvable without waste.
  defp slot_week do
    seed_ingredients()
    user = user_fixture()
    profile_fixture(user)
    plan = week_plan_fixture()
    recipe = recipe_fixture(user, %{servings: 1, title: "Plain rice"}, [])

    slot =
      slot_fixture(plan, user, %{
        date: plan.week_start_date,
        slot_type: :dinner,
        source: :planned,
        batch_size: 1,
        recipe_id: recipe.id,
        cook_user_id: user.id
      })

    {user, slot, plan}
  end

  # An approved week whose shopping list carries one plan-generated row.
  defp approved_week(name) do
    seed_ingredients()
    user = user_fixture()
    profile_fixture(user)
    plan = week_plan_fixture()
    recipe = recipe_fixture(user, %{servings: 1, title: "Plain #{name}"}, ["1 each #{name}"])

    slot_fixture(plan, user, %{
      date: plan.week_start_date,
      slot_type: :dinner,
      source: :planned,
      batch_size: 1,
      recipe_id: recipe.id,
      cook_user_id: user.id
    })

    {:ok, approved} = Planner.approve(plan, user)
    {:ok, _stats} = ShoppingList.sync_for_plan(approved)

    {user, approved}
  end

  defp edit_slot(slot, changes, actor) do
    {:ok, payload} =
      Validator.validate("plan.edit_slot", %{slot_id: slot.id, changes: changes})

    Handlers.commit(action("plan.edit_slot", payload), context(actor))
  end

  defp action(intent, payload) do
    %Action{
      intent: intent,
      payload: payload,
      confidence: 0.95,
      source: :rule,
      trace_id: "test-trace"
    }
  end
end

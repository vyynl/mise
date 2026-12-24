defmodule MiseWeb.ChatLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Llm.Fixture
  alias Mise.Planning
  alias Mise.Repo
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

  describe "authentication" do
    test "an anonymous visitor is redirected to sign-in", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/chat")
    end

    test "an actor deleted mid-session cannot write", %{conn: conn} do
      user = user_fixture()
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      Repo.delete!(user)

      html = send_message(view, "add milk")
      assert html =~ "Sign in to continue."
      assert Repo.all(Item) == []
    end
  end

  describe "shopping turns" do
    test "adds and checks an item, showing a typed card for each change", %{conn: conn} do
      user = user_fixture()
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "add 2 kg onions")
      assert html =~ "Added 2 kg onions to the shopping list."

      assert :binary.match(html, "add 2 kg onions") <
               :binary.match(html, "Added 2 kg onions to the shopping list.")

      item = Repo.get_by(Item, name: "onions")
      assert item.source == :manual
      assert Decimal.equal?(item.quantity, Decimal.new("2"))

      html = send_message(view, "check off onions")
      assert html =~ "Marked onions as bought."
      assert ShoppingList.get_item(item.id).checked

      html = send_message(view, "remove onions")
      assert html =~ "Removed onions from the shopping list."
      assert ShoppingList.get_item(item.id) == nil
    end

    test "an unknown item clarifies and changes nothing", %{conn: conn} do
      user = user_fixture()
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "check off milk")
      assert html =~ "couldn&#39;t find that item" or html =~ "couldn't find that item"
      assert Repo.all(Item) == []
    end
  end

  describe "recipe search" do
    test "finds a local recipe by title and ingredient text", %{conn: conn} do
      user = user_fixture()
      recipe = recipe_fixture(user, %{title: "Lemon Chicken"}, ["200 g chicken", "1 lemon"])
      recipe_fixture(user, %{title: "Tomato Soup"}, ["500 g tomatoes"])

      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")
      html = send_message(view, "find me a chicken recipe")

      assert html =~ "Lemon Chicken"
      refute html =~ "Tomato Soup"
      assert html =~ "/recipes/#{recipe.id}"
    end

    test "a miss clarifies without writing", %{conn: conn} do
      user = user_fixture()
      recipe_fixture(user, %{title: "Lemon Chicken"}, ["200 g chicken"])
      before = Repo.aggregate(Mise.Recipes.Recipe, :count, :id)

      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")
      html = send_message(view, "find me a dragon fruit recipe")

      assert html =~ "couldn&#39;t find a recipe" or html =~ "couldn't find a recipe"
      assert Repo.aggregate(Mise.Recipes.Recipe, :count, :id) == before
    end
  end

  describe "availability turns" do
    test "adds this week's slot and shows a typed card", %{conn: conn} do
      user = user_fixture()
      plan = week_plan_fixture(%{week_start_date: Week.start(Date.utc_today())})

      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")
      html = send_message(view, "I'm cooking dinner Tuesday")

      assert html =~ "Added 1 slot(s)"
      assert html =~ "Dinner on Tuesday"
      assert html =~ "/plans/#{Date.to_iso8601(plan.week_start_date)}"

      assert [slot] = WeekPlans.list_slots(plan)
      assert slot.slot_type == :dinner
      assert slot.user_id == user.id
    end

    test "skips a planned meal and clears approval", %{conn: conn} do
      user = user_fixture()
      plan = week_plan_fixture(%{week_start_date: Week.start(Date.utc_today())})

      slot =
        slot_fixture(plan, user, %{
          date: Week.date_for(plan.week_start_date, "fri"),
          slot_type: :breakfast
        })

      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "skip breakfast Friday")

      assert html =~ "Skipped Breakfast on Friday"
      assert html =~ "marked as skipped"
      assert WeekPlans.get_slot(slot.id).source == :skip
    end

    test "an unknown day clarifies without writing", %{conn: conn} do
      user = user_fixture()
      plan = week_plan_fixture(%{week_start_date: Week.start(Date.utc_today())})
      slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :breakfast})

      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")
      html = send_message(view, "skip breakfast Funday")

      assert html =~ "Which day and meal?"
      assert length(WeekPlans.list_slots(plan)) == 1
    end

    test "a deleted plan clarifies instead of opening a new week", %{conn: conn} do
      user = user_fixture()
      plan = week_plan_fixture(%{week_start_date: Week.start(Date.utc_today())})
      {:ok, _deleted} = WeekPlans.delete_week_plan(plan)

      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")
      html = send_message(view, "I'm cooking dinner Tuesday")

      assert html =~ "Start it from the planner page"
      assert WeekPlans.list_week_plans() == []
    end
  end

  describe "recipe import turns" do
    test "a URL returns a review link without fetching", %{conn: conn} do
      user = user_fixture()
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "import https://example.com/curry")

      assert html =~ "Review this import"
      assert html =~ "/recipes/import?url=https%3A%2F%2Fexample.com%2Fcurry"
      assert Repo.aggregate(Mise.Recipes.Recipe, :count, :id) == 0
    end

    test "a photo request points at the upload section", %{conn: conn} do
      user = user_fixture()
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "import a photo of a cookbook page")

      assert html =~ "Upload a photo"
      assert html =~ "/recipes/import#photo"
    end
  end

  describe "recipe web discovery" do
    test "shows validated import links and fetches nothing", %{conn: conn} do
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
            }
          ],
          "confidence" => 0.9
        }
      })

      user = user_fixture()
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")
      html = send_message(view, "find me a curry recipe online")

      assert html =~ "Web suggestions for"
      assert html =~ "Weeknight Curry"
      assert html =~ "/recipes/import?url="
      refute html =~ "javascript:"

      assert Repo.aggregate(Mise.Recipes.Recipe, :count, :id) == 0
    end
  end

  describe "recipe adaptation" do
    test "scales a recipe card and writes nothing", %{conn: conn} do
      user = user_fixture()
      recipe = recipe_fixture(user, %{title: "Onion Soup", servings: 2}, ["400 g onion"])
      before = Repo.aggregate(Mise.Recipes.RecipeIngredient, :count, :id)

      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")
      html = send_message(view, "scale onion soup to 4 servings")

      assert html =~ "Scaled Onion Soup to 4 portions"
      assert html =~ "Nothing was saved"
      assert html =~ "800 g onion"
      assert html =~ "/recipes/#{recipe.id}"

      assert Repo.aggregate(Mise.Recipes.RecipeIngredient, :count, :id) == before
      assert Mise.Recipes.get_recipe(recipe.id).servings == 2
    end

    test "an ambiguous name asks for the full title", %{conn: conn} do
      user = user_fixture()
      recipe_fixture(user, %{title: "Onion Soup", servings: 2}, ["200 g onion"])
      recipe_fixture(user, %{title: "Tomato Soup", servings: 2}, ["200 g tomato"])

      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")
      html = send_message(view, "scale soup to 4 servings")

      assert html =~ "more than one recipe"
      assert html =~ "Onion Soup"
      assert html =~ "Tomato Soup"
    end
  end

  describe "preference capture" do
    test "drafts, requires approval, then freezes", %{conn: conn} do
      Application.put_env(:mise, :llm_fixture, %{
        "profile.prefs_draft" => %{
          "body" => "I like quick vegetarian dinners.",
          "confidence" => 0.9
        }
      })

      user = user_fixture()
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")
      html = send_message(view, "set my dinner preferences to quick vegetarian")

      assert html =~ "Draft preference statement"
      assert html =~ "I like quick vegetarian dinners."
      assert html =~ "Approve statement"

      profile = Mise.Planning.get_profile_by_user(user.id)
      assert Mise.Planning.current_statement(profile) == nil

      html = render_click(view, "approve_preference")
      assert html =~ "approved and frozen"
      refute html =~ "Approve statement"

      profile = Mise.Planning.get_profile_by_user(user.id)
      assert Mise.Planning.current_statement(profile).body =~ "quick vegetarian"
    end
  end

  describe "recipe edits in chat" do
    test "renames, pairs and splits with typed cards", %{conn: conn} do
      user = user_fixture()
      recipe = recipe_fixture(user, %{title: "Onion Soup"}, ["200 g onion"])
      recipe_fixture(user, %{title: "Garlic Bread"}, ["1 each garlic"])

      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "rename onion soup to Onion Stew")
      assert html =~ "Updated Onion Stew"
      assert html =~ "Changed: title"
      assert Mise.Recipes.get_recipe(recipe.id).title == "Onion Stew"

      html = send_message(view, "pair onion stew with garlic bread")
      assert html =~ "Linked Onion Stew served with Garlic Bread"

      html = send_message(view, "split onion stew into base and garnish")
      assert html =~ "Split Onion Stew into base, garnish"

      components = Mise.Recipes.components(Mise.Recipes.get_recipe(recipe.id))
      assert Enum.map(components, & &1.recipe.title) == ["base", "garnish"]
    end
  end

  describe "plan turns" do
    test "a proposal is applied explicitly and approval still waits on the waste panel", %{
      conn: conn
    } do
      {user, plan} = planned_week(%{servings: 1}, ["75 g onion"])
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "plan next week")
      assert html =~ "Proposed plan"
      assert html =~ "nothing applied yet"
      assert html =~ "Apply proposal"

      # Showing a plan is not approval, and it is not a write.
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
      slot = plan |> WeekPlans.list_slots() |> List.first()
      assert is_nil(slot.recipe_id)

      html = render_click(view, "apply_proposal")
      assert html =~ "Applied the proposal"
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
      assert plan |> WeekPlans.list_slots() |> List.first() |> Map.get(:recipe_id)

      html = send_message(view, "approve the plan")
      assert html =~ "can&#39;t be approved yet" or html =~ "can't be approved yet"
      assert html =~ "waste"
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))

      send_message(view, "accept the waste")
      html = send_message(view, "approve the plan")
      assert html =~ "Plan approved"
      assert WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
      assert ShoppingList.plan_items(plan) != []
    end

    test "sets a goal when the profile can compute targets", %{conn: conn} do
      user = user_fixture(%{show_nutrition: true})

      profile_fixture(user, %{
        sex: :female,
        age: 35,
        height_cm: 170,
        weight_kg: 65
      })

      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "my goal is to lose fat")
      assert html =~ "Goal set to cut"

      profile = Planning.get_profile_by_user(user.id)
      assert profile.goals_opt_in
      assert profile.goal == :cut
    end

    test "clarifies without writing when the profile has no metrics or targets", %{conn: conn} do
      user = user_fixture(%{show_nutrition: true})
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "my goal is to lose fat")
      assert html =~ "body metrics or daily targets"

      profile = Planning.get_profile_by_user(user.id)
      refute profile.goals_opt_in
      assert is_nil(profile.goal)
    end

    test "a yes confirmation applies the held proposal", %{conn: conn} do
      {user, plan} = planned_week(%{servings: 1}, ["1 each onion"])
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      send_message(view, "plan next week")
      html = send_message(view, "yes")

      assert html =~ "Applied the proposal"
      assert plan |> WeekPlans.list_slots() |> List.first() |> Map.get(:recipe_id)
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end

    test "discarding a proposal clears it and writes nothing", %{conn: conn} do
      {user, plan} = planned_week(%{servings: 1}, ["1 each onion"])
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      send_message(view, "plan next week")
      html = render_click(view, "discard_proposal")

      assert html =~ "Proposal discarded"
      slot = plan |> WeekPlans.list_slots() |> List.first()
      assert is_nil(slot.recipe_id)
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end
  end

  describe "nutrition safety" do
    test "a hidden-nutrition partner never sees a nutrition sentence", %{conn: conn} do
      user = user_fixture(%{show_nutrition: false})
      configure_qa("Roast it at 220C for 25 minutes. Aim for 2000 calories a day.")

      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "what should I eat tonight?")
      assert html =~ "Roast it at 220C"
      refute html =~ "2000 calories"
      refute html =~ "calories"
    end

    test "an opted-in viewer sees the same answer unchanged", %{conn: conn} do
      user = user_fixture(%{show_nutrition: true})
      configure_qa("Roast it at 220C for 25 minutes. Aim for 2000 calories a day.")

      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "what should I eat tonight?")
      assert html =~ "2000 calories"
    end

    test "a display-flag change clears stale model prose", %{conn: conn} do
      user = user_fixture(%{show_nutrition: true})
      configure_qa("Roast it at 220C. Aim for 2000 calories a day.")

      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "what should I eat tonight?")
      assert html =~ "2000 calories"

      Planning.broadcast_nutrition_change(user.id)

      html = render(view)
      refute html =~ "2000 calories"
      assert html =~ "model answers were cleared"

      # A second broadcast must not stack clearing notes.
      Planning.broadcast_nutrition_change(user.id)
      html = render(view)
      assert html |> String.split("model answers were cleared") |> length() == 2
    end

    test "a hidden viewer's card never echoes a nutrition-shaped item name", %{conn: conn} do
      user = user_fixture(%{show_nutrition: false})
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "add protein target bars")
      assert html =~ "Added item to the shopping list."
      # The user's own bubble echoes what they typed; the confirmation card must
      # not repeat the nutrition-shaped name.
      refute html =~ "Added protein target bars"
    end
  end

  describe "conversation" do
    test "preference coaching starts a one-question-at-a-time interview and bubbles fit content",
         %{
           conn: conn
         } do
      user = user_fixture(%{show_nutrition: false})
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html =
        send_message(
          view,
          "I want to draft a good preferences statement to help tune recommendations/meal planning, but don't really know where to start"
        )

      assert html =~ "one at a time"
      assert html =~ ~r/<p class="whitespace-pre-line">Happy to help\./
      assert html =~ ~r/<p class="whitespace-pre-line">Question 1 of 4:/
      assert html =~ "What does a normal week look like"
      refute html =~ "(1) What"
      refute html =~ "Try a full phrase"
      assert html =~ "w-fit"
      assert html =~ "max-w-[85%]"

      html = send_message(view, "We cook about four dinners a week for two people.")
      assert html =~ "Question 2 of 4"
      assert html =~ "Which cuisines and dishes do you reach for most"
    end

    test "preference interview drafts an approval-gated card after the last answer", %{conn: conn} do
      Application.put_env(:mise, :llm_fixture, %{
        "profile.prefs_draft" => %{
          "body" => "I cook quick weeknight dinners for two and like pasta and stir-fries.",
          "confidence" => 0.9
        }
      })

      user = user_fixture()
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      send_message(
        view,
        "I want to draft a good preferences statement but don't really know where to start"
      )

      send_message(view, "About four dinners for two people.")
      send_message(view, "Pasta, stir-fries and Persian food; avoid mushrooms.")
      send_message(view, "No allergies; I never keep cilantro.")
      html = send_message(view, "30 minutes on weeknights, leftovers are fine.")

      assert html =~ "Draft preference statement"
      assert html =~ "quick weeknight dinners"
      assert html =~ "Approve statement"
      assert Planning.current_statement(Planning.get_profile_by_user(user.id)) == nil
    end

    test "answers general food safety and health tips through qa.general", %{conn: conn} do
      Application.put_env(:mise, :llm_fixture, %{
        "router.classify" => %{
          "intent" => "qa.general",
          "confidence" => 0.9,
          "entities" => %{}
        },
        "qa.general" => %{
          "answer" =>
            "Cool it quickly, refrigerate within two hours, and reheat until piping hot.",
          "confidence" => 0.9
        }
      })

      user = user_fixture(%{show_nutrition: true})
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "is leftover rice safe to eat?")

      assert html =~ "Cool it quickly, refrigerate within two hours"
    end

    test "uses a multiline composer and preserves newlines in user bubbles", %{conn: conn} do
      Application.put_env(:mise, :llm_fixture, %{
        "router.classify" => %{
          "intent" => "qa.general",
          "confidence" => 0.9,
          "entities" => %{}
        },
        "qa.general" => %{"answer" => "Noted.", "confidence" => 0.9}
      })

      user = user_fixture()
      {:ok, view, html} = live(log_in(conn, user), ~p"/chat")

      assert html =~ "<textarea"
      assert html =~ ~s(phx-hook="ChatComposer")
      assert html =~ ~s(name="message[text]")

      html = send_message(view, "first line\nsecond line")

      assert html =~ ~r/>first line\nsecond line<\/span>/
      assert html =~ "whitespace-pre-line"
    end

    test "passes prior turns so repeated questions are contextualized", %{conn: conn} do
      Application.put_env(:mise, :llm_fixture, %{
        "router.classify" => %{
          "intent" => "qa.general",
          "confidence" => 0.9,
          "entities" => %{}
        },
        "qa.general" => %{"answer" => "Try a traybake.", "confidence" => 0.9}
      })

      user = user_fixture()
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      send_message(view, "what should I cook?")
      assert Repo.aggregate(Mise.Llm.Cache.Entry, :count) == 2

      send_message(view, "what should I cook?")
      assert Repo.aggregate(Mise.Llm.Cache.Entry, :count) == 4
    end

    test "renders prose as readable paragraphs and breaks inline numbered questions into a list",
         %{conn: conn} do
      Application.put_env(:mise, :llm_fixture, %{
        "router.classify" => %{
          "intent" => "qa.general",
          "confidence" => 0.9,
          "entities" => %{}
        },
        "qa.general" => %{
          "answer" =>
            "Happy to help. A few quick questions: (1) What do you cook? (2) Any dislikes? (3) How much time?",
          "confidence" => 0.9
        }
      })

      user = user_fixture()
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "what should I cook tonight?")

      assert html =~ "markdown-body chat-markdown"
      assert html =~ "<p>Happy to help. A few quick questions:</p>"

      assert html =~
               "<ol><li>What do you cook?</li><li>Any dislikes?</li><li>How much time?</li></ol>"

      refute html =~ "(1) What do you cook?"
    end

    test "a model-classified preference capture with no message still drafts a card", %{
      conn: conn
    } do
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

      user = user_fixture()
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "I like quick vegetarian dinners")

      assert html =~ "Draft preference statement"
      assert html =~ "I like quick vegetarian dinners."
      assert html =~ "Approve statement"
      assert Planning.current_statement(Planning.get_profile_by_user(user.id)) == nil
    end

    test "explains when the model is unavailable instead of asking for add milk", %{conn: conn} do
      Application.put_env(:mise, :llm_fixture, %{
        "router.classify" => %{
          "intent" => "qa.general",
          "confidence" => 0.9,
          "entities" => %{}
        },
        "qa.general" => {:error, :missing_api_key}
      })

      user = user_fixture()
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "what should I cook tonight?")

      assert html =~ "isn&#39;t configured" or html =~ "isn't configured"
      refute html =~ "Try a full phrase"
    end
  end

  describe "clarifications" do
    test "asks a human question instead of echoing a changeset field", %{conn: conn} do
      user = user_fixture()
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      html = send_message(view, "approve the plan")
      assert html =~ "Which plan?"
      refute html =~ "week_plan_id"

      html = send_message(view, "plan")
      assert html =~ "Which week should I plan?"
      assert html =~ "plan next week"
      refute html =~ "week_start"
    end

    test "a proposal for a deleted week stops being clickable", %{conn: conn} do
      {user, plan} = planned_week(%{servings: 1}, ["1 each onion"])
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      send_message(view, "plan next week")
      {:ok, _deleted} = WeekPlans.delete_week_plan(plan)

      html = render_click(view, "apply_proposal")
      assert html =~ "Start it from the planner page"
      refute html =~ "Apply proposal"
    end
  end

  describe "budget" do
    test "a turn budget refuses extra turns without writing", %{conn: conn} do
      previous_router = Application.get_env(:mise, :router, [])
      previous_enabled = Application.get_env(:mise, :rate_limit_enabled, true)

      Application.put_env(
        :mise,
        :router,
        previous_router
        |> Keyword.put(:chat_turns_per_minute, 2)
        |> Keyword.put(:chat_turn_window_ms, 3_600_000)
      )

      Application.put_env(:mise, :rate_limit_enabled, true)

      on_exit(fn ->
        Application.put_env(:mise, :router, previous_router)
        Application.put_env(:mise, :rate_limit_enabled, previous_enabled)
      end)

      user = user_fixture()
      {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

      send_message(view, "add milk")
      send_message(view, "add milk")
      html = send_message(view, "add milk")

      assert html =~ "Too many messages"
      assert length(Repo.all(Item)) == 2
    end
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp send_message(view, text) do
    view
    |> form("#chat-form", %{"message" => %{"text" => text}})
    |> render_submit()

    # The router runs in a supervised task; wait for its result before asserting.
    render_async(view)
  end

  defp configure_qa(answer) do
    Application.put_env(:mise, :llm_fixture, %{
      "router.classify" => %{
        "intent" => "qa.general",
        "confidence" => 0.9,
        "entities" => %{}
      },
      "qa.general" => %{"answer" => answer, "confidence" => 0.9}
    })
  end

  defp planned_week(recipe_attrs, lines) do
    seed_ingredients()
    user = user_fixture()
    profile_fixture(user)
    plan = week_plan_fixture()
    _recipe = recipe_fixture(user, Map.merge(%{title: "Onion"}, Map.new(recipe_attrs)), lines)

    slot_fixture(plan, user, %{
      date: plan.week_start_date,
      slot_type: :dinner,
      source: :planned,
      batch_size: 1
    })

    {user, plan}
  end
end

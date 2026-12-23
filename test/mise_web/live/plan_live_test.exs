defmodule MiseWeb.PlanLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Accounts
  alias Mise.Llm.Fixture
  alias Mise.Planner
  alias Mise.Schedule
  alias Mise.ShoppingList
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

  describe "plan next week" do
    test "configuring the panel writes nothing; generate proposes; apply writes", %{conn: conn} do
      seed_ingredients()
      user = user_fixture()
      profile_fixture(user)
      _recipe = recipe_fixture(user, %{title: "Onion", servings: 1}, ["75 g onion"])

      this_week = Mise.Week.start(Date.utc_today())
      plan = week_plan_fixture(%{week_start_date: this_week})
      slot_fixture(plan, user, %{date: this_week, slot_type: :dinner})
      next_week = Date.add(this_week, 7)
      conn = log_in(conn, user)

      {:ok, view, html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")
      assert html =~ "Plan Next Week"

      # Toggling configuration is ephemeral: no next-week plan exists.
      render_click(view, "panel_toggle_meal", %{"day" => "mon", "meal" => "breakfast"})
      assert WeekPlans.get_week_plan_by_week_start(next_week) == nil

      html = render_click(view, "generate_next_week")
      assert html =~ "Proposal for next week"

      next_plan = WeekPlans.get_week_plan_by_week_start(next_week)
      assert next_plan
      assert next_plan.approved_at == nil

      # Unchecking Monday breakfast must not leave a default breakfast slot.
      monday = Mise.Week.date_for(next_week, "mon")

      refute Enum.any?(WeekPlans.list_slots(next_plan), fn slot ->
               slot.date == monday and slot.slot_type == :breakfast
             end)

      assert {:error, {:live_redirect, %{to: to}}} =
               render_click(view, "apply_next_proposal")

      assert to == ~p"/plans/#{Date.to_iso8601(next_week)}"

      applied = WeekPlans.get_week_plan(next_plan.id)
      refute WeekPlans.approved?(applied)
    end

    test "changing the panel clears a pending next-week proposal", %{conn: conn} do
      seed_ingredients()
      user = user_fixture()
      profile_fixture(user)
      _recipe = recipe_fixture(user, %{title: "Onion", servings: 1}, ["75 g onion"])

      this_week = Mise.Week.start(Date.utc_today())
      plan = week_plan_fixture(%{week_start_date: this_week})
      slot_fixture(plan, user, %{date: this_week, slot_type: :dinner})
      conn = log_in(conn, user)

      {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")
      assert render_click(view, "generate_next_week") =~ "Proposal for next week"

      html = render_click(view, "panel_toggle_meal", %{"day" => "tue", "meal" => "lunch"})
      refute html =~ "Proposal for next week"
    end
  end

  describe "calendar preview and schedule blocks" do
    test "shows recurring blocks and adds and deletes a block from a day", %{conn: conn} do
      user = user_fixture()
      profile_fixture(user)
      plan = week_plan_fixture(%{week_start_date: week_start_fixture(0)})
      monday = Mise.Week.date_for(plan.week_start_date, "mon")

      {:ok, _block} =
        Schedule.create_block(
          %{
            title: "DnD night",
            date: monday,
            starts_at: "18:00",
            ends_at: "21:00",
            repeat_weeks: 1
          },
          user
        )

      conn = log_in(conn, user)

      {:ok, view, html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")

      assert html =~ "Calendar preview"
      assert html =~ "DnD night"
      assert html =~ "Every Monday"
      assert html =~ "blocked 180"
      assert html =~ "Cook budget"

      assert render_click(view, "open_day", %{"date" => Date.to_iso8601(monday)}) =~
               "Day schedule"

      assert has_element?(view, "#schedule-block-form")

      html =
        render_submit(view, "save_block", %{
          "block" => %{
            "title" => "D&D prep",
            "date" => Date.to_iso8601(monday),
            "all_day" => "false",
            "starts_at" => "17:00",
            "ends_at" => "17:30",
            "repeat_weeks" => "2",
            "ends_on" => ""
          }
        })

      assert html =~ "Schedule block saved."
      saved = Enum.find(Schedule.list_blocks(), &(&1.title == "D&D prep"))
      assert saved.repeat_weeks == 2
      assert saved.user_id == user.id

      html = render_click(view, "delete_block", %{"id" => to_string(saved.id)})
      assert html =~ "Schedule block removed."
      assert Schedule.get_block(saved.id) == nil
    end

    test "validates a schedule block form", %{conn: conn} do
      user = user_fixture()
      profile_fixture(user)
      plan = week_plan_fixture(%{week_start_date: week_start_fixture(0)})
      conn = log_in(conn, user)

      {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")

      html =
        render_submit(view, "save_block", %{
          "block" => %{
            "title" => "Bad time",
            "date" => Date.to_iso8601(plan.week_start_date),
            "all_day" => "false",
            "starts_at" => "20:00",
            "ends_at" => "19:00",
            "repeat_weeks" => "1"
          }
        })

      assert html =~ "must be after the start time"
    end
  end

  describe "planning" do
    test "proposes and applies a plan, then blocks approval on the waste row", %{conn: conn} do
      {user, plan} = planned_week(%{servings: 1}, ["75 g onion"])
      conn = log_in(conn, user)

      {:ok, view, html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")
      assert html =~ "Plan this week"
      assert html =~ "Approval blocked"

      html = render_click(view, "propose_plan")
      assert html =~ "cook event(s)"
      assert html =~ "Onion"

      html = render_click(view, "apply_proposal")
      assert html =~ "Proposal applied"

      slot = plan |> WeekPlans.list_slots() |> List.first()
      assert slot.recipe_id
      assert slot.cook_user_id

      reloaded = WeekPlans.get_week_plan(plan.id)
      refute WeekPlans.approved?(reloaded)

      html = render_click(view, "approve_plan")
      assert html =~ "Approval is blocked"
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end

    test "acknowledging a waste row unlocks approval and generates shopping items", %{
      conn: conn
    } do
      {user, plan} = planned_week(%{servings: 1}, ["75 g onion"])
      conn = log_in(conn, user)

      {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")
      render_click(view, "propose_plan")
      render_click(view, "apply_proposal")

      {:ok, %{blocking: [entry]}} = Planner.audit(plan)

      html =
        render_submit(view, "acknowledge_waste", %{
          "waste" => %{"fingerprint" => entry.fingerprint, "reason" => "using the rest Tuesday"}
        })

      assert html =~ "Waste row accepted"

      html = render_click(view, "approve_plan")
      assert html =~ "Plan approved"

      approved = WeekPlans.get_week_plan(plan.id)
      assert WeekPlans.approved?(approved)
      assert approved.approved_by_id == user.id

      assert [item] = ShoppingList.plan_items(approved)
      assert item.name == "onion"
      assert item.source == :plan_generated
    end

    test "unapproval removes unchecked plan items", %{conn: conn} do
      {user, plan} = planned_week(%{servings: 1}, ["150 g onion"])
      conn = log_in(conn, user)

      {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")
      render_click(view, "propose_plan")
      render_click(view, "apply_proposal")

      render_click(view, "approve_plan")
      assert WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
      assert [_item] = ShoppingList.plan_items(plan)

      html = render_click(view, "unapprove_plan")
      assert html =~ "Approval cleared"

      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
      assert ShoppingList.plan_items(plan) == []
    end

    test "a plan with incomplete slots is not approvable", %{conn: conn} do
      user = user_fixture()
      profile_fixture(user)
      plan = week_plan_fixture()
      slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})

      {:ok, view, html} =
        live(log_in(conn, user), ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")

      assert html =~ "still need detail"

      html = render_click(view, "approve_plan")
      assert html =~ "Approval is blocked"
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end

    test "a revoked session cannot approve", %{conn: conn} do
      {user, plan} = planned_week(%{servings: 1}, ["150 g onion"])
      conn = log_in(conn, user)

      {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")
      render_click(view, "propose_plan")
      render_click(view, "apply_proposal")

      Mise.Repo.delete!(user)

      html = render_click(view, "approve_plan")
      assert html =~ "Sign in to continue."
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end
  end

  describe "week summary" do
    test "filters nutrition language for a hidden viewer", %{conn: conn} do
      {user, plan} = cooked_week(%{servings: 1}, ["150 g onion"])
      conn = log_in(conn, user)

      set_narrative_fixture(
        "A calm week of easy dinners. Monday has 500 calories.",
        "Onion, 2 portions. It has 500 calories."
      )

      {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")
      html = render_click(view, "show_narrative")

      assert html =~ "A calm week of easy dinners."
      refute html =~ "500 calories"
    end

    test "keeps opted-in nutrition and clears it when the flag changes", %{conn: conn} do
      {user, plan} = cooked_week(%{servings: 1}, ["150 g onion"])
      {:ok, user} = Accounts.update_user_profile(user, %{show_nutrition: true})
      conn = log_in(conn, user)

      set_narrative_fixture("Monday has 500 calories.", "500 calories")

      {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")
      html = render_click(view, "show_narrative")
      assert html =~ "500 calories"

      {:ok, _user} = Accounts.update_user_profile(user, %{show_nutrition: false})
      Mise.Planning.broadcast_nutrition_change(user.id)

      refute render(view) =~ "500 calories"
    end
  end

  describe "prep sessions" do
    test "shows a prep session, its active minutes and the meals it feeds", %{conn: conn} do
      {user, plan, recipe} =
        week_with_recipe(%{servings: 2, active_minutes: 15, prep_minutes: 15, cook_minutes: 30}, [
          "150 g onion"
        ])

      prep =
        prep_session_fixture(plan, user, %{
          recipe_id: recipe.id,
          cook_user_id: user.id,
          label: "Lunch prep",
          batch_size: 1
        })

      for offset <- 1..2 do
        slot_fixture(plan, user, %{
          date: Date.add(plan.week_start_date, offset),
          slot_type: :lunch,
          source: :leftover,
          prep_session_id: prep.id
        })
      end

      conn = log_in(conn, user)

      {:ok, _view, html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")

      assert html =~ "Lunch prep"
      assert html =~ "2 portions"
      assert html =~ "15 min active"
      assert html =~ "Mon Lunch"
      assert html =~ "Tue Lunch"
    end

    test "filters nutrition language from a prep label", %{conn: conn} do
      {user, plan, recipe} = week_with_recipe(%{servings: 2}, ["150 g onion"])

      _prep =
        prep_session_fixture(plan, user, %{
          recipe_id: recipe.id,
          cook_user_id: user.id,
          label: "500-calorie lunch prep",
          batch_size: 1
        })

      conn = log_in(conn, user)

      {:ok, _view, html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")

      text = html |> Floki.parse_document!() |> Floki.text()

      refute text =~ "500-calorie"
      assert text =~ "Prep session"
    end

    test "creates and deletes a prep session through the plan page", %{conn: conn} do
      {user, plan, recipe} = week_with_recipe(%{servings: 2}, ["150 g onion"])
      conn = log_in(conn, user)

      {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")

      html =
        render_submit(view, "save_prep", %{
          "prep" => %{
            "date" => Date.to_iso8601(plan.week_start_date),
            "cook_user_id" => to_string(user.id),
            "recipe_id" => to_string(recipe.id),
            "label" => "Sunday batch",
            "batch_size" => "1",
            "active_minutes" => ""
          }
        })

      assert html =~ "Prep session saved"
      assert [prep] = WeekPlans.list_prep_sessions(plan)
      assert prep.label == "Sunday batch"

      html = render_click(view, "delete_prep", %{"id" => to_string(prep.id)})
      assert html =~ "Prep session removed"
      assert WeekPlans.list_prep_sessions(plan) == []
    end

    test "refuses to create a prep session assigned to another member", %{conn: conn} do
      {user, plan, recipe} = week_with_recipe(%{servings: 2}, ["150 g onion"])
      partner = user_fixture()
      conn = log_in(conn, user)

      {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")

      html =
        render_submit(view, "save_prep", %{
          "prep" => %{
            "date" => Date.to_iso8601(plan.week_start_date),
            "cook_user_id" => to_string(partner.id),
            "recipe_id" => to_string(recipe.id),
            "label" => "Someone else's prep",
            "batch_size" => "1"
          }
        })

      assert html =~ "only edit prep sessions you cook"
      assert WeekPlans.list_prep_sessions(plan) == []
    end

    test "a prep-fed plan can be approved", %{conn: conn} do
      {user, plan, recipe} = week_with_recipe(%{servings: 2}, ["150 g onion"])

      prep =
        prep_session_fixture(plan, user, %{
          recipe_id: recipe.id,
          cook_user_id: user.id,
          batch_size: 1
        })

      for offset <- 1..2 do
        slot_fixture(plan, user, %{
          date: Date.add(plan.week_start_date, offset),
          slot_type: :lunch,
          source: :leftover,
          prep_session_id: prep.id
        })
      end

      conn = log_in(conn, user)

      {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")
      assert render_click(view, "approve_plan") =~ "Plan approved"
      assert WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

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

  defp cooked_week(recipe_attrs, lines) do
    {user, plan, recipe} = week_with_recipe(recipe_attrs, lines)

    slot_fixture(plan, user, %{
      date: plan.week_start_date,
      slot_type: :dinner,
      source: :planned,
      batch_size: 1,
      recipe_id: recipe.id,
      cook_user_id: user.id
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

  defp set_narrative_fixture(summary, day_text) do
    Application.put_env(:mise, :llm_fixture, %{
      "plan.narrative" => %{
        "summary" => summary,
        "days" => [%{"day" => "Monday", "text" => day_text}],
        "confidence" => 0.9
      }
    })
  end
end

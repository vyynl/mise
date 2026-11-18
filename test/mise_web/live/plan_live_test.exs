defmodule MiseWeb.PlanLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Accounts
  alias Mise.Llm.Fixture
  alias Mise.Planner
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

  describe "planning" do
    test "proposes and applies a plan, then blocks approval on the waste row", %{conn: conn} do
      {user, plan} = planned_week(%{servings: 1}, ["75 g onion"])
      conn = log_in(conn, user)

      {:ok, view, html} = live(conn, ~p"/plans/#{Date.to_iso8601(plan.week_start_date)}")
      assert html =~ "Plan this week"
      assert html =~ "This plan is a draft"

      html = render_click(view, "propose_plan")
      assert html =~ "Proposed selection"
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

      assert html =~ "Slots still needing detail"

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

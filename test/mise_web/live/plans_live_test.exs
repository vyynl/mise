defmodule MiseWeb.PlansLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Planner
  alias Mise.ShoppingList
  alias Mise.WeekPlans

  test "requires authentication", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/plans")
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/plans/2026-12-07")
  end

  test "starts a week from profile availability", %{conn: conn} do
    user = user_fixture()
    profile_fixture(user, %{availability: availability(%{"mon" => ["dinner"]})})

    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/plans")

    monday = week_start_fixture(2)

    assert {:ok, _plan_view, html} =
             view
             |> render_submit("start_week", %{"week" => %{"date" => Date.to_iso8601(monday)}})
             |> follow_redirect(conn)

    assert html =~ "Week of"
    assert html =~ "Dinner"
    assert html =~ user.display_name

    plan = WeekPlans.get_week_plan_by_week_start(monday)
    assert [slot] = WeekPlans.list_slots(plan)
    assert slot.user_id == user.id
    assert slot.source == :planned
  end

  test "assigns a cook and notes for a slot", %{conn: conn} do
    user = user_fixture()
    profile_fixture(user, %{availability: availability(%{"mon" => ["dinner"]})})
    conn = log_in(conn, user)

    monday = week_start_fixture(2)
    {:ok, _plan} = WeekPlans.ensure_week(monday)
    plan = WeekPlans.get_week_plan_by_week_start(monday)
    [slot] = WeekPlans.list_slots(plan)

    {:ok, view, html} = live(conn, ~p"/plans/#{Date.to_iso8601(monday)}")
    assert html =~ "No recipe yet"

    html =
      render_submit(view, "save_slot", %{
        "slot" => %{
          "id" => to_string(slot.id),
          "cook_user_id" => to_string(user.id),
          "source" => "planned",
          "leftover_of_slot_id" => "",
          "batch_size" => "2",
          "override_notes" => "double batch for Tuesday"
        }
      })

    assert html =~ "Slot updated."

    updated = WeekPlans.get_slot(slot.id)
    assert updated.cook_user_id == user.id
    assert updated.batch_size == 2
    assert updated.override_notes == "double batch for Tuesday"
  end

  test "blocks editing another member's slot", %{conn: conn} do
    eater = user_fixture()
    partner = user_fixture()
    profile_fixture(eater, %{availability: availability(%{"mon" => ["dinner"]})})

    monday = week_start_fixture(2)
    {:ok, _plan} = WeekPlans.ensure_week(monday)
    plan = WeekPlans.get_week_plan_by_week_start(monday)
    [slot] = WeekPlans.list_slots(plan)

    conn = log_in(conn, partner)
    {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(monday)}")

    html =
      render_submit(view, "save_slot", %{
        "slot" => %{
          "id" => to_string(slot.id),
          "cook_user_id" => to_string(partner.id),
          "source" => "skip",
          "leftover_of_slot_id" => "",
          "batch_size" => "1",
          "override_notes" => ""
        }
      })

    assert html =~ "You can only edit slots you eat or cook."

    unchanged = WeekPlans.get_slot(slot.id)
    assert unchanged.source == :planned
    assert is_nil(unchanged.cook_user_id)
  end

  test "an admin can edit any slot", %{conn: conn} do
    eater = user_fixture()
    admin = admin_fixture()
    profile_fixture(eater, %{availability: availability(%{"mon" => ["dinner"]})})

    monday = week_start_fixture(2)
    {:ok, _plan} = WeekPlans.ensure_week(monday)
    plan = WeekPlans.get_week_plan_by_week_start(monday)
    [slot] = WeekPlans.list_slots(plan)

    conn = log_in(conn, admin)
    {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(monday)}")

    html =
      render_submit(view, "save_slot", %{
        "slot" => %{
          "id" => to_string(slot.id),
          "cook_user_id" => to_string(admin.id),
          "source" => "planned",
          "leftover_of_slot_id" => "",
          "batch_size" => "1",
          "override_notes" => ""
        }
      })

    assert html =~ "Slot updated."
    assert WeekPlans.get_slot(slot.id).cook_user_id == admin.id
  end

  test "marks a slot as leftovers from an earlier meal", %{conn: conn} do
    user = user_fixture()

    profile_fixture(user, %{
      availability: availability(%{"mon" => ["dinner"], "tue" => ["lunch"]})
    })

    conn = log_in(conn, user)
    monday = week_start_fixture(2)
    {:ok, _plan} = WeekPlans.ensure_week(monday)

    plan = WeekPlans.get_week_plan_by_week_start(monday)
    slots = WeekPlans.list_slots(plan)
    dinner = Enum.find(slots, &(&1.slot_type == :dinner))
    lunch = Enum.find(slots, &(&1.slot_type == :lunch))

    {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(monday)}")

    html =
      render_submit(view, "save_slot", %{
        "slot" => %{
          "id" => to_string(lunch.id),
          "cook_user_id" => "",
          "source" => "leftover",
          "leftover_of_slot_id" => to_string(dinner.id),
          "batch_size" => "1",
          "override_notes" => ""
        }
      })

    assert html =~ "Slot updated."

    updated = WeekPlans.get_slot(lunch.id)
    assert updated.source == :leftover
    assert updated.leftover_of_slot_id == dinner.id
    assert is_nil(updated.recipe_id)
  end

  test "ignores a malformed slot id instead of crashing", %{conn: conn} do
    user = user_fixture()
    profile_fixture(user, %{availability: availability(%{"mon" => ["dinner"]})})
    conn = log_in(conn, user)

    monday = week_start_fixture(2)
    {:ok, _plan} = WeekPlans.ensure_week(monday)
    {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(monday)}")

    html =
      render_submit(view, "save_slot", %{
        "slot" => %{
          "id" => "100000000000000000000",
          "source" => "skip",
          "batch_size" => "1"
        }
      })

    assert html =~ "That slot no longer exists."
  end

  test "an unknown week redirects to the index", %{conn: conn} do
    conn = log_in(conn, user_fixture())

    assert {:error, {:live_redirect, %{to: "/plans"}}} =
             live(conn, ~p"/plans/#{Date.to_iso8601(week_start_fixture(6))}")
  end

  test "a revoked session cannot save a slot", %{conn: conn} do
    user = user_fixture()
    profile_fixture(user, %{availability: availability(%{"mon" => ["dinner"]})})
    conn = log_in(conn, user)

    monday = week_start_fixture(2)
    {:ok, _plan} = WeekPlans.ensure_week(monday)
    plan = WeekPlans.get_week_plan_by_week_start(monday)
    [slot] = WeekPlans.list_slots(plan)

    {:ok, view, _html} = live(conn, ~p"/plans/#{Date.to_iso8601(monday)}")

    Mise.Repo.delete!(user)

    html =
      render_submit(view, "save_slot", %{
        "slot" => %{
          "id" => to_string(slot.id),
          "cook_user_id" => "",
          "source" => "skip",
          "leftover_of_slot_id" => "",
          "batch_size" => "1",
          "override_notes" => ""
        }
      })

    assert html =~ "Sign in to continue."
  end

  test "starting a week that adds slots revokes approval and refreshes the list", %{conn: conn} do
    seed_ingredients()
    user = user_fixture()
    profile_fixture(user, %{availability: availability(%{"mon" => ["dinner"]})})

    monday = week_start_fixture(2)
    {:ok, plan} = WeekPlans.ensure_week(monday)
    [slot] = WeekPlans.list_slots(plan)
    recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])

    {:ok, _slot} =
      WeekPlans.update_slot(slot, %{recipe_id: recipe.id, cook_user_id: user.id})

    {:ok, approved} = Planner.approve(plan, user)
    {:ok, _stats} = ShoppingList.sync_for_plan(approved)
    assert [item] = ShoppingList.plan_items(plan)
    refute item.checked

    # A new household profile makes the same week generate one more slot.
    newcomer = user_fixture()
    profile_fixture(newcomer, %{availability: availability(%{"mon" => ["dinner"]})})

    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/plans")
    render_submit(view, "start_week", %{"week" => %{"date" => Date.to_iso8601(monday)}})

    refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    assert ShoppingList.plan_items(plan) == []
    assert length(WeekPlans.list_slots(WeekPlans.get_week_plan(plan.id))) == 2
  end
end

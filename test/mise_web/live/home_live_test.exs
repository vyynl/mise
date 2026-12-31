defmodule MiseWeb.HomeLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mise.PlanningFixtures

  alias Mise.Accounts
  alias Mise.Planning
  alias Mise.Recipes
  alias Mise.Repo
  alias Mise.Week
  alias Mise.WeekPlans
  alias Mise.WeekPlans.Slot

  test "anonymous home shows a public recipe spotlight only", %{conn: conn} do
    user = user_fixture()

    {:ok, public} =
      Recipes.create_recipe(
        %{
          title: "Public Spotlight Soup",
          notes: "A bright weeknight bowl.",
          public: true,
          image_url: "https://example.com/soup.jpg"
        },
        user
      )

    {:ok, _private} = Recipes.create_recipe(%{title: "Secret Home Dinner"}, user)

    {:ok, view, _html} = live(conn, ~p"/")
    html = render_async(view)

    assert html =~ "Recipes from our kitchen"
    assert html =~ "In the spotlight"
    assert html =~ public.title
    assert html =~ "A bright weeknight bowl."
    refute html =~ "Secret Home Dinner"
    refute html =~ "Today's meals"
  end

  test "signed-in top navigation follows the requested order and merges settings under Configure",
       %{conn: conn} do
    user = user_fixture()
    {:ok, view, _html} = live(log_in(conn, user), ~p"/")
    render_async(view)

    labels =
      view
      |> render()
      |> Floki.parse_document!()
      |> Floki.find("nav[aria-label='Main'] a")
      |> Enum.map(&String.trim(Floki.text(&1)))

    assert labels == [
             "Home",
             "Plan",
             "Recipes",
             "Cookbooks",
             "Shop",
             "Pantry",
             "Freezer",
             "Chat",
             "Configure"
           ]

    refute "Planning" in labels
    refute "Security" in labels
  end

  test "the theme toggle offers only light and dark", %{conn: conn} do
    user = user_fixture()
    {:ok, view, _html} = live(log_in(conn, user), ~p"/")
    html = render_async(view)

    assert html =~ "Use light theme"
    assert html =~ "Use dark theme"
    refute html =~ "Use system theme"
  end

  test "hidden nutrition renders no nutrition block", %{conn: conn} do
    user = user_fixture(%{show_nutrition: false})
    profile_fixture(user)

    {:ok, view, _html} = live(log_in(conn, user), ~p"/")
    html = render_async(view)

    refute html =~ "Today’s target"
    refute html =~ "Nutrition targets"
    refute html =~ "kcal"
    refute html =~ "progressbar"
  end

  test "shown nutrition with goals off shows a CTA, not numbers", %{conn: conn} do
    user = user_fixture(%{show_nutrition: true})
    profile_fixture(user)

    {:ok, view, _html} = live(log_in(conn, user), ~p"/")
    html = render_async(view)

    assert html =~ "Nutrition targets"
    assert html =~ "Set nutrition targets"
    refute html =~ "Today’s target"
  end

  test "shown nutrition with goals on renders target progress", %{conn: conn} do
    user = user_fixture(%{show_nutrition: true})

    profile =
      profile_fixture(user, %{
        goals_opt_in: true,
        goal: :maintain,
        target_kcal: 2000,
        target_protein_g: 120,
        target_carbs_g: 220,
        target_fat_g: 60
      })

    {:ok, _fallback} =
      Planning.upsert_fallback_meal(profile, :breakfast, %{
        name: "Shake",
        kcal: 400,
        protein_g: 30,
        carbs_g: 20,
        fat_g: 10,
        enabled: true
      })

    {:ok, view, _html} = live(log_in(conn, user), ~p"/")
    html = render_async(view)

    assert html =~ "Today’s target"
    assert html =~ "Protein"
    assert html =~ "Carbs"
    assert html =~ "Fat"
    assert html =~ "108–132 g"
    assert html =~ "198–242 g"
    assert html =~ "54–66 g"
    assert html =~ "Update targets"

    assert has_element?(
             view,
             "[role='progressbar'][aria-label='Protein toward daily target'][aria-valuenow='30'][aria-valuemax='120'] [style='width: 25%']"
           )

    assert has_element?(
             view,
             "[role='progressbar'][aria-label='Carbs toward daily target'][aria-valuenow='20'][aria-valuemax='220'] [style='width: 9%']"
           )

    assert has_element?(
             view,
             "[role='progressbar'][aria-label='Fat toward daily target'][aria-valuenow='10'][aria-valuemax='60'] [style='width: 17%']"
           )

    assert html =~ "bg-primary"
    assert html =~ "bg-warning"
    assert html =~ "bg-accent"
  end

  test "a nutrition opt-out broadcast clears the dashboard targets", %{conn: conn} do
    user = user_fixture(%{show_nutrition: true})

    profile_fixture(user, %{
      goals_opt_in: true,
      goal: :maintain,
      target_kcal: 2000,
      target_protein_g: 120,
      target_carbs_g: 220,
      target_fat_g: 60
    })

    {:ok, view, _html} = live(log_in(conn, user), ~p"/")
    assert render_async(view) =~ "Today’s target"

    {:ok, updated} = Accounts.update_user_profile(user, %{show_nutrition: false})
    Planning.broadcast_nutrition_change(updated.id)

    html = render_async(view)
    refute html =~ "Today’s target"
    refute html =~ "Daily calories"
  end

  test "today's meals link the signed-in recipe page", %{conn: conn} do
    user = user_fixture()
    profile_fixture(user)
    {:ok, recipe} = Recipes.create_recipe(%{title: "Tuesday soup", servings: 2}, user)

    today = Date.utc_today()
    plan = week_plan_fixture(%{week_start_date: Week.start(today)})

    {:ok, _slot} =
      Slot.changeset(
        %Slot{week_plan_id: plan.id},
        %{
          date: today,
          slot_type: :dinner,
          user_id: user.id,
          source: :planned,
          recipe_id: recipe.id,
          cook_user_id: user.id,
          batch_size: 1
        },
        plan.week_start_date
      )
      |> Repo.insert()

    {:ok, view, _html} = live(log_in(conn, user), ~p"/")
    html = render_async(view)

    assert html =~ "Tuesday soup"
    assert html =~ ~p"/recipes/#{recipe.id}"
    assert html =~ "md:grid-cols-3"
    assert WeekPlans.get_week_plan_by_week_start(Week.start(today))
  end
end

defmodule Mise.DashboardTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Dashboard
  alias Mise.Planning
  alias Mise.Recipes
  alias Mise.Repo
  alias Mise.Week
  alias Mise.WeekPlans
  alias Mise.WeekPlans.Slot

  setup do
    seed_ingredients()
    %{today: ~D[2026-11-25], week_start: ~D[2026-11-23]}
  end

  test "hidden nutrition never computes or returns a nutrition block" do
    user = user_fixture(%{show_nutrition: false})
    profile = profile_fixture(user, %{goals_opt_in: false})

    summary =
      Dashboard.summary(user, today: ~D[2026-11-25], users: [user])

    assert summary.nutrition == nil
    assert summary.week_start == ~D[2026-11-23]
    assert profile.user_id == user.id
  end

  test "goals off returns a CTA state, not numbers" do
    user = user_fixture(%{show_nutrition: true})
    _profile = profile_fixture(user)

    summary = Dashboard.summary(user, today: ~D[2026-11-25], users: [user])

    assert summary.nutrition == %{state: :goals_off}
  end

  test "daily intake combines planned recipe macros with an assumed breakfast" do
    user = user_fixture(%{show_nutrition: true})

    profile =
      profile_fixture(user, %{
        goals_opt_in: true,
        goal: :maintain,
        target_kcal: 600,
        target_protein_g: 40,
        target_carbs_g: 60,
        target_fat_g: 20
      })

    ingredient_fixture(%{
      canonical_name: "oats",
      kcal: Decimal.new(300),
      protein_g: Decimal.new(10),
      carbs_g: Decimal.new(50),
      fat_g: Decimal.new(5)
    })

    {:ok, recipe} = Recipes.create_recipe(%{title: "Oat dinner", servings: 1}, user)
    {:ok, recipe} = Recipes.update_recipe(recipe, %{raw_ingredients: "200 g oats"})

    plan = week_plan_fixture(%{week_start_date: ~D[2026-11-23]})

    {:ok, _slot} =
      Slot.changeset(
        %Slot{week_plan_id: plan.id},
        %{
          date: ~D[2026-11-25],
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

    {:ok, _row} =
      Planning.upsert_fallback_meal(profile, :breakfast, %{
        name: "Shake",
        kcal: 400,
        protein_g: 30,
        carbs_g: 20,
        fat_g: 10,
        enabled: true
      })

    summary = Dashboard.summary(user, today: ~D[2026-11-25], users: [user])

    assert summary.nutrition.state == :ok
    assert_in_delta summary.nutrition.daily.total.kcal, 1000, 0.01
    assert_in_delta summary.nutrition.daily.total.protein_g, 50, 0.01
    assert summary.nutrition.daily.assumed_types == [:breakfast]
    assert Decimal.equal?(summary.nutrition.weekly.target.kcal, Decimal.new(4200))
  end

  test "today's meals link the recipe, and featured recipes exclude planned ones" do
    user = user_fixture()

    {:ok, planned} =
      Recipes.create_recipe(
        %{title: "Planned soup", public: true, image_url: "https://x/1.jpg"},
        user
      )

    {:ok, featured} =
      Recipes.create_recipe(
        %{title: "Featured pie", public: true, image_url: "https://x/2.jpg"},
        user
      )

    plan = week_plan_fixture(%{week_start_date: ~D[2026-11-23]})

    {:ok, _slot} =
      Slot.changeset(
        %Slot{week_plan_id: plan.id},
        %{
          date: ~D[2026-11-25],
          slot_type: :dinner,
          user_id: user.id,
          source: :planned,
          recipe_id: planned.id,
          cook_user_id: user.id,
          batch_size: 1
        },
        plan.week_start_date
      )
      |> Repo.insert()

    summary = Dashboard.summary(user, today: ~D[2026-11-25], users: [user])

    assert Enum.map(summary.today_meals, & &1.recipe.title) == ["Planned soup"]
    featured_ids = Enum.map(summary.featured, & &1.id)
    assert featured.id in featured_ids
    refute planned.id in featured_ids
    assert WeekPlans.get_week_plan_by_week_start(~D[2026-11-23]).id == plan.id
    assert Week.monday(~D[2026-11-25]) == ~D[2026-11-23]
  end
end

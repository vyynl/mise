defmodule Mise.PlanningTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlanningFixtures

  alias Mise.Planning
  alias Mise.Planning.{Availability, CuisineCaps, FallbackMeal, Profile, TimeBudgets}
  alias Mise.Week

  setup do
    user = user_fixture()
    %{user: user}
  end

  describe "profiles" do
    test "creates defaults and one tunable row per meal type", %{user: user} do
      assert {:ok, profile} = Planning.create_profile(user)

      assert profile.skill_level == 1
      assert profile.leftover_preference == :eat_leftovers
      refute profile.goals_opt_in

      assert profile.availability == Availability.default()
      assert profile.time_budget_minutes == TimeBudgets.default()

      tunables = Planning.variety_tunables(profile)
      assert Enum.sort(Map.keys(tunables)) == [:breakfast, :dinner, :lunch, :snack]
      assert tunables.dinner.non_repeat_window_days == 7
      assert tunables.dinner.protein_variety_min == 2
      assert tunables.dinner.batch_ok
      assert tunables.dinner.cuisine_max_per_week == %{}
    end

    test "accepts string-keyed attributes without a mixed-key cast error", %{user: user} do
      assert {:ok, profile} =
               Planning.create_profile(user, %{"skill_level" => "3", "unknown_key" => "ignored"})

      assert profile.skill_level == 3
    end

    test "requires availability and time budgets", %{user: user} do
      assert {:error, changeset} =
               Planning.create_profile(user, %{availability: nil, time_budget_minutes: nil})

      assert errors_on(changeset).availability
      assert errors_on(changeset).time_budget_minutes
    end

    test "rejects unknown tunable groups instead of dropping them", %{user: user} do
      profile = profile_fixture(user)

      assert {:error, :unknown_meal_type} =
               Planning.update_settings(profile, %{skill_level: 2}, %{brunch: %{batch_ok: true}})
    end

    test "counts statement versions without loading them", %{user: user} do
      profile = profile_fixture(user)
      assert Planning.statement_count(profile) == 0

      {:ok, _first} = Planning.approve_preference_statement(profile, user, "One")
      {:ok, _second} = Planning.approve_preference_statement(profile, user, "Two")

      assert Planning.statement_count(profile) == 2
    end

    test "is one profile per user", %{user: user} do
      assert {:ok, _profile} = Planning.create_profile(user)
      assert {:error, changeset} = Planning.create_profile(user)
      assert errors_on(changeset).user_id
    end

    test "ensure_profile is idempotent", %{user: user} do
      assert {:ok, first} = Planning.ensure_profile(user)
      assert {:ok, second} = Planning.ensure_profile(user)
      assert first.id == second.id
    end

    test "rejects an invalid skill level", %{user: user} do
      assert {:error, changeset} = Planning.create_profile(user, %{skill_level: 9})
      assert errors_on(changeset).skill_level
    end

    test "rejects partial or unknown availability", %{user: user} do
      assert {:error, changeset} =
               Planning.create_profile(user, %{availability: %{"mon" => ["dinner"]}})

      assert errors_on(changeset).availability

      assert {:error, changeset} =
               Planning.create_profile(user, %{
                 availability: Map.put(availability(), "mon", ["brunch"])
               })

      assert errors_on(changeset).availability
    end

    test "normalizes availability order and round-trips through the database", %{user: user} do
      availability = Map.put(availability(), "mon", ["dinner", "breakfast"])

      assert {:ok, profile} = Planning.create_profile(user, %{availability: availability})
      assert profile.availability["mon"] == ["breakfast", "dinner"]

      reloaded = Planning.get_profile(profile.id)
      assert reloaded.availability["mon"] == ["breakfast", "dinner"]

      assert reloaded.availability["tue"] == []
    end

    test "accepts numeric-string time budgets and rejects out-of-range values", %{user: user} do
      budgets = Map.new(Week.days(), fn day -> {day, "30"} end)

      assert {:ok, profile} = Planning.create_profile(user, %{time_budget_minutes: budgets})
      assert Planning.get_profile(profile.id).time_budget_minutes["mon"] == 30

      too_long = Map.new(Week.days(), fn day -> {day, 900} end)

      assert {:error, changeset} =
               Planning.create_profile(user_fixture(), %{time_budget_minutes: too_long})

      assert errors_on(changeset).time_budget_minutes
    end

    test "update_settings rolls back the profile when a tunable is invalid", %{user: user} do
      profile = profile_fixture(user)

      assert {:error, %Ecto.Changeset{} = changeset} =
               Planning.update_settings(
                 profile,
                 %{skill_level: 5},
                 %{dinner: %{protein_variety_min: 99}}
               )

      assert errors_on(changeset).protein_variety_min
      assert Planning.get_profile(profile.id).skill_level == 1
    end

    test "update_settings persists tunables", %{user: user} do
      profile = profile_fixture(user)

      assert {:ok, updated} =
               Planning.update_settings(
                 profile,
                 %{skill_level: 4},
                 %{
                   dinner: %{
                     non_repeat_window_days: 10,
                     protein_variety_min: 3,
                     soup_max_per_month: 2,
                     batch_ok: false,
                     cuisine_max_per_week: "Thai: 2, Indian: 1"
                   }
                 }
               )

      assert updated.skill_level == 4
      tunables = Planning.variety_tunables(updated)
      assert tunables.dinner.non_repeat_window_days == 10
      assert tunables.dinner.protein_variety_min == 3
      refute tunables.dinner.batch_ok
      assert tunables.dinner.cuisine_max_per_week == %{"Thai" => 2, "Indian" => 1}
    end
  end

  describe "planner inputs" do
    test "availability and time budgets are per weekday", %{user: user} do
      profile =
        profile_fixture(user, %{
          availability: %{
            "mon" => ["breakfast"],
            "tue" => [],
            "wed" => [],
            "thu" => [],
            "fri" => [],
            "sat" => ["lunch"],
            "sun" => []
          },
          time_budget_minutes: %{
            "mon" => 20,
            "tue" => 45,
            "wed" => 45,
            "thu" => 45,
            "fri" => 45,
            "sat" => 90,
            "sun" => 45
          }
        })

      monday = Week.date_for(week_start_fixture(), "mon")
      saturday = Week.date_for(week_start_fixture(), "sat")

      assert Planning.available?(profile, monday, :breakfast)
      refute Planning.available?(profile, monday, :dinner)
      refute Planning.available?(profile, Week.date_for(week_start_fixture(), "tue"), :lunch)
      assert Planning.available?(profile, saturday, :lunch)

      assert Planning.time_budget_for(profile, monday) == 20
      assert Planning.time_budget_for(profile, saturday) == 90
      assert Planning.skill_level(profile) == 1
    end

    test "macro targets are disabled without goals", %{user: user} do
      profile = profile_fixture(user)
      assert Planning.macro_targets(profile) == :disabled
    end

    test "macro targets keep planning after nutrition display is turned off" do
      user = user_fixture(%{show_nutrition: true})

      profile =
        profile_fixture(user, %{
          goals_opt_in: true,
          goal: :maintain,
          sex: :male,
          age: 30,
          height_cm: 180,
          weight_kg: 80
        })

      assert {:ok, targets} = Planning.macro_targets(profile)

      {:ok, _user} = Mise.Accounts.update_user_profile(user, %{show_nutrition: false})

      reloaded = Planning.get_profile(profile.id)
      assert {:ok, still} = Planning.macro_targets(reloaded)
      assert Decimal.equal?(still.kcal, targets.kcal)
      refute Planning.goals_visible?(reloaded)
    end

    test "goals can be configured for a user who hides nutrition", %{user: user} do
      refute user.show_nutrition

      assert {:ok, profile} =
               Planning.create_profile(user, %{
                 goals_opt_in: true,
                 goal: :maintain,
                 sex: :male,
                 age: 30,
                 height_cm: 180,
                 weight_kg: 80
               })

      assert {:ok, _targets} = Planning.macro_targets(profile)
      refute Planning.goals_visible?(profile)
    end

    test "derives targets for an opted-in user" do
      user = user_fixture(%{show_nutrition: true})

      profile =
        profile_fixture(user, %{
          goals_opt_in: true,
          goal: :maintain,
          sex: :male,
          age: 30,
          height_cm: 180,
          weight_kg: 80
        })

      assert {:ok, targets} = Planning.macro_targets(profile)
      assert Decimal.equal?(targets.kcal, Decimal.new(2492))
      assert Decimal.equal?(targets.protein_g, Decimal.new("128.0"))
      assert Planning.goals_visible?(profile)
    end

    test "explicit targets win over derived values" do
      user = user_fixture(%{show_nutrition: true})

      profile =
        profile_fixture(user, %{
          goals_opt_in: true,
          goal: :cut,
          target_kcal: 1800,
          target_protein_g: 150,
          target_carbs_g: 180,
          target_fat_g: 55
        })

      assert {:ok, targets} = Planning.macro_targets(profile)
      assert Decimal.equal?(targets.kcal, Decimal.new(1800))
      assert Decimal.equal?(targets.protein_g, Decimal.new(150))
    end

    test "goals without metrics or targets are a validation error" do
      user = user_fixture(%{show_nutrition: true})

      assert {:error, changeset} =
               Planning.create_profile(user, %{goals_opt_in: true, goal: :maintain})

      assert errors_on(changeset).goals_opt_in
    end
  end

  describe "preference statements" do
    test "approval freezes a statement and supersedes the previous one", %{user: user} do
      profile = profile_fixture(user)

      assert {:ok, first} = Planning.approve_preference_statement(profile, user, "First version")
      assert first.approved_at
      assert Planning.current_statement(profile).id == first.id

      assert {:ok, second} =
               Planning.approve_preference_statement(profile, user, "Second version")

      current = Planning.current_statement(profile)
      assert current.id == second.id

      statements = Planning.list_statements(profile)
      assert length(statements) == 2
      assert Enum.find(statements, &(&1.id == first.id)).superseded_at
    end

    test "only the owner may approve", %{user: user} do
      partner = user_fixture()
      profile = profile_fixture(user)

      assert {:error, :forbidden} =
               Planning.approve_preference_statement(profile, partner, "Not mine")

      assert Planning.current_statement(profile) == nil
    end

    test "blank statements are rejected", %{user: user} do
      profile = profile_fixture(user)

      assert {:error, :empty_statement} =
               Planning.approve_preference_statement(profile, user, "   ")
    end

    test "the draft mentions preferences but not nutrition by default", %{user: user} do
      profile =
        profile_fixture(user, %{
          skill_level: 3,
          availability: %{
            "mon" => ["breakfast", "dinner"],
            "tue" => ["breakfast", "dinner"],
            "wed" => ["breakfast", "dinner"],
            "thu" => ["breakfast", "dinner"],
            "fri" => ["breakfast", "dinner"],
            "sat" => ["breakfast", "lunch", "dinner"],
            "sun" => ["breakfast", "lunch", "dinner"]
          }
        })

      draft = Planning.draft_statement(profile)

      assert draft =~ "skill level 3 of 5"
      assert draft =~ "breakfast and dinner on Sun–Sat"
      assert draft =~ "leftovers"
      refute draft =~ "kcal"
      refute draft =~ "protein target"
      refute draft =~ "macros"
    end

    test "statements never carry goal language, and legacy rows are filtered on read" do
      user = user_fixture(%{show_nutrition: true})

      profile =
        profile_fixture(user, %{
          goals_opt_in: true,
          goal: :cut,
          sex: :female,
          age: 35,
          height_cm: 165,
          weight_kg: 60
        })

      draft = Planning.draft_statement(profile)
      refute draft =~ "lose fat"
      refute draft =~ "goal"

      # A statement approved by an earlier version could still contain the clause.
      {:ok, legacy} =
        Planning.approve_preference_statement(
          profile,
          user,
          draft <> " My goal for now is to lose fat."
        )

      assert Planning.renderable_statement(profile, legacy) =~ "lose fat"

      {:ok, _user} = Mise.Accounts.update_user_profile(user, %{show_nutrition: false})

      reloaded = Planning.get_profile(profile.id)
      refute Planning.renderable_statement(reloaded, legacy) =~ "lose fat"
      refute Planning.renderable_statement(reloaded, legacy) =~ "goal"
    end
  end

  describe "cuisine caps" do
    test "parses and formats the form syntax" do
      assert {:ok, caps} = CuisineCaps.parse("Thai: 2, Indian: 1")
      assert caps == %{"Thai" => 2, "Indian" => 1}
      assert CuisineCaps.format(caps) == "Indian: 1, Thai: 2"
      assert CuisineCaps.cap_for(caps, "thai") == 2
      assert CuisineCaps.cap_for(caps, "Peruvian") == nil

      assert :error = CuisineCaps.parse("Thai: lots")
      assert :error = CuisineCaps.parse("no colon here")
    end
  end

  describe "profile struct" do
    test "exposes the enum vocabulary used by the UI" do
      assert Profile.skill_range() == 1..5
      assert Profile.goal_values() == [:maintain, :bulk, :cut]
      assert Profile.leftover_values() == [:cook_own, :eat_leftovers]
    end
  end

  describe "statement rendering" do
    test "stored statements remain faithful while nutrition is visible, even with goals off" do
      user = user_fixture(%{show_nutrition: true})
      profile = profile_fixture(user)

      {:ok, statement} =
        Planning.approve_preference_statement(
          profile,
          user,
          "I like quick dinners. My goal for now is to lose fat."
        )

      assert Planning.renderable_statement(profile, statement) =~ "lose fat"
    end

    test "filters arbitrary nutrition language from legacy statements at read time" do
      user = user_fixture()
      profile = profile_fixture(user)

      {:ok, statement} =
        Planning.approve_preference_statement(
          profile,
          user,
          "I like quick dinners. Aim for 2000 calories and 150g of protein."
        )

      rendered = Planning.renderable_statement(profile, statement)

      assert rendered =~ "quick dinners"
      refute rendered =~ "calories"
      refute Mise.Nutrition.nutrition_language?(rendered)
    end

    test "renders nothing when a legacy statement is entirely nutrition content" do
      user = user_fixture()
      profile = profile_fixture(user)

      {:ok, statement} =
        Planning.approve_preference_statement(
          profile,
          user,
          "Aim for 2000 calories and 150g of protein."
        )

      assert Planning.renderable_statement(profile, statement) == ""
    end
  end

  describe "assumed meals" do
    test "one row per meal type, decimals, and completeness", %{user: user} do
      profile = profile_fixture(user)

      assert {:ok, row} =
               Planning.upsert_fallback_meal(profile, :breakfast, %{
                 name: "Protein shake",
                 kcal: "255",
                 protein_g: "35",
                 carbs_g: "12",
                 fat_g: "7",
                 enabled: true
               })

      assert Decimal.equal?(row.kcal, Decimal.new("255"))
      assert Decimal.equal?(row.protein_g, Decimal.new("35"))

      assert {:ok, updated} =
               Planning.upsert_fallback_meal(profile, :breakfast, %{
                 name: "Bigger shake",
                 kcal: "300",
                 protein_g: "40",
                 carbs_g: "10",
                 fat_g: "8",
                 enabled: true
               })

      assert updated.id == row.id
      assert updated.name == "Bigger shake"
      assert map_size(Planning.fallback_meals(profile)) == 4
      assert map_size(Planning.complete_fallback_meals(profile)) == 1
    end

    test "disabled or incomplete rows do not contribute", %{user: user} do
      profile = profile_fixture(user)

      {:ok, _row} =
        Planning.upsert_fallback_meal(profile, :breakfast, %{
          name: "Shake",
          kcal: "255",
          protein_g: "35",
          carbs_g: "12",
          fat_g: "7",
          enabled: false
        })

      {:ok, _row} =
        Planning.upsert_fallback_meal(profile, :lunch, %{name: "Soup", enabled: true})

      assert Planning.complete_fallback_meals(profile) == %{}
    end

    test "blank numeric fields store nil, not zero", %{user: user} do
      profile = profile_fixture(user)

      {:ok, row} =
        Planning.upsert_fallback_meal(profile, :dinner, %{
          name: "Usual dinner",
          kcal: "",
          protein_g: "",
          carbs_g: "",
          fat_g: "",
          enabled: true
        })

      assert is_nil(row.kcal)
      refute FallbackMeal.complete?(row)
    end

    test "default availability leaves snack planning off", %{user: user} do
      profile = profile_fixture(user)

      refute Planning.available?(profile, ~D[2026-11-23], :snack)

      {:ok, updated} =
        Planning.update_profile(profile, %{
          availability:
            Availability.default()
            |> Map.put("mon", ["breakfast", "lunch", "dinner", "snack"])
        })

      assert Planning.available?(updated, ~D[2026-11-23], :snack)
    end
  end
end

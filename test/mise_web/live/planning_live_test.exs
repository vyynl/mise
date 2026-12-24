defmodule MiseWeb.PlanningLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mise.PlanningFixtures

  alias Mise.Planning
  alias Mise.Week

  @moduletag :capture_log

  test "requires authentication", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/settings/planning")
  end

  test "planning lives under Configure with a Security tab", %{conn: conn} do
    conn = log_in(conn, user_fixture())
    {:ok, view, html} = live(conn, ~p"/settings/planning")

    assert html =~ "Configure"

    assert has_element?(
             view,
             "nav[aria-label='Main'] a[href='/settings/planning'][aria-current='page']"
           )

    assert has_element?(
             view,
             "nav[aria-label='Configure sections'] a[href='/settings/planning'][aria-current='page']"
           )

    assert has_element?(view, "nav[aria-label='Configure sections'] a[href='/settings/security']")
  end

  test "planning tabs wrap and switch sections on narrow screens", %{conn: conn} do
    conn = log_in(conn, user_fixture())
    {:ok, view, html} = live(conn, ~p"/settings/planning")

    assert html =~ "flex flex-wrap"
    refute html =~ "overflow-x-auto"

    for label <- ["Cooking", "Availability", "Variety", "Goals", "Assumed meals", "Preferences"] do
      assert html =~ label
    end

    html = view |> render_click("section", %{"section" => "availability"})
    active = view |> element("button.btn-active[phx-value-section='availability']") |> render()
    assert active =~ "Availability"
    assert html =~ "Which meals do you normally eat"
    assert html =~ "availability-table"
  end

  test "an admin can configure cooking and availability for another member", %{conn: conn} do
    admin = admin_fixture(%{show_nutrition: false})
    member = user_fixture(%{display_name: "Partner"})
    conn = log_in(conn, admin)
    {:ok, view, html} = live(conn, ~p"/settings/planning")

    assert html =~ "Household member"

    html = render_change(view, "select_member", %{"user_id" => to_string(member.id)})

    assert html =~ "Editing another member&#39;s profile" or
             html =~ "Editing another member's profile"

    render_submit(view, "save_profile", %{
      "profile" => %{"skill_level" => "4", "leftover_preference" => "cook_own"},
      "availability" => availability_params(%{"mon" => ["dinner"]}),
      "time_budget" => budget_params(%{"mon" => "25"}),
      "tunables" => tunable_params()
    })

    profile = Planning.get_profile_by_user(member.id)
    assert profile.skill_level == 4
    assert profile.leftover_preference == :cook_own
    assert profile.availability["mon"] == ["dinner"]
    assert profile.time_budget_minutes["mon"] == 25
    assert Planning.get_profile_by_user(admin.id) == nil
  end

  test "a member cannot switch to another member's profile", %{conn: conn} do
    member = user_fixture(%{display_name: "Member"})
    other = user_fixture(%{display_name: "Other"})
    conn = log_in(conn, member)
    {:ok, view, _html} = live(conn, ~p"/settings/planning")

    html = render_change(view, "select_member", %{"user_id" => to_string(other.id)})
    assert html =~ "You can only edit your own profile."
    refute :sys.get_state(view.pid).socket.assigns.selected_user.id == other.id
  end

  test "saves profile fields, availability, budgets and tunables", %{conn: conn} do
    user = user_fixture()
    conn = log_in(conn, user)
    {:ok, view, html} = live(conn, ~p"/settings/planning")

    assert html =~ "Planning profile"

    params = %{
      "profile" => %{"skill_level" => "3", "leftover_preference" => "cook_own"},
      "availability" => availability_params(%{"mon" => ["dinner"]}),
      "time_budget" => budget_params(%{"mon" => "30"}),
      "tunables" =>
        tunable_params(%{
          dinner: %{
            "non_repeat_window_days" => "10",
            "protein_variety_min" => "3",
            "soup_max_per_month" => "2",
            "cuisine_max_per_week" => "Thai: 2",
            "batch_ok" => "false"
          }
        })
    }

    html = render_submit(view, "save_profile", params)
    assert html =~ "Planning profile saved."

    profile = Planning.get_profile_by_user(user.id)
    assert profile.skill_level == 3
    assert profile.leftover_preference == :cook_own
    assert profile.availability["mon"] == ["dinner"]
    assert profile.availability["tue"] == []
    assert profile.time_budget_minutes["mon"] == 30

    assert has_element?(
             view,
             "input[name='availability[mon][dinner]'][checked]"
           )

    refute has_element?(
             view,
             "input[name='availability[mon][breakfast]'][checked]"
           )

    tunables = Planning.variety_tunables(profile)
    assert tunables.dinner.non_repeat_window_days == 10
    assert tunables.dinner.cuisine_max_per_week == %{"Thai" => 2}
    refute tunables.dinner.batch_ok
  end

  test "renders validation errors instead of crashing", %{conn: conn} do
    user = user_fixture()
    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/settings/planning")

    html =
      render_submit(view, "save_profile", %{
        "profile" => %{"skill_level" => "9", "leftover_preference" => "eat_leftovers"},
        "availability" => availability_params(),
        "time_budget" => budget_params(),
        "tunables" => tunable_params()
      })

    assert html =~ "skill_level"

    # The profile is created with defaults, but the rejected value is not stored.
    profile = Planning.get_profile_by_user(user.id)
    assert profile.skill_level == 1
  end

  test "hides the goals block and keeps goal data out of the socket", %{conn: conn} do
    user = user_fixture()
    conn = log_in(conn, user)
    {:ok, view, html} = live(conn, ~p"/settings/planning")

    refute html =~ "Goals (optional)"
    refute html =~ "macro targets"
    refute html =~ ~s(name="profile[goal]")
    refute html =~ ~s(name="profile[weight_kg]")

    # Not merely unrendered: the values are absent from the assigns.
    form = :sys.get_state(view.pid).socket.assigns.form
    assert form.goal == ""
    assert form.sex == ""
    assert is_nil(form.age)
    assert is_nil(form.height_cm)
    assert is_nil(form.weight_kg)
    refute form.goals_opt_in

    # Posting goal fields must not become a hidden write either.
    render_submit(view, "save_profile", %{
      "profile" => %{
        "skill_level" => "2",
        "leftover_preference" => "eat_leftovers",
        "goals_opt_in" => "true",
        "goal" => "cut",
        "sex" => "female",
        "age" => "30",
        "height_cm" => "165",
        "weight_kg" => "60"
      },
      "availability" => availability_params(),
      "time_budget" => budget_params(),
      "tunables" => tunable_params()
    })

    profile = Planning.get_profile_by_user(user.id)
    refute profile.goals_opt_in
    assert is_nil(profile.goal)
    assert Planning.macro_targets(profile) == :disabled

    form = :sys.get_state(view.pid).socket.assigns.form
    assert form.goal == ""
    assert is_nil(form.weight_kg)
  end

  test "keeps goal values out of the socket even when a hidden user has goals", %{conn: conn} do
    user = user_fixture()

    profile =
      profile_fixture(user, %{
        goals_opt_in: true,
        goal: :cut,
        sex: :female,
        age: 35,
        height_cm: 165,
        weight_kg: 60
      })

    assert {:ok, _targets} = Planning.macro_targets(profile)

    conn = log_in(conn, user)
    {:ok, view, html} = live(conn, ~p"/settings/planning")

    refute html =~ "Goals (optional)"
    refute html =~ "profile[height_cm]"
    refute html =~ "profile[weight_kg]"

    assigns = :sys.get_state(view.pid).socket.assigns
    refute Map.has_key?(assigns, :profile)

    form = assigns.form
    assert form.goal == ""
    assert form.sex == ""
    assert is_nil(form.age)
    assert is_nil(form.height_cm)
    assert is_nil(form.weight_kg)
    refute form.goals_opt_in

    # The stored goal keeps feeding the planner silently.
    assert {:ok, _targets} = Planning.macro_targets(Planning.get_profile(profile.id))
  end

  test "shows goals to opted-in users and stores them", %{conn: conn} do
    user = user_fixture(%{show_nutrition: true})
    conn = log_in(conn, user)
    {:ok, view, html} = live(conn, ~p"/settings/planning")

    assert html =~ "Goals (optional)"

    html =
      render_submit(view, "save_profile", %{
        "profile" => %{
          "skill_level" => "4",
          "leftover_preference" => "eat_leftovers",
          "goals_opt_in" => "true",
          "goal" => "maintain",
          "sex" => "male",
          "age" => "30",
          "height_cm" => "180",
          "weight_kg" => "80"
        },
        "availability" => availability_params(),
        "time_budget" => budget_params(),
        "tunables" => tunable_params()
      })

    assert html =~ "Planning profile saved."

    profile = Planning.get_profile_by_user(user.id)
    assert profile.goals_opt_in
    assert {:ok, targets} = Planning.macro_targets(profile)
    assert Decimal.equal?(targets.protein_g, Decimal.new("128.0"))
  end

  test "stores manual daily targets without body metrics", %{conn: conn} do
    user = user_fixture(%{show_nutrition: true})
    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/settings/planning")

    render_submit(view, "save_profile", %{
      "profile" => %{
        "skill_level" => "3",
        "leftover_preference" => "eat_leftovers",
        "goals_opt_in" => "true",
        "target_kcal" => "2200",
        "target_protein_g" => "160",
        "target_carbs_g" => "220",
        "target_fat_g" => "70"
      },
      "availability" => availability_params(),
      "time_budget" => budget_params(),
      "tunables" => tunable_params()
    })

    profile = Planning.get_profile_by_user(user.id)
    assert Decimal.equal?(profile.target_kcal, Decimal.new(2200))
    assert Decimal.equal?(profile.target_protein_g, Decimal.new(160))
    assert {:ok, targets} = Planning.macro_targets(profile)
    assert Decimal.equal?(targets.kcal, Decimal.new(2200))
    assert Decimal.equal?(targets.protein_g, Decimal.new(160))
    assert Decimal.equal?(targets.carbs_g, Decimal.new(220))
    assert Decimal.equal?(targets.fat_g, Decimal.new(70))
  end

  test "composing a draft writes nothing; approval freezes the statement", %{conn: conn} do
    user = user_fixture()
    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/settings/planning")

    render_submit(view, "save_profile", %{
      "profile" => %{"skill_level" => "3", "leftover_preference" => "eat_leftovers"},
      "availability" => availability_params(),
      "time_budget" => budget_params(),
      "tunables" => tunable_params()
    })

    profile = Planning.get_profile_by_user(user.id)
    assert Planning.current_statement(profile) == nil

    html = render_click(view, "compose_statement")
    assert html =~ "skill level 3 of 5"
    assert Planning.current_statement(profile) == nil

    html =
      render_submit(view, "approve_statement", %{
        "statement" => %{"body" => "I like quick dinners and leftovers."}
      })

    assert html =~ "Preference statement frozen."
    assert html =~ "quick dinners and leftovers"
    assert Planning.current_statement(profile).body == "I like quick dinners and leftovers."
  end

  test "a nutrition opt-out after mount hides goals and ignores goal fields", %{conn: conn} do
    user = user_fixture(%{show_nutrition: true})
    conn = log_in(conn, user)
    {:ok, view, html} = live(conn, ~p"/settings/planning")

    assert html =~ "Goals (optional)"

    {:ok, _user} = Mise.Accounts.update_user_profile(user, %{show_nutrition: false})

    html =
      render_submit(view, "save_profile", %{
        "profile" => %{
          "skill_level" => "2",
          "leftover_preference" => "eat_leftovers",
          "goals_opt_in" => "true",
          "goal" => "cut",
          "sex" => "female",
          "age" => "30",
          "height_cm" => "165",
          "weight_kg" => "60"
        },
        "availability" => availability_params(),
        "time_budget" => budget_params(),
        "tunables" => tunable_params()
      })

    assert html =~ "Goal fields were ignored because nutrition display is off."
    refute html =~ "Goals (optional)"

    profile = Planning.get_profile_by_user(user.id)
    assert profile.skill_level == 2
    refute profile.goals_opt_in
  end

  test "a frozen statement loses its goal language after opt-out", %{conn: conn} do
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

    {:ok, _statement} =
      Planning.approve_preference_statement(
        profile,
        user,
        "I like quick dinners. My goal for now is to lose fat."
      )

    conn = log_in(conn, user)
    {:ok, view, html} = live(conn, ~p"/settings/planning")
    assert html =~ "lose fat"

    {:ok, _user} = Mise.Accounts.update_user_profile(user, %{show_nutrition: false})

    html =
      render_submit(view, "save_profile", %{
        "profile" => %{"skill_level" => "2", "leftover_preference" => "eat_leftovers"},
        "availability" => availability_params(),
        "time_budget" => budget_params(),
        "tunables" => tunable_params()
      })

    refute html =~ "lose fat"
    assert html =~ "I like quick dinners."
  end

  test "re-renders when the nutrition flag changes elsewhere", %{conn: conn} do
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

    {:ok, _statement} =
      Planning.approve_preference_statement(
        profile,
        user,
        "I like quick dinners. My goal for now is to lose fat."
      )

    conn = log_in(conn, user)
    {:ok, view, html} = live(conn, ~p"/settings/planning")
    assert html =~ "lose fat"

    {:ok, _user} = Mise.Accounts.update_user_profile(user, %{show_nutrition: false})
    send(view.pid, :nutrition_changed)

    html = render(view)
    refute html =~ "lose fat"
    assert html =~ "I like quick dinners."
    refute html =~ "Goals (optional)"
  end

  test "a revoked session cannot save", %{conn: conn} do
    user = user_fixture()
    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/settings/planning")

    Mise.Repo.delete!(user)

    html =
      render_submit(view, "save_profile", %{
        "profile" => %{"skill_level" => "3", "leftover_preference" => "eat_leftovers"},
        "availability" => availability_params(),
        "time_budget" => budget_params(),
        "tunables" => tunable_params()
      })

    assert html =~ "Sign in to continue."
    assert Planning.list_profiles() == []
  end

  defp availability_params(overrides \\ %{}) do
    Map.new(Week.days(), fn day ->
      meals = Map.get(overrides, day, [])

      values =
        Map.new(Week.slot_type_strings(), fn slot ->
          {slot, if(slot in meals, do: "true", else: "false")}
        end)

      {day, values}
    end)
  end

  defp budget_params(overrides \\ %{}) do
    Map.new(Week.days(), fn day -> {day, Map.get(overrides, day, "45")} end)
  end

  defp tunable_params(overrides \\ %{}) do
    Map.new([:breakfast, :lunch, :dinner], fn meal_type ->
      base = %{
        "non_repeat_window_days" => "7",
        "protein_variety_min" => "2",
        "soup_max_per_month" => "4",
        "cuisine_max_per_week" => "",
        "batch_ok" => "true"
      }

      {Atom.to_string(meal_type), Map.merge(base, Map.get(overrides, meal_type, %{}))}
    end)
  end
end

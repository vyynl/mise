defmodule Mise.ScheduleTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Planner
  alias Mise.Planner.Candidate
  alias Mise.Schedule
  alias Mise.Week

  setup do
    user = user_fixture()
    %{user: user}
  end

  test "expands weekly and biweekly recurring blocks by weekday", %{user: user} do
    monday = ~D[2026-12-21]

    {:ok, weekly} =
      Schedule.create_block(
        %{
          title: "D&D night",
          date: monday,
          starts_at: "18:00",
          ends_at: "21:00",
          repeat_weeks: 1
        },
        user
      )

    {:ok, biweekly} =
      Schedule.create_block(
        %{
          title: "Book club",
          date: Date.add(monday, -1),
          starts_at: "19:00",
          ends_at: "20:30",
          repeat_weeks: 2
        },
        user
      )

    week_one = Schedule.occurrences_for_week(monday)
    week_two = Schedule.occurrences_for_week(Date.add(monday, 7))
    week_three = Schedule.occurrences_for_week(Date.add(monday, 14))

    titles_by_date =
      (week_one ++ week_two ++ week_three)
      |> Enum.group_by(& &1.date, & &1.block.title)

    assert titles_by_date[monday] == ["D&D night"]
    assert titles_by_date[Date.add(monday, 7)] == ["D&D night"]
    assert titles_by_date[Date.add(monday, 13)] == ["Book club"]
    assert titles_by_date[Date.add(monday, 14)] == ["D&D night"]
    refute titles_by_date[Date.add(monday, 6)]
    assert Schedule.blocked_minutes_for_week(monday)[{user.id, monday}] == 180
    assert Schedule.recurrence_label(weekly) == "Every Monday"
    assert Schedule.recurrence_label(biweekly) == "Every 2 weeks on Sunday"
  end

  test "stops repeating at ends_on and supports one-off all-day blocks", %{user: user} do
    monday = ~D[2026-12-21]

    {:ok, _block} =
      Schedule.create_block(
        %{
          title: "Term ends",
          date: monday,
          starts_at: "18:00",
          ends_at: "19:00",
          repeat_weeks: 1,
          ends_on: Date.add(monday, 7)
        },
        user
      )

    {:ok, _all_day} =
      Schedule.create_block(
        %{title: "Trip", date: monday, all_day: "true", ends_on: ""},
        user
      )

    occurrences = Schedule.occurrences_for_week(Date.add(monday, 7))
    titles = Enum.map(occurrences, & &1.block.title)
    assert "Term ends" in titles
    refute "Trip" in titles

    occurrences_two = Schedule.occurrences_for_week(Date.add(monday, 14))
    refute Enum.any?(occurrences_two, &(&1.block.title == "Term ends"))
  end

  test "validates times and repeat frequency", %{user: user} do
    assert {:error, changeset} =
             Schedule.create_block(
               %{title: "Bad time", date: ~D[2026-12-21], starts_at: "20:00", ends_at: "19:00"},
               user
             )

    assert "must be after the start time" in errors_on(changeset).ends_at

    assert {:error, changeset} =
             Schedule.create_block(
               %{title: "Bad repeat", date: ~D[2026-12-21], all_day: true, repeat_weeks: 8},
               user
             )

    assert errors_on(changeset).repeat_weeks != []
  end

  test "planner reduces the blocked cook's dinner budget for that day", %{user: user} do
    seed_ingredients()
    profile = profile_fixture(user)
    plan = week_plan_fixture(%{week_start_date: week_start_fixture(0)})
    monday = Week.date_for(plan.week_start_date, "mon")

    recipe =
      recipe_fixture(
        user,
        %{title: "Long Dinner", servings: 1, prep_minutes: 45, active_minutes: 45},
        ["75 g onion"]
      )

    slot = slot_fixture(plan, user, %{date: monday, slot_type: :dinner, cook_user_id: user.id})

    {:ok, _block} =
      Schedule.create_block(
        %{title: "All day event", date: monday, all_day: true, repeat_weeks: 1},
        user
      )

    candidate = Candidate.from_recipe(recipe, %{est_active_minutes: 45})

    assert {:ok, proposal} =
             Planner.propose(plan,
               pool: [candidate],
               profiles: [profile],
               slots: [slot]
             )

    assert proposal.selection.blocked_groups != []
  end

  test "only the owner or an admin can edit a block", %{user: user} do
    {:ok, block} =
      Schedule.create_block(%{title: "Mine", date: ~D[2026-12-21], all_day: true}, user)

    other = user_fixture()

    assert {:error, :forbidden} =
             Schedule.update_block(block, %{title: "Changed"}, other)

    admin = user_fixture(%{role: :admin})
    assert {:ok, updated} = Schedule.update_block(block, %{title: "Changed"}, admin)
    assert updated.title == "Changed"
  end
end

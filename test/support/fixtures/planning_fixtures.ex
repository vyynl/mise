defmodule Mise.PlanningFixtures do
  @moduledoc "Test fixtures for planning profiles, week plans and slots."

  alias Mise.Planning
  alias Mise.Repo
  alias Mise.Week
  alias Mise.WeekPlans
  alias Mise.WeekPlans.Slot

  @doc "A complete availability map with the given weekday overrides."
  def availability(overrides \\ %{}) do
    base = Map.new(Week.days(), fn day -> {day, []} end)
    Map.merge(base, Map.new(overrides))
  end

  def profile_fixture(user, attrs \\ %{}) do
    {:ok, profile} = Planning.create_profile(user, Map.new(attrs))
    profile
  end

  @doc "The Sunday that starts this week, plus `offset_weeks`."
  def week_start_fixture(offset_weeks \\ 0) do
    Date.utc_today() |> Week.start() |> Date.add(offset_weeks * 7)
  end

  def week_plan_fixture(attrs \\ %{}) do
    attrs = Map.new(attrs)
    week_start = Map.get(attrs, :week_start_date) || week_start_fixture(1)
    {:ok, week_plan} = WeekPlans.create_week_plan(Map.put(attrs, :week_start_date, week_start))
    week_plan
  end

  @doc "A prep session on the plan's start day unless a date is supplied."
  def prep_session_fixture(week_plan, user, attrs \\ %{}) do
    attrs =
      Map.merge(
        %{
          date: week_plan.week_start_date,
          cook_user_id: user.id,
          label: "Prep",
          batch_size: 1
        },
        Map.new(attrs)
      )

    {:ok, prep} = WeekPlans.create_prep_session(week_plan, attrs)
    prep
  end

  def slot_fixture(week_plan, user, attrs \\ %{}) do
    attrs =
      Map.merge(
        %{
          date: week_plan.week_start_date,
          slot_type: :dinner,
          user_id: user.id,
          source: :planned,
          batch_size: 1
        },
        Map.new(attrs)
      )

    {:ok, slot} =
      %Slot{week_plan_id: week_plan.id}
      |> Slot.changeset(attrs, week_plan.week_start_date)
      |> Repo.insert()

    slot
  end
end

defmodule Mise.Week do
  @moduledoc """
  Weekday and slot vocabulary shared by planning, week plans and the solver.

  Weeks are ISO weeks: `week_start_date` is always a Monday, days are keyed
  `mon`..`sun`, and a day is split into the meal slots a household plans for.
  Breakfast, lunch and dinner are always available; `:snack` is an optional
  fourth slot that is off by default (see `Mise.Planning.Availability`). Keys
  are strings because they are stored in JSON maps.
  """

  @days ~w(mon tue wed thu fri sat sun)
  @slot_types [:breakfast, :lunch, :dinner, :snack]
  @long_days ~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday)

  def days, do: @days

  def slot_types, do: @slot_types

  def slot_type_strings, do: Enum.map(@slot_types, &Atom.to_string/1)

  @doc "Canonical short label, e.g. `\"Mon\"`."
  def day_label(day) when day in @days do
    day |> String.capitalize()
  end

  @doc "Canonical long label, e.g. `\"Monday\"`."
  def day_long_label(day) when day in @days do
    Enum.at(@long_days, Enum.find_index(@days, &(&1 == day)))
  end

  def slot_label(:breakfast), do: "Breakfast"
  def slot_label(:lunch), do: "Lunch"
  def slot_label(:dinner), do: "Dinner"
  def slot_label(:snack), do: "Snacks"

  @doc "Meal order inside a day: breakfast 0, lunch 1, dinner 2, snack 3."
  def meal_index(slot_type), do: Enum.find_index(@slot_types, &(&1 == slot_type))

  @doc "The JSON key for a date's weekday."
  def weekday_key(%Date{} = date), do: Enum.at(@days, Date.day_of_week(date) - 1)

  @doc "Normalizes any date to the Monday of its ISO week."
  def monday(%Date{} = date), do: Date.add(date, 1 - Date.day_of_week(date))

  def monday?(%Date{} = date), do: Date.day_of_week(date) == 1

  @doc "The calendar date for a weekday key inside the week starting at `week_start`."
  def date_for(%Date{} = week_start, day) when day in @days do
    Date.add(week_start, Enum.find_index(@days, &(&1 == day)))
  end

  @doc "True when `date` falls inside the ISO week that starts on `week_start`."
  def within_week?(%Date{} = week_start, %Date{} = date) do
    Date.compare(date, week_start) != :lt and
      Date.compare(date, Date.add(week_start, 6)) != :gt
  end

  @doc "The seven dates of the week, Monday first."
  def dates(%Date{} = week_start), do: Enum.map(@days, &date_for(week_start, &1))
end

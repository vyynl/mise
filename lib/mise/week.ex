defmodule Mise.Week do
  @moduledoc """
  Weekday and slot vocabulary shared by planning, week plans and the solver.

  Household weeks start on **Sunday**: `week_start_date` is always a Sunday,
  days are keyed `sun`..`sat` in week order, and a day is split into the meal
  slots a household plans for. Sunday start lets a Sunday prep session feed
  Monday lunch inside the same plan. Breakfast, lunch and dinner are always
  available; `:snack` is an optional fourth slot that is off by default (see
  `Mise.Planning.Availability`). Keys are strings because they are stored in
  JSON maps.
  """

  @days ~w(sun mon tue wed thu fri sat)
  @slot_types [:breakfast, :lunch, :dinner, :snack]
  @long_days ~w(Sunday Monday Tuesday Wednesday Thursday Friday Saturday)

  def days, do: @days

  def slot_types, do: @slot_types

  def slot_type_strings, do: Enum.map(@slot_types, &Atom.to_string/1)

  @doc "Canonical short label, e.g. `\"Sun\"`."
  def day_label(day) when day in @days do
    day |> String.capitalize()
  end

  @doc "Canonical long label, e.g. `\"Sunday\"`."
  def day_long_label(day) when day in @days do
    Enum.at(@long_days, Enum.find_index(@days, &(&1 == day)))
  end

  def slot_label(:breakfast), do: "Breakfast"
  def slot_label(:lunch), do: "Lunch"
  def slot_label(:dinner), do: "Dinner"
  def slot_label(:snack), do: "Snacks"

  @doc "Meal order inside a day: breakfast 0, lunch 1, dinner 2, snack 3."
  def meal_index(slot_type), do: Enum.find_index(@slot_types, &(&1 == slot_type))

  @doc "The JSON key for a date's weekday. Sunday is index 0, Saturday index 6."
  def weekday_key(%Date{} = date), do: Enum.at(@days, rem(Date.day_of_week(date), 7))

  @doc """
  Normalizes any date to the Sunday that starts its household week.

  Sunday belongs to the week it starts; Monday through Saturday belong to the
  preceding Sunday.
  """
  def start(%Date{} = date), do: Date.add(date, -rem(Date.day_of_week(date), 7))

  @doc "True when `date` is a Sunday and can start a household week."
  def start?(%Date{} = date), do: Date.day_of_week(date) == 7

  @doc "The calendar date for a weekday key inside the week starting at `week_start`."
  def date_for(%Date{} = week_start, day) when day in @days do
    Date.add(week_start, Enum.find_index(@days, &(&1 == day)))
  end

  @doc "True when `date` falls inside the Sunday-start week beginning on `week_start`."
  def within_week?(%Date{} = week_start, %Date{} = date) do
    Date.compare(date, week_start) != :lt and
      Date.compare(date, Date.add(week_start, 6)) != :gt
  end

  @doc "The seven dates of the week, Sunday first."
  def dates(%Date{} = week_start), do: Enum.map(@days, &date_for(week_start, &1))
end

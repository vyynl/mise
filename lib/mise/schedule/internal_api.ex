defmodule Mise.Schedule.InternalApi do
  @moduledoc """
  Read-only schedule boundary for the planner and web calendar.
  """

  alias Mise.Schedule

  @doc "Expanded schedule occurrences for a Sunday-start week."
  def occurrences_for_week(week_start),
    do: Schedule.occurrences_for_week(week_start)

  @doc "Blocked minutes keyed by `{user_id, date}` for a week."
  def blocked_minutes_for_week(week_start),
    do: Schedule.blocked_minutes_for_week(week_start)
end

defmodule Mise.Planning.InternalApi do
  @moduledoc """
  Typed boundary for the planner and shopping list.

  Reads only: profiles, tunables, availability, time budgets, macro targets and
  the frozen preference statement. No other context writes these tables, so
  there are no write functions here.
  """

  alias Mise.Planning

  @doc "The user's profile, or nil when they take no planning part."
  def get_profile_by_user(user), do: Planning.get_profile_by_user(user)

  @doc """
  Every profile, ordered by user id.

  Users are not preloaded: resolve names through `Mise.Accounts` rather than
  reading the accounts table from here.
  """
  def list_profiles, do: Planning.list_profiles()

  def availability(profile), do: profile.availability

  @doc "Variety tunables keyed by meal type, with defaults filled in."
  def variety_tunables(profile), do: Planning.variety_tunables(profile)

  def available?(profile, date, slot_type), do: Planning.available?(profile, date, slot_type)

  def time_budget_for(profile, date), do: Planning.time_budget_for(profile, date)

  def skill_level(profile), do: Planning.skill_level(profile)

  @doc """
  Macro targets, or `:disabled`/`:incomplete`.

  Applied silently: the display flag does not disable planning.
  """
  def macro_targets(profile), do: Planning.macro_targets(profile)

  @doc """
  Enabled, complete assumed meals keyed by meal type.

  The planner adds these to a day's intake for meal types that are not planned
  or eaten. They are never rendered outside the owner's nutrition settings.
  """
  def fallback_meals(profile), do: Planning.complete_fallback_meals(profile)

  @doc "The stored statement struct. Not nutrition-filtered; see `current_statement_text/1`."
  def current_statement(profile), do: Planning.current_statement(profile)

  @doc """
  The current statement as safe-to-send text, or nil.

  Model prompts must use this, not the raw struct: it removes goal language when
  the user no longer displays nutrition. Pass `show_nutrition?` to filter for the
  caller's flag; omit it to read the current database flag.
  """
  def current_statement_text(profile, show_nutrition? \\ nil),
    do: Planning.current_statement_text(profile, show_nutrition?)
end

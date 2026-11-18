defmodule Mise.Planning.PreferenceCapture do
  @moduledoc """
  Deterministic composition of the preference statement.

  The conversational capture flow (§4 `preference_capture`) is LLM-assisted
  later, but the statement itself is not model text: it is composed from the
  structured profile fields, so the same profile always yields the same
  statement and every clause is traceable to a setting.

  `compose/2` is pure. Persistence only happens when the user explicitly
  approves the result through `Mise.Planning.approve_preference_statement/4`.
  """

  alias Mise.Planning.Profile
  alias Mise.Week

  @skill_phrases %{
    1 => "basic recipes",
    2 => "simple recipes without much supervision",
    3 => "most weeknight recipes",
    4 => "ambitious recipes",
    5 => "just about anything"
  }

  @goal_phrases %{
    maintain: "maintain my weight",
    bulk: "build muscle",
    cut: "lose fat"
  }

  @doc """
  Composes the frozen-statement candidate.

  `tunables` is the map returned by `Mise.Planning.variety_tunables/1`.

  The statement deliberately contains **no goals or macro language**. Goals live
  in structured fields that the planner reads only while the user has
  `show_nutrition: true`. A frozen sentence like "my goal is to lose fat" would
  survive an opt-out and keep rendering to a user who asked not to see
  nutrition.
  """
  def compose(%Profile{} = profile, tunables) do
    [
      skill_sentence(profile),
      availability_sentence(profile.availability),
      time_sentence(profile.time_budget_minutes),
      leftover_sentence(profile.leftover_preference),
      variety_paragraph(tunables)
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" ")
  end

  @doc """
  Removes the goal clause that older statements may contain.

  The clause is generated from a fixed vocabulary (`@goal_phrases`), so an
  exact match is reliable for statements composed by earlier versions of this
  module.
  """
  def strip_goal_language(body) when is_binary(body) do
    @goal_phrases
    |> Map.values()
    |> Enum.reduce(body, fn phrase, acc ->
      pattern = ~r/\s*My goal for now is to #{Regex.escape(phrase)}\.\s*/u
      Regex.replace(pattern, acc, " ")
    end)
    |> String.trim()
  end

  def strip_goal_language(_body), do: ""

  defp skill_sentence(%Profile{skill_level: level}) do
    phrase = Map.get(@skill_phrases, level, @skill_phrases[1])
    "I'm comfortable cooking #{phrase}, so treat skill level #{level} of 5 as my baseline."
  end

  defp availability_sentence(availability) when is_map(availability) do
    by_meals =
      Week.slot_types()
      |> Enum.map(fn slot -> {slot, days_eating(availability, Atom.to_string(slot))} end)
      |> Enum.reject(fn {_slot, days} -> days == [] end)

    case by_meals do
      [] ->
        "I'm not planning any meals at home at the moment."

      groups ->
        clauses =
          groups
          |> Enum.group_by(fn {_slot, days} -> days end, fn {slot, _days} -> slot end)
          |> Enum.sort_by(fn {days, _slots} -> length(days) end, :desc)
          |> Enum.map(fn {days, slots} ->
            "#{join_meals(slots)} on #{summarize_days(days)}"
          end)

        "At home I eat #{Enum.join(clauses, "; ")}."
    end
  end

  defp availability_sentence(_), do: nil

  defp time_sentence(budgets) when is_map(budgets) do
    clauses =
      budgets
      |> Enum.group_by(fn {_day, minutes} -> minutes end, fn {day, _minutes} -> day end)
      |> Enum.sort_by(fn {minutes, _days} -> minutes end)
      |> Enum.map(fn {minutes, days} -> "#{summarize_days(days)} up to #{minutes} minutes" end)

    case clauses do
      [] -> nil
      _ -> "I can cook for #{Enum.join(clauses, ", ")}."
    end
  end

  defp time_sentence(_), do: nil

  defp leftover_sentence(:cook_own), do: "I'd rather cook something fresh than eat leftovers."
  defp leftover_sentence(:eat_leftovers), do: "I'm glad to eat leftovers the next day."

  defp variety_paragraph(tunables) when is_map(tunables) do
    sentences =
      tunables
      |> group_by_settings()
      |> Enum.map(fn {settings, meals} ->
        case meal_clauses(settings) do
          [] -> nil
          clauses -> "For #{join_meals(meals)}: #{join_clauses(clauses)}."
        end
      end)
      |> Enum.reject(&is_nil/1)

    case sentences do
      [] -> nil
      _ -> Enum.join(sentences, " ")
    end
  end

  defp variety_paragraph(_), do: nil

  defp group_by_settings(tunables) do
    Week.slot_types()
    |> Enum.group_by(fn meal_type -> Map.get(tunables, meal_type, %{}) end)
    |> Enum.sort_by(fn {_settings, meals} ->
      Enum.find_index(Week.slot_types(), &(&1 == hd(meals)))
    end)
  end

  defp meal_clauses(tunables) do
    [
      repeat_clause(tunables[:non_repeat_window_days]),
      protein_clause(tunables[:protein_variety_min]),
      caps_clause(tunables[:cuisine_max_per_week]),
      soup_clause(tunables[:soup_max_per_month]),
      batch_clause(tunables[:batch_ok])
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp repeat_clause(days) when not is_integer(days) or days <= 0, do: nil
  defp repeat_clause(days), do: "no dish repeated within #{days} days"

  defp protein_clause(count) when not is_integer(count) or count <= 0, do: nil
  defp protein_clause(count), do: "at least #{count} different proteins a week"

  defp soup_clause(max) when not is_integer(max) or max >= 31, do: nil
  defp soup_clause(0), do: "no soup"

  defp soup_clause(max), do: "at most #{max} soups a month"

  defp batch_clause(true), do: "batch cooking is welcome"
  defp batch_clause(false), do: "no batch cooking"
  defp batch_clause(_), do: nil

  defp caps_clause(caps) when not is_map(caps) or caps == %{}, do: nil

  defp caps_clause(caps) do
    caps
    |> Enum.sort_by(fn {cuisine, _cap} -> String.downcase(cuisine) end)
    |> Enum.map_join(" and ", fn
      {cuisine, 0} -> "no #{cuisine} meals this week"
      {cuisine, 1} -> "at most 1 #{cuisine} meal a week"
      {cuisine, cap} -> "at most #{cap} #{cuisine} meals a week"
    end)
  end

  defp join_clauses([single]), do: single

  defp join_clauses(clauses) do
    clauses
    |> Enum.drop(-1)
    |> Enum.join(", ")
    |> Kernel.<>(" and ")
    |> Kernel.<>(List.last(clauses))
  end

  defp days_eating(availability, meal) do
    Enum.filter(Week.days(), fn day -> meal in Map.get(availability, day, []) end)
  end

  defp join_meals(slots) do
    labels = slots |> Enum.map(&Week.slot_label/1) |> Enum.map(&String.downcase/1)

    case labels do
      [single] ->
        single

      labels ->
        labels
        |> Enum.drop(-1)
        |> Enum.join(", ")
        |> Kernel.<>(" and ")
        |> Kernel.<>(List.last(labels))
    end
  end

  @doc """
  Compresses weekday keys into a human range: `[\"mon\", ..., \"fri\"]` becomes
  `\"Mon–Fri\"`. Non-consecutive days are comma-separated.
  """
  def summarize_days(days) when is_list(days) do
    days
    |> Enum.filter(&(&1 in Week.days()))
    |> Enum.sort_by(&Enum.find_index(Week.days(), fn day -> day == &1 end))
    |> runs()
    |> Enum.join(", ")
  end

  defp runs([]), do: []

  defp runs([day | rest]) do
    {run, remaining} = take_run([day], rest)
    [run | runs(remaining)]
  end

  defp take_run(group, []) do
    {run_label(group), []}
  end

  defp take_run(group, [day | rest]) do
    if consecutive?(List.last(group), day) do
      take_run(group ++ [day], rest)
    else
      {run_label(group), [day | rest]}
    end
  end

  defp run_label([single]), do: Week.day_label(single)

  defp run_label([first | _] = group),
    do: "#{Week.day_label(first)}–#{Week.day_label(List.last(group))}"

  defp consecutive?(previous, day) do
    Enum.find_index(Week.days(), &(&1 == day)) ==
      Enum.find_index(Week.days(), &(&1 == previous)) + 1
  end
end

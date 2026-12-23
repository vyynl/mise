defmodule Mise.Recipes.CookTimers do
  @moduledoc """
  Finds useful cooking timers in a recipe.

  Suggested timers come from the recipe's prep and cook times plus durations
  written into instruction steps. The cook mode timer panel offers these as
  one-click choices and always allows a custom timer.
  """

  @duration_regex ~r/(\d+(?:\.\d+)?(?:\s*(?:-|\x{2013}|to)\s*\d+(?:\.\d+)?)?)\s*(seconds?|secs?|sec|minutes?|mins?|min|hours?|hrs?|hr)\b/iu

  @doc """
  Returns timer suggestions as `%{label: String.t(), seconds: pos_integer()}`.
  """
  def suggestions(recipe, sections) when is_list(sections) do
    (recipe_timers(recipe) ++ step_timers(sections))
    |> Enum.uniq_by(&{&1.label, &1.seconds})
    |> Enum.take(12)
  end

  def suggestions(_recipe, _sections), do: []

  @doc "Extracts readable duration phrases and their upper-bound seconds from text."
  def extract_durations(text) when is_binary(text) do
    @duration_regex
    |> Regex.scan(text)
    |> Enum.flat_map(fn
      [full | _captures] ->
        case parse_match(full) do
          nil -> []
          seconds -> [{String.trim(full), seconds}]
        end
    end)
  end

  def extract_durations(_text), do: []

  defp recipe_timers(recipe) do
    [
      {"Prep time", Map.get(recipe, :prep_minutes)},
      {"Cook time", Map.get(recipe, :cook_minutes)}
    ]
    |> Enum.flat_map(fn {label, minutes} ->
      if is_integer(minutes) and minutes > 0 do
        [%{label: label, seconds: minutes * 60}]
      else
        []
      end
    end)
  end

  defp step_timers(sections) do
    Enum.flat_map(sections, &section_timers/1)
  end

  defp section_timers(section) do
    section.steps
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {step, step_index} ->
      step.text
      |> extract_durations()
      |> Enum.map(fn {phrase, seconds} ->
        %{label: step_timer_label(section, step_index, phrase), seconds: seconds}
      end)
    end)
  end

  defp step_timer_label(section, step_index, phrase) do
    prefix =
      case section.title do
        title when is_binary(title) and title != "" -> "#{title} step #{step_index}"
        _other -> "Step #{step_index}"
      end

    "#{prefix}: #{phrase}"
  end

  defp parse_match(full) do
    case Regex.run(
           ~r/^\s*(\d+(?:\.\d+)?)(?:\s*(?:-|\x{2013}|to)\s*(\d+(?:\.\d+)?))?\s*([A-Za-z]+)\s*$/iu,
           full
         ) do
      [_, low, high, unit] ->
        value = parse_number(if(high in [nil, ""], do: low, else: high))
        factor = unit_factor(unit)

        if value && factor do
          max(1, round(value * factor))
        end

      _other ->
        nil
    end
  end

  defp parse_number(text) do
    case Float.parse(text) do
      {value, _rest} -> value
      :error -> nil
    end
  end

  defp unit_factor(unit) do
    case String.downcase(unit) do
      value when value in ~w(s sec secs second seconds) -> 1
      value when value in ~w(m min mins minute minutes) -> 60
      value when value in ~w(h hr hrs hour hours) -> 3600
      _other -> nil
    end
  end
end

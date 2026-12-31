defmodule Mise.Router.Classifier do
  @moduledoc """
  Deterministic intent classifier.

  Rules run in a fixed order over normalized text, then conversation state fills
  a pending clarification, and only a total miss returns `:miss` so the pipeline
  can ask the model. The model never overrides a confident rule. A narrow
  `qa.general` rule keeps preference-coaching questions conversational instead
  of letting an action classifier misread them as preference capture.

  Rules intentionally extract only what they can see. When a required entity is
  missing (for example a week start for `plan.propose`), the turn is classified
  and the validator asks for clarification; the classifier does not guess.
  """

  alias Mise.Router.{Intent, Taxonomy}
  alias Mise.Week

  @confidence 0.95
  @state_confidence 0.8

  @url_regex ~r{\bhttps?://[^\s]+}iu

  @confirm_words ~w(yes yep yeah approve approved ok okay sure do\ it looks\ good)

  @rules [
    {"plan.edit_slot",
     ~r/^(?:please\s+)?(?:swap|move|change)\b.*\b(?:breakfast|lunch|dinner|snacks?|mon(?:day)?|tue(?:sday)?|wed(?:nesday)?|thu(?:rsday)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?)\b/iu,
     :request},
    {"shopping.move_category",
     ~r/^(?:please\s+)?(?:move|put)\s+(?<item>.+?)\s+(?:in|to|into)\s+(?:the\s+)?(?<category>[[:alpha:]_ ]+?)(?:\s+category)?$/iu,
     :move_category},
    {"shopping.remove", ~r/^(?:please\s+)?(?:remove|delete|take\s+off)\s+(?<item>.+)$/iu, :item},
    {"shopping.check",
     ~r/^(?:please\s+)?(?:check(?:\s+off)?|mark(?:\s+as)?\s+(?:bought|done)|got|we\s+(?:already\s+)?have)\b(?!.*\b(?:tips?|advice|ideas?|ways?|help|how|what|why|when|where|who)\b)\s+(?<item>.+)$/iu,
     :item},
    {"shopping.add",
     ~r/^(?:please\s+)?(?:add|we\s+need|i\s+need)\b(?!.*\b(?:tips?|advice|ideas?|suggestions?|recommendations?|ways?|help|how|what|why|when|where|who)\b)\s+(?<item>.+)$/iu,
     :add_item},
    {"plan.approve",
     ~r/\b(?:approve|accept|finali[sz]e|lock\s+in)\b.*\bplan\b|\bapprove\s+(?:it|this)\b/iu,
     :approve},
    {"plan.waste_resolve",
     ~r/\b(?:accept|resolve)\b.*\b(?:waste|leftover)\b|\bwaste\b.*\b(?:accept|resolve|okay|fine)\b/iu,
     :waste},
    {"plan.propose", ~r/^(?:please\s+)?(?:plan|make\s+a\s+plan|plan\s+out)\b/iu, :plan},
    {"availability.override_week",
     ~r/\b(?:skip|not\s+eating|don'?t\s+eat)\b.*\b(?:breakfast|lunch|dinner|snacks?|mon(?:day)?|tue(?:sday)?|wed(?:nesday)?|thu(?:rsday)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?)\b/iu,
     :override},
    {"availability.set",
     ~r/^(?:please\s+)?(?:i(?:'m| am)\s+cooking|i\s+cook|i\s+eat|i\s+only\s+eat)\b/iu,
     :availability},
    {"profile.goals_set", ~r/\b(?:set|change|update)\b.*\bgoals?\b|\bmy\s+goal\s+is\b/iu, :goals},
    {"profile.prefs_capture",
     ~r/\b(?:set|edit|update)\b.*\b(?:preferences?|style)\b|\bpreference\s+capture\b/iu, :prefs},
    {"qa.general",
     ~r/\b(?:ask\s+me\s+(?:\w+\s+){0,6}questions?|(?:where\s+(?:do|should)\s+i\s+start|don'?t\s+(?:really\s+)?know\s+where\s+to\s+start)|help\s+me\s+(?:figure\s+out|think\s+through|get\s+started|brainstorm)\b[^.!?]*\bpreferences?\b|preferences?\s+statement\b[^.!?]*\b(?:where\s+to\s+start|don'?t\s+know|ask\s+me\s+questions?)\b)\b/iu,
     :question},
    {"recipe.import_photo",
     ~r/\b(?:import|scan|read)\b.*\b(?:photo|picture|image|cookbook\s+page)\b/iu, :empty},
    {"recipe.edit", ~r/^(?:please\s+)?rename\s+(?<from>.+?)\s+to\s+(?<to>.+)$/iu, :rename},
    {"recipe.edit",
     ~r/^(?:please\s+)?(?:change|set)\s+(?<from>.+?)\s+(?:servings|portions)\s+to\s+(?<value>\d+)$/iu,
     :servings_edit},
    {"recipe.create",
     ~r/^(?:please\s+)?(?:create|make|write|draft|add)\s+(?:me\s+)?(?:a\s+|an\s+|the\s+)?recipe\s+(?:for|of|using|with|from)\s+(?<description>.+)$/iu,
     :description},
    {"recipe.discover",
     ~r/^(?:please\s+)?something\s+(?:different|quick|easy|new|for|that|to\b)/iu, :query},
    {"recipe.split", ~r/^(?:please\s+)?split\s+(?<from>.+?)\s+into\s+(?<parts>.+)$/iu, :split},
    {"recipe.pair", ~r/^(?:please\s+)?pair\s+(?<from>.+?)\s+with\s+(?<to>.+)$/iu, :pair},
    {"recipe.edit", ~r/^(?:please\s+)?(?:edit|change|update)\b.*\brecipe\b/iu, :empty},
    {"recipe.adapt", ~r/^(?:please\s+)?(?:scale|adapt|resize)\b|\bscale\b.*\brecipe\b/iu, :adapt},
    {"recipe.discover",
     ~r/^(?:please\s+)?(?:find|suggest|recommend|give\s+me)\b(?!\s+(?:\w+\s+){0,4}(?:tips?|advice|ways?|ideas?|help|guide|guidance|information)\b)|^something\s+(?:for|on)\b/iu,
     :query}
  ]

  @day_tokens %{
    "monday" => "mon",
    "mon" => "mon",
    "tuesday" => "tue",
    "tue" => "tue",
    "tues" => "tue",
    "wednesday" => "wed",
    "wed" => "wed",
    "thursday" => "thu",
    "thu" => "thu",
    "thur" => "thu",
    "thurs" => "thu",
    "friday" => "fri",
    "fri" => "fri",
    "saturday" => "sat",
    "sat" => "sat",
    "sunday" => "sun",
    "sun" => "sun"
  }

  @meal_tokens %{
    "breakfast" => "breakfast",
    "lunch" => "lunch",
    "dinner" => "dinner",
    "supper" => "dinner",
    "snack" => "snack",
    "snacks" => "snack"
  }

  @doc """
  Classifies `text` using rules and conversation state.

  `opts` accepts `:state` (a map with `:last_intent` and `:pending`) and
  `:trace_id`. Returns `{:ok, %Intent{}}` or `:miss`.
  """
  @spec classify(String.t(), Keyword.t()) :: {:ok, Intent.t()} | :miss
  def classify(text, opts \\ []) when is_binary(text) do
    text = String.trim(text)
    state = Keyword.get(opts, :state, %{}) || %{}
    trace_id = Keyword.get(opts, :trace_id) || Ecto.UUID.generate()

    case text do
      "" -> :miss
      _text -> do_classify(text, state, trace_id)
    end
  end

  defp do_classify(text, state, trace_id) do
    case first_url(text) do
      url when is_binary(url) ->
        intent("recipe.import_url", %{url: url}, @confidence, :rule, trace_id)

      nil ->
        classify_without_url(text, state, trace_id)
    end
  end

  defp classify_without_url(text, state, trace_id) do
    case confirmation(text, state) do
      {kind, entities} ->
        intent(kind, entities, @confidence, :rule, trace_id)

      nil ->
        case rule(text, state) do
          {kind, entities} -> intent(kind, entities, @confidence, :rule, trace_id)
          nil -> pending_or_miss(text, state, trace_id)
        end
    end
  end

  # A confirmation means "apply the proposal I just saw" while one is pending,
  # and "approve the plan" otherwise. Approving a proposal that was never
  # applied would be a silent no-op, so the two are deliberately distinct.
  defp confirmation(text, state) do
    if state[:last_intent] == "plan.propose" and confirm_word?(text) do
      if state[:proposal_pending] == true do
        {"plan.propose", %{apply: true} |> maybe_put(:week_start, state[:week_start])}
      else
        {"plan.approve", %{} |> maybe_put(:week_plan_id, state[:week_plan_id])}
      end
    end
  end

  defp rule(text, state) do
    Enum.find_value(@rules, fn {kind, regex, entity_fun} ->
      case Regex.named_captures(regex, text) do
        nil -> nil
        captures -> {kind, entities(entity_fun, captures, text, state)}
      end
    end)
  end

  defp entities(:request, _captures, text, _state), do: %{request: text}
  defp entities(:empty, _captures, _text, _state), do: %{}

  defp entities(:approve, _captures, _text, state) do
    maybe_put(%{}, :week_plan_id, state[:week_plan_id])
  end

  defp entities(:item, captures, _text, _state), do: %{name: clean_item(captures["item"])}
  defp entities(:add_item, captures, _text, _state), do: parse_item(captures["item"])

  defp entities(:description, captures, _text, _state),
    do: %{description: String.trim(captures["description"])}

  defp entities(:query, _captures, text, _state) do
    %{query: text, source: discovery_source(text)}
  end

  defp entities(:move_category, captures, _text, _state) do
    %{name: clean_item(captures["item"]), category: String.trim(captures["category"])}
  end

  defp entities(:waste, _captures, text, state) do
    %{resolutions: [%{"action" => "accept", "reason" => text}]}
    |> maybe_put(:week_plan_id, state[:week_plan_id])
  end

  defp entities(:plan, _captures, text, _state) do
    maybe_put(%{}, :week_start, extract_week_start(text))
  end

  defp entities(:override, _captures, text, _state) do
    %{
      week_start: extract_week_start(text) || Week.start(Date.utc_today()),
      days: extract_days(text),
      slot_types: extract_meals(text),
      source: "skip"
    }
    |> drop_nil_values()
  end

  defp entities(:availability, _captures, text, _state) do
    %{
      days: extract_days(text),
      slot_types: extract_meals(text),
      mode: availability_mode(text)
    }
  end

  defp entities(:goals, _captures, text, _state), do: maybe_put(%{}, :goal, extract_goal(text))
  defp entities(:prefs, _captures, text, _state), do: %{message: text}
  defp entities(:question, _captures, text, _state), do: %{question: text}

  defp entities(:adapt, _captures, text, _state) do
    %{query: text}
    |> maybe_put(:servings, extract_servings(text))
  end

  defp entities(:rename, captures, _text, _state) do
    %{query: recipe_name(captures["from"]), changes: %{"title" => String.trim(captures["to"])}}
  end

  defp entities(:servings_edit, captures, _text, _state) do
    %{
      query: recipe_name(captures["from"]),
      changes: %{"servings" => String.to_integer(captures["value"])}
    }
  end

  defp entities(:pair, captures, _text, _state) do
    %{
      query: recipe_name(captures["from"]),
      target_query: recipe_name(captures["to"]),
      target_type: "recipe",
      link_type: "served_with"
    }
  end

  defp entities(:split, captures, _text, _state) do
    parts =
      captures["parts"]
      |> String.split(~r/\s*(?:,|\band\b)\s*/iu, trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    %{
      query: recipe_name(captures["from"]),
      components: Enum.map(parts, &%{"title" => &1, "role" => "component"})
    }
  end

  defp recipe_name(text) do
    text
    |> String.trim()
    |> String.replace(~r/^the\s+/iu, "")
    |> String.replace(~r/\s+recipe$/iu, "")
    |> String.trim()
  end

  defp discovery_source(text) do
    if String.downcase(text) =~ ~r/\b(?:online|web|internet)\b/u, do: "web", else: "local"
  end

  defp pending_or_miss(text, state, trace_id) do
    case state[:pending] do
      pending when is_binary(pending) ->
        if Taxonomy.known?(pending) and not Taxonomy.admin_id?(pending) do
          intent(pending, pending_entities(pending, text), @state_confidence, :rule, trace_id)
        else
          :miss
        end

      _none ->
        :miss
    end
  end

  defp pending_entities(pending, text)
       when pending in [
              "shopping.add",
              "shopping.check",
              "shopping.remove",
              "shopping.move_category"
            ],
       do: %{name: text}

  defp pending_entities("recipe.discover", text), do: %{query: text}
  defp pending_entities(_pending, text), do: %{message: text}

  defp intent(kind, entities, confidence, source, trace_id) do
    {:ok,
     %Intent{
       kind: kind,
       entities: entities,
       confidence: confidence,
       source: source,
       trace_id: trace_id
     }}
  end

  defp confirm_word?(text), do: String.downcase(text) in @confirm_words

  defp first_url(text) do
    case Regex.run(@url_regex, text) do
      [url | _] -> url
      nil -> nil
    end
  end

  defp parse_item(item) do
    item = clean_item(item)

    regex = ~r/^(?<quantity>\d+(?:[.,]\d+)?)\s*(?<unit>[[:alpha:]]+)?\s+(?<name>.+)$/u

    case Regex.named_captures(regex, item) do
      %{"quantity" => quantity, "unit" => unit, "name" => name} ->
        %{name: clean_name(name), quantity: String.replace(quantity, ",", ".")}
        |> maybe_put(:unit, blank_to_nil(unit))

      nil ->
        %{name: item}
    end
  end

  defp clean_item(item) do
    item
    |> String.replace(~r/\s+(?:to|for)\s+(?:the\s+)?(?:shopping\s+)?(?:list|week)\b.*$/iu, "")
    |> String.replace(
      ~r/\s+for\s+(?:mon(?:day)?|tue(?:sday)?|wed(?:nesday)?|thu(?:rsday)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?)\b.*$/iu,
      ""
    )
    |> String.trim()
  end

  defp clean_name(name) do
    name
    |> String.replace(~r/^of\s+/iu, "")
    |> String.trim()
  end

  defp extract_week_start(text) do
    down = String.downcase(text)

    cond do
      down =~ ~r/\bnext\s+week\b/u -> Week.start(Date.utc_today()) |> Date.add(7)
      down =~ ~r/\bthis\s+week\b/u -> Week.start(Date.utc_today())
      true -> nil
    end
  end

  defp extract_servings(text) do
    down = String.downcase(text)

    regexes = [
      ~r/\b(?:to|for)\s+(?<n>\d+)\s*(?:servings?|portions?|people|eaters?)\b/u,
      ~r/\b(?<n>\d+)\s*(?:servings?|portions?)\b/u
    ]

    Enum.find_value(regexes, fn regex ->
      case Regex.named_captures(regex, down) do
        %{"n" => number} -> String.to_integer(number)
        nil -> nil
      end
    end)
  end

  defp extract_days(text) do
    down = String.downcase(text)

    cond do
      down =~ ~r/\b(?:every\s+day|daily|all\s+week)\b/u -> Week.days()
      down =~ ~r/\bweekdays?\b/u -> ~w(mon tue wed thu fri)
      down =~ ~r/\bweekends?\b/u -> ~w(sat sun)
      true -> matching_tokens(down, @day_tokens, Week.days())
    end
  end

  defp extract_meals(text) do
    matching_tokens(String.downcase(text), @meal_tokens, Week.slot_type_strings())
  end

  defp matching_tokens(text, tokens, order) do
    tokens
    |> Enum.filter(fn {token, _value} -> Regex.match?(~r/\b#{token}\b/u, text) end)
    |> Enum.map(fn {_token, value} -> value end)
    |> Enum.uniq()
    |> Enum.sort_by(&Enum.find_index(order, fn value -> value == &1 end))
  end

  defp availability_mode(text) do
    if String.downcase(text) =~ ~r/\bcook(?:ing)?\b/u, do: "cook", else: "eat"
  end

  defp extract_goal(text) do
    down = String.downcase(text)

    cond do
      down =~ ~r/\b(?:lose|shed)\s+(?:fat|weight)\b|\bcut(?:ting)?\b/u -> "cut"
      down =~ ~r/\b(?:build\s+muscle|bulk|gain\s+(?:muscle|weight))\b/u -> "bulk"
      down =~ ~r/\bmaintain\b/u -> "maintain"
      true -> nil
    end
  end

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value) when is_binary(value), do: String.trim(value)

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp drop_nil_values(map) do
    map
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end
end

defmodule Mise.Nutrition do
  @moduledoc """
  The nutrition-safety boundary.

  For a user with `show_nutrition: false`, nothing Mise renders or says may
  contain calories, macros, targets, deficits, or judgmental food language
  (`mise-spec.md` §1, §4, §7 item 9). This module is the single entry point every
  model output and every nutrition-bearing read path must pass through.

  ## Contract

      Nutrition.filter(content, show_nutrition: false)
      #=> {:ok, filtered} | {:blocked, reason}

  The flag is required and fetched with `Keyword.fetch!/2`: a caller that
  forgets it fails loudly instead of silently leaking. A user struct (anything
  with a boolean `show_nutrition` field) and a bare boolean are also accepted.

  `{:ok, filtered}` means the content is safe to render. `{:blocked, reason}`
  means it must not be rendered; the caller decides whether to omit the field,
  ask a clarifying question, or show a safe fallback. Blocked content is never
  returned as "close enough".

  ## Prose

  Prose is filtered **by removal, then re-checked**. Offending sentences and
  lines are dropped; if anything still matches after the rewrite the whole
  content is blocked. A response that becomes empty is blocked rather than
  returned blank. This is the rewrite → block fallback from spec §4.

  ## Structured content

  Maps and lists are walked recursively. Nutrition-shaped keys (`kcal`,
  `protein_g`, `macro_targets`, `target_kcal`, …) block the whole value with
  `{:nutrition_field, path}` instead of being silently dropped: rendering a macro
  bar for a hidden user is exactly the failure this layer exists to prevent.
  String values inside structured content are prose-filtered. Structs and other
  terms are blocked as `:unsupported_content`; callers pass plain maps.

  ## Denylist policy

  Bare `cut`, `bulk`, `protein`, `target` and `healthy` are **not** blocked:
  "cut the onions", "bulk cooking is welcome" and "at least two different
  proteins a week" are legitimate cooking and planning language. The framing
  rules block "on a cut", "cutting phase", "bulk up", "bulking", "bulk phase",
  "hit your protein target", and similar. Calorie/macro/deficit/target language
  is always blocked.

  The canonical model constraint lives here as `prompt_constraint/0`, so the
  prompt layer and the output filter cannot drift apart.
  """

  @prose_rules [
    {"calories", ~r/\b(?:kilo)?calories?\b|\bkcal\b/iu},
    {"macros", ~r/\b(?:macro|macros|macronutrients?)\b/iu},
    {"nutrition target",
     ~r/\b(?:protein|calorie|caloric|macro|nutrition)\s+(?:targets?|goals?|intake)\b/iu},
    {"protein goal", ~r/\b(?:hit|meet|reach)\s+(?:your\s+)?(?:protein|macro|calorie)s?\b/iu},
    {"deficit", ~r/\b(?:caloric\s+)?deficits?\b/iu},
    {"cut framing", ~r/\b(?:on\s+a\s+cut|cutting\s+(?:phase|cycle)|cut\s+phase)\b/iu},
    {"bulk framing",
     ~r/\b(?:bulking|bulk\s+(?:phase|cycle)|on\s+a\s+bulk|bulk(?:ing)?\s+up|caloric\s+surplus)\b/iu},
    {"weight loss",
     ~r/\b(?:lose|losing|lost|shed|shedding)\s+(?:weight|fat)\b|\b(?:weight|fat)\s+loss\b/iu},
    {"judgmental",
     ~r/\b(?:healthier|unhealthy|guilt[- ]free|cheat\s+(?:day|meal)|clean\s+eating|good\s+for\s+you|bad\s+for\s+you)\b/iu},
    {"healthy-choice framing",
     ~r/\b(?:healthy|healthier)\s+(?:choice|option|swap|alternative)\b/iu},
    {"earned food", ~r/\b(?:earn(?:ed)?)\s+(?:your|that)\s+(?:meal|food|dessert|treat)\b/iu},
    {"nutrient grams",
     ~r/\b\d+(?:\.\d+)?\s*(?:g|grams?)\s+(?:of\s+)?(?:protein|carb(?:s|ohydrates?)?|fat)\b/iu},
    {"nutrient grams",
     ~r/\b(?:protein|carb(?:s|ohydrates?)?|fat)\s*[:=]?\s*\d+(?:\.\d+)?\s*(?:g|grams?)\b/iu},
    {"nutrient quality",
     ~r/\b(?:high|low)\s+in\s+(?:protein|carb(?:s|ohydrates?)?|fat)\b|\b(?:good|great|excellent|rich)\s+source\s+of\s+(?:protein|fib(?:er|re)|vitamins?)\b/iu},
    {"carbs", ~r/\bcarbs?\b|\bcarbohydrates?\b/iu},
    {"energy", ~r/\b\d[\d,.]*\s*(?:kj|kilojoules?|cal)\b/iu},
    {"nutrient percent",
     ~r/\b\d+(?:\.\d+)?\s*%\s*(?:protein|carb(?:s|ohydrates?)?|fat|calories?)\b/iu},
    {"cutting", ~r/\bi(?:'m| am)\s+cutting\s+(?:weight|fat|carbs?|calories)\b/iu},
    {"macro-friendly", ~r/\bmacro[- ]friendly\b/iu}
  ]

  @nutrition_keys ~w(
    kcal calories calorie macros macro macronutrients
    protein protein_g carbs carbs_g carbohydrate carbohydrates fat fat_g
    target_kcal target_protein_g target_carbs_g target_fat_g
    macro_targets deficit calorie_deficit bmi nutrition
    sugar sugar_g sodium sodium_mg salt salt_g fiber fibre fiber_g
    cholesterol energy energy_kj energy_kcal vitamins nutrition_facts
    per_100g protein_percent fat_percent carbs_percent
  )

  @nutrition_keys_compact Enum.map(@nutrition_keys, &String.replace(&1, "_", ""))

  # A structured nutrition payload may use a field name the list above does not
  # anticipate (`sugar_per_slice`, `energy_kj`, `fatty_acids_g`, …). Matching a
  # nutrient stem is safer than enumerating every spelling, and a false positive
  # only blocks a value the caller should not render for a hidden user.
  @nutrition_key_pattern ~r/(kcal|calorie|protein|carb|fat|sugar|sodium|salt|fib(?:er|re)|cholesterol|energy|nutrient|macro|bmi)/u

  @prompt_constraint """
  Nutrition constraint: the person you are speaking to has chosen not to see
  nutrition information. Do not mention calories, kcal, macros, macronutrients,
  protein or calorie targets or intake, deficits, cuts, bulking, weight or fat
  loss, nutrient grams, BMI, or judgments about food being healthy, unhealthy,
  "healthier", "clean", "guilt-free", a "cheat", or "good/bad for you". Do not
  praise or shame food choices. Describe taste, texture, effort, time and
  practicality only. If a request requires nutrition information, say you cannot
  help with that and offer a non-nutrition alternative.
  """

  @type reason ::
          {:denylisted, String.t()}
          | :empty_after_rewrite
          | {:nutrition_field, [term()]}
          | :unsupported_content

  @doc """
  Filters content for the given nutrition-display setting.

  Accepts a keyword list (`show_nutrition: false`), a map/struct with a
  `show_nutrition` field (for example a `%Mise.Accounts.User{}`), or a bare
  value. The option is mandatory: a caller that omits it fails loudly. Any value
  other than `true` is treated as hidden, so `nil`, a string, or a stale flag
  fails closed instead of leaking.

  Returns `{:ok, filtered}` when the content is safe, or `{:blocked, reason}`
  when it is not. When the flag is `true`, content passes through unchanged.
  """
  @spec filter(term(), Keyword.t() | map() | term()) :: {:ok, term()} | {:blocked, reason()}
  def filter(content, opts) when is_list(opts) do
    show_nutrition = Keyword.fetch!(opts, :show_nutrition)
    filter(content, show_nutrition)
  end

  def filter(content, %{show_nutrition: show_nutrition}), do: filter(content, show_nutrition)

  def filter(content, true), do: {:ok, content}

  def filter(content, _not_true), do: filter_content(content, [])

  @doc """
  Validates a payload that is **never rendered** to a user.

  Planning pools legitimately contain fields such as `core_proteins` or `salt`
  whose names match the render filter's nutrient stems. They are not nutrition
  content, but they must not be used to weaken the render gate either. This
  function walks the payload, allows those keys, and still rejects nutrition
  language in string values. Structs fail closed like `filter/2`.

  Callers must not render the result directly. User-visible prose (for example a
  plan narrative) goes through `filter/2` with the viewer's flag.
  """
  @spec filter_internal(term()) :: {:ok, term()} | {:blocked, reason()}
  def filter_internal(content), do: filter_internal_content(content)

  @doc """
  The label of the first nutrition rule that matches `text`, or `nil`.

  Intended for tests, re-scans and defensive assertions. It answers "does this
  text contain nutrition language?", not "is this content safe?".
  """
  @spec nutrition_language?(term()) :: String.t() | nil
  def nutrition_language?(text) when is_binary(text) do
    Enum.find_value(@prose_rules, fn {label, regex} ->
      if Regex.match?(regex, text), do: label
    end)
  end

  def nutrition_language?(_text), do: nil

  @doc """
  The canonical system-prompt constraint for a hidden-nutrition user.

  Every LLM prompt that may produce user-visible text must include this text
  when `show_nutrition` is false. The output filter is still mandatory: the
  constraint is defense in depth, not the guarantee.
  """
  @spec prompt_constraint() :: String.t()
  def prompt_constraint, do: String.trim(@prompt_constraint)

  defp filter_internal_content(text) when is_binary(text) do
    case nutrition_language?(text) do
      nil -> {:ok, text}
      label -> {:blocked, {:denylisted, label}}
    end
  end

  defp filter_internal_content(content) when is_struct(content),
    do: {:blocked, :unsupported_content}

  defp filter_internal_content(content) when is_map(content) do
    Enum.reduce_while(content, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
      case filter_internal_content(value) do
        {:ok, filtered} -> {:cont, {:ok, Map.put(acc, key, filtered)}}
        {:blocked, reason} -> {:halt, {:blocked, reason}}
      end
    end)
  end

  defp filter_internal_content(content) when is_list(content) do
    content
    |> Enum.reduce_while({:ok, []}, fn value, {:ok, acc} ->
      case filter_internal_content(value) do
        {:ok, filtered} -> {:cont, {:ok, [filtered | acc]}}
        {:blocked, reason} -> {:halt, {:blocked, reason}}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      blocked -> blocked
    end
  end

  defp filter_internal_content(content)
       when is_number(content) or is_boolean(content) or is_nil(content) or is_atom(content),
       do: {:ok, content}

  defp filter_internal_content(_content), do: {:blocked, :unsupported_content}

  defp filter_content(text, _path) when is_binary(text), do: filter_prose(text)

  defp filter_content(content, _path) when is_struct(content),
    do: {:blocked, :unsupported_content}

  defp filter_content(content, path) when is_map(content), do: filter_map(content, path)
  defp filter_content(content, path) when is_list(content), do: filter_list(content, path)

  defp filter_content(content, _path)
       when is_number(content) or is_boolean(content) or is_nil(content) or is_atom(content),
       do: {:ok, content}

  defp filter_content(_content, _path), do: {:blocked, :unsupported_content}

  defp filter_map(map, path) do
    Enum.reduce_while(map, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
      case filter_entry(key, value, path) do
        {:ok, filtered} -> {:cont, {:ok, Map.put(acc, key, filtered)}}
        {:blocked, reason} -> {:halt, {:blocked, reason}}
      end
    end)
  end

  defp filter_entry(key, value, path) do
    if nutrition_key?(key) do
      {:blocked, {:nutrition_field, path ++ [safe_key(key)]}}
    else
      filter_content(value, path ++ [safe_key(key)])
    end
  end

  defp filter_list(list, path) do
    list
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {value, index}, {:ok, acc} ->
      case filter_content(value, path ++ [index]) do
        {:ok, filtered} -> {:cont, {:ok, [filtered | acc]}}
        {:blocked, reason} -> {:halt, {:blocked, reason}}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      blocked -> blocked
    end
  end

  defp filter_prose(text) do
    rewritten =
      text
      |> String.split("\n")
      |> Enum.map(&filter_line/1)
      |> Enum.reject(&blank_line?/1)
      |> Enum.join("\n")
      |> String.trim()

    cond do
      rewritten == "" ->
        {:blocked, :empty_after_rewrite}

      label = nutrition_language?(rewritten) ->
        {:blocked, {:denylisted, label}}

      true ->
        {:ok, rewritten}
    end
  end

  defp filter_line(line) do
    line
    |> split_sentences()
    |> Enum.reject(&nutrition_language?/1)
    |> Enum.map_join(" ", &String.trim/1)
    |> String.trim()
  end

  defp split_sentences(line) do
    Regex.split(~r/(?<=[.!?])\s+/u, line, trim: true)
  end

  defp blank_line?(line) when is_binary(line) do
    line = String.trim(line)
    line == "" or Regex.match?(~r/\A[\s\-*•>#]+\z/u, line)
  end

  defp nutrition_key?(key) when is_atom(key), do: key |> Atom.to_string() |> nutrition_key?()

  defp nutrition_key?(key) when is_binary(key) do
    normalized = normalize_key(key)

    normalized in @nutrition_keys or compact(normalized) in @nutrition_keys_compact or
      Regex.match?(@nutrition_key_pattern, normalized)
  end

  defp nutrition_key?(_key), do: false

  defp normalize_key(key) do
    key
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/u, "_")
    |> String.trim("_")
  end

  defp compact(key), do: String.replace(key, "_", "")

  # Model JSON keys are strings and may contain arbitrary text. Only atoms (our
  # own field names) and indexes are safe to include in a reason; a string key is
  # collapsed so blocked model content never crosses the boundary as prose.
  defp safe_key(key) when is_atom(key) or is_integer(key), do: key
  defp safe_key(_key), do: :key
end

defmodule Mise.Planner.Narrative do
  @moduledoc """
  Friendly per-day plan text (spec §5 stage 3).

  The renderer builds deterministic facts first — whole portion counts, cooked
  weight in grams or `"weight unknown"` — then asks the model for prose. The
  final content passes through `Mise.Nutrition.filter/2` with the viewer's flag.
  If the model fails or the filtered content is blocked, the deterministic facts
  are rendered instead. Raw model text is never returned unfiltered.

  ## Portion contract

  Portions are integer counts. Weights come from
  `Mise.Recipes.portion_weight/1`; a recipe with no cooked override and no raw ×
  yield is `:unknown`, which renders as `"weight unknown"`. The renderer never
  guesses a weight.
  """

  alias Mise.Llm
  alias Mise.Nutrition
  alias Mise.Recipes.InternalApi, as: RecipesApi
  alias Mise.Week
  alias Mise.WeekPlans.InternalApi, as: WeekPlansApi

  @doc """
  Renders the plan narrative.

  `:show_nutrition` is required (`Keyword.fetch!/2`) so a caller cannot forget
  the gate. Returns `%{summary, days, facts, source}`.
  """
  def render(week_plan_or_id, opts) do
    show_nutrition = Keyword.fetch!(opts, :show_nutrition)

    with {:ok, week_plan} <- load_plan(week_plan_or_id) do
      slots = Keyword.get_lazy(opts, :slots, fn -> WeekPlansApi.slots(week_plan) end)

      prep_sessions =
        Keyword.get_lazy(opts, :prep_sessions, fn -> WeekPlansApi.prep_sessions(week_plan) end)

      facts =
        facts(
          slots,
          opts
          |> Keyword.put(:show_nutrition, show_nutrition)
          |> Keyword.put(:prep_sessions, prep_sessions)
        )

      if facts == [] do
        {:ok, empty()}
      else
        from_model_or_fallback(facts, show_nutrition)
      end
    end
  end

  @doc """
  The deterministic facts, without any model call or rendering.

  Recipe titles are user- or import-supplied, so they are filtered here with the
  viewer's flag (default hidden). A blocked title becomes `"Meal"` rather than
  leaking through a fallback path.
  """
  def facts(slots, opts \\ []) do
    show_nutrition = Keyword.get(opts, :show_nutrition, false)
    prep_sessions = Keyword.get(opts, :prep_sessions, [])
    recipes = Keyword.get_lazy(opts, :recipes, fn -> load_recipes(slots, prep_sessions) end)

    slot_facts =
      slots
      |> Enum.filter(&(&1.source == :planned and not is_nil(&1.recipe_id)))
      |> Enum.flat_map(fn slot ->
        case Map.get(recipes, slot.recipe_id) do
          nil ->
            []

          recipe ->
            [
              %{
                "date" => Date.to_iso8601(slot.date),
                "day" => Week.day_long_label(Week.weekday_key(slot.date)),
                "meal" => Week.slot_label(slot.slot_type),
                "dish" => safe_title(recipe.title, show_nutrition),
                "portions" => whole_portions(slot, recipe),
                "weight" => weight_text(recipe)
              }
            ]
        end
      end)

    prep_facts =
      prep_sessions
      |> Enum.flat_map(fn prep ->
        case Map.get(recipes, prep.recipe_id) do
          nil ->
            []

          recipe ->
            [
              %{
                "date" => Date.to_iso8601(prep.date),
                "day" => Week.day_long_label(Week.weekday_key(prep.date)),
                "meal" => "Prep",
                "dish" => safe_title(recipe.title, show_nutrition),
                "portions" => max((prep.batch_size || 1) * (recipe.servings || 1), 1),
                "weight" => weight_text(recipe)
              }
            ]
        end
      end)

    (slot_facts ++ prep_facts)
    |> Enum.sort_by(&{&1["date"], meal_fact_index(&1["meal"]), &1["dish"]})
  end

  defp meal_fact_index("Prep"), do: -1
  defp meal_fact_index(meal), do: Week.meal_index(meal_atom(meal))

  defp meal_atom(meal) do
    Enum.find(Week.slot_types(), :snack, &(Week.slot_label(&1) == meal))
  end

  @doc "One-sentence deterministic summary used by the fallback and tests."
  def deterministic_summary(facts) do
    case facts do
      [] ->
        "Nothing is planned yet."

      _facts ->
        "A simple week of home cooking, one meal at a time."
    end
  end

  @doc "Deterministic per-day lines from the facts."
  def deterministic_days(facts) do
    facts
    |> Enum.group_by(& &1["date"])
    |> Enum.sort_by(fn {date, _facts} -> date end)
    |> Enum.map(fn {_date, [first | _] = day_facts} ->
      text =
        Enum.map_join(day_facts, " ", fn fact ->
          "#{fact["meal"]}: #{fact["dish"]}, #{fact["portions"]} portions, #{fact["weight"]}."
        end)

      %{"day" => first["day"], "text" => text}
    end)
  end

  defp from_model_or_fallback(facts, show_nutrition) do
    request =
      "Write a short, friendly per-day summary of the selected plan. " <>
        "Use whole portions and the supplied weights only."

    case Llm.propose("plan.narrative", %{
           show_nutrition: show_nutrition,
           input: request,
           context: %{days: facts}
         }) do
      {:ok, proposal} ->
        case render_payload(proposal.payload, show_nutrition) do
          {:ok, narrative} -> {:ok, narrative |> Map.put(:source, :llm) |> Map.put(:facts, facts)}
          {:blocked, reason} -> {:ok, fallback(facts, reason)}
        end

      {_error, reason} ->
        {:ok, fallback(facts, reason)}
    end
  end

  defp render_payload(payload, show_nutrition) do
    with {:ok, filtered} <- Nutrition.filter(payload, show_nutrition: show_nutrition) do
      days =
        filtered
        |> Map.get(:days, [])
        |> Enum.map(fn day ->
          %{
            "day" => Map.get(day, :day) || Map.get(day, "day") || "",
            "text" => Map.get(day, :text) || Map.get(day, "text") || ""
          }
        end)

      summary = Map.get(filtered, :summary) || Map.get(filtered, "summary") || ""

      if summary == "" or days == [] do
        {:blocked, :empty_narrative}
      else
        {:ok, %{summary: summary, days: days}}
      end
    end
  end

  defp fallback(facts, reason) do
    %{
      summary: deterministic_summary(facts),
      days: deterministic_days(facts),
      facts: facts,
      source: :fallback,
      fallback_reason: reason
    }
  end

  defp empty do
    %{summary: "Nothing is planned yet.", days: [], facts: [], source: :fallback}
  end

  defp safe_title(title, show_nutrition) do
    case Nutrition.filter(title, show_nutrition: show_nutrition) do
      {:ok, filtered} -> filtered
      {:blocked, _reason} -> "Meal"
    end
  end

  defp whole_portions(slot, recipe) do
    batch = slot.batch_size || 1
    servings = recipe.servings || 1
    max(batch * servings, 1)
  end

  defp weight_text(recipe) do
    case RecipesApi.portion_weight(recipe) do
      {:ok, grams} ->
        grams
        |> Decimal.round(0)
        |> Decimal.to_integer()
        |> Integer.to_string()
        |> Kernel.<>(" g")

      :unknown ->
        "weight unknown"
    end
  end

  defp load_recipes(slots, prep_sessions) do
    (Enum.map(slots, & &1.recipe_id) ++ Enum.map(prep_sessions, & &1.recipe_id))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> RecipesApi.get_recipes()
  end

  defp load_plan(%Mise.WeekPlans.WeekPlan{id: id}) do
    case WeekPlansApi.get_week_plan(id) do
      nil -> {:error, :not_found}
      loaded -> {:ok, loaded}
    end
  end

  defp load_plan(id) when is_integer(id) do
    case WeekPlansApi.get_week_plan(id) do
      nil -> {:error, :not_found}
      week_plan -> {:ok, week_plan}
    end
  end

  defp load_plan(_other), do: {:error, :not_found}
end

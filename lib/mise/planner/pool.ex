defmodule Mise.Planner.Pool do
  @moduledoc """
  Candidate-pool generation (spec §5 stage 1).

  The model tags the local catalog for the week: skill and time estimates,
  cuisine, core proteins and perishable ingredients. It may also name dishes
  that are not in the catalog; those are recorded as `:needs_import` and are not
  selectable because there is no ingredient data to audit.

  Selection never happens here. The pool is input to `Mise.Planner.Solver`.

  ## Internal payload

  Pool output is **never rendered**. It is fetched with
  `Mise.Llm.propose_internal/2`, which uses `Nutrition.filter_internal/1` so
  legitimate planning fields such as `core_proteins` are not blocked. The
  render filter is unchanged.

  ## Degrading without a model

  A model error, clarification or block falls back to a deterministic catalog
  pool with conservative estimates. Planning is then less preference-aware but
  still auditable; an outage does not take the planner down.
  """

  alias Mise.Llm
  alias Mise.Planner.Candidate
  alias Mise.Planning.InternalApi, as: PlanningApi
  alias Mise.Recipes.InternalApi, as: RecipesApi
  alias Mise.Recipes.Recipe
  alias Mise.WeekPlans.InternalApi, as: WeekPlansApi

  defstruct candidates: [], discovered: [], source: :catalog, proposal: nil, fallback: nil

  @type t :: %__MODULE__{
          candidates: [Candidate.t()],
          discovered: [String.t()],
          source: :llm | :catalog,
          proposal: Mise.Llm.Proposal.t() | nil,
          fallback: term() | nil
        }

  @doc """
  Builds the pool for a week plan.

  Options: `:recipes` (test seam), `:slots` (already-loaded slots),
  `:profiles` (already-loaded profiles), `:show_nutrition` (default false).
  """
  def build(week_plan, opts \\ []) do
    recipes = Keyword.get_lazy(opts, :recipes, fn -> RecipesApi.list_recipes() end)
    slots = Keyword.get_lazy(opts, :slots, fn -> WeekPlansApi.slots(week_plan) end)
    profiles = Keyword.get_lazy(opts, :profiles, fn -> PlanningApi.list_profiles() end)
    show_nutrition = Keyword.get(opts, :show_nutrition, false)

    rating_summaries =
      RecipesApi.rating_summaries(Enum.map(recipes, & &1.id), show_nutrition: show_nutrition)

    ctx = %{
      show_nutrition: show_nutrition,
      input: "Select and tag candidates for the week of #{week_plan.week_start_date}.",
      week: week_context(week_plan, slots),
      profiles: profile_context(profiles, show_nutrition),
      recipes: Enum.map(recipes, &recipe_summary(&1, rating_summaries))
    }

    case Llm.propose_internal("plan.pool", ctx) do
      {:ok, proposal} ->
        {:ok, from_proposal(proposal, recipes)}

      other ->
        pool = catalog_pool(recipes)
        {:ok, %{pool | fallback: fallback_reason(other)}}
    end
  end

  @doc "A deterministic pool from the catalog, with no model call."
  def catalog_pool(recipes) do
    %__MODULE__{
      candidates: Enum.map(recipes, &Candidate.from_recipe/1),
      source: :catalog
    }
  end

  defp from_proposal(proposal, recipes) do
    by_id = Map.new(recipes, &{&1.id, &1})
    tagged = proposal.payload[:candidates] || []

    {candidates, _seen} =
      Enum.reduce(tagged, {[], MapSet.new()}, fn tag, {candidates, seen} ->
        recipe_id = Map.get(tag, :recipe_id)
        recipe = Map.get(by_id, recipe_id)

        cond do
          is_nil(recipe) -> {candidates, seen}
          MapSet.member?(seen, recipe_id) -> {candidates, seen}
          true -> {[candidate_from_tag(recipe, tag) | candidates], MapSet.put(seen, recipe_id)}
        end
      end)

    tagged_ids = MapSet.new(candidates, & &1.recipe_id)

    catalog =
      recipes
      |> Enum.reject(&MapSet.member?(tagged_ids, &1.id))
      |> Enum.map(&Candidate.from_recipe/1)

    discovered = discovered(proposal.payload[:discovered])

    %__MODULE__{
      candidates: Enum.reverse(candidates) ++ catalog ++ needs_import(discovered),
      discovered: discovered,
      source: :llm,
      proposal: proposal
    }
  end

  # A discovered dish is visible to the caller but not selectable: it has no
  # local ingredient data to audit until someone imports it.
  defp needs_import(titles) do
    Enum.map(titles, fn title ->
      %Candidate{
        recipe_id: nil,
        recipe: nil,
        title: title,
        role: :entree,
        servings: 1,
        est_skill_required: 1,
        est_time_minutes: 0,
        core_proteins: [],
        perishable_ingredients: [],
        source: :needs_import
      }
    end)
  end

  defp candidate_from_tag(recipe, tag) do
    Candidate.from_recipe(recipe, %{
      title: clean_string(Map.get(tag, :title)),
      role: role(Map.get(tag, :role)),
      cuisine: clean_string(Map.get(tag, :cuisine)),
      est_skill_required: clamp_skill(Map.get(tag, :est_skill_required)),
      est_time_minutes: non_negative(Map.get(tag, :est_time_minutes)),
      core_proteins: strings(Map.get(tag, :core_proteins)),
      perishable_ingredients: list_of_maps(Map.get(tag, :perishable_ingredients)),
      source: :llm
    })
  end

  defp role(value) when is_atom(value) do
    if value in Recipe.roles(), do: value, else: :entree
  end

  defp role(value) when is_binary(value) do
    Enum.find(Recipe.roles(), &(Atom.to_string(&1) == value)) || :entree
  end

  defp role(_value), do: :entree

  defp clamp_skill(value) when is_integer(value) and value >= 1 and value <= 5, do: value
  defp clamp_skill(_value), do: 1

  defp non_negative(value) when is_integer(value) and value >= 0, do: value
  defp non_negative(_value), do: 0

  defp clean_string(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp clean_string(_value), do: nil

  defp strings(values) when is_list(values),
    do:
      values |> Enum.filter(&is_binary/1) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

  defp strings(_values), do: []

  defp list_of_maps(values) when is_list(values), do: Enum.filter(values, &is_map/1)
  defp list_of_maps(_values), do: []

  defp discovered(values) when is_list(values), do: strings(values)
  defp discovered(_values), do: []

  defp recipe_summary(recipe, rating_summaries) do
    base = %{
      recipe_id: recipe.id,
      title: recipe.title,
      role: recipe.role,
      cuisine: recipe.cuisine,
      servings: recipe.servings,
      prep_minutes: recipe.prep_minutes,
      cook_minutes: recipe.cook_minutes,
      active_minutes: Map.get(recipe, :active_minutes),
      last_cooked_on: recipe.last_cooked_on && Date.to_iso8601(recipe.last_cooked_on)
    }

    case Map.get(rating_summaries, recipe.id) do
      %{count: count, average: average} = summary when is_integer(count) and count > 0 ->
        Map.put(base, :rating, %{
          average: average,
          count: count,
          comment_count: summary.comment_count,
          praise_count: summary.praise_count,
          comments: summary.comments
        })

      _none ->
        base
    end
  end

  defp week_context(week_plan, slots) do
    %{
      week_start: Date.to_iso8601(week_plan.week_start_date),
      slots:
        Enum.map(slots, fn slot ->
          %{
            date: Date.to_iso8601(slot.date),
            meal: slot.slot_type,
            eater_id: slot.user_id,
            cook_id: slot.cook_user_id,
            source: slot.source
          }
        end)
    }
  end

  defp profile_context(profiles, show_nutrition) do
    Enum.map(profiles, fn profile ->
      %{
        user_id: profile.user_id,
        skill_level: PlanningApi.skill_level(profile),
        leftover_preference: profile.leftover_preference,
        statement: PlanningApi.current_statement_text(profile, show_nutrition),
        taste_notes:
          RecipesApi.taste_notes_for_user(profile.user_id, show_nutrition: show_nutrition)
      }
    end)
  end

  defp fallback_reason({:blocked, reason}), do: {:blocked, reason}
  defp fallback_reason({:clarify, reason}), do: {:clarify, reason}
  defp fallback_reason({:error, reason}), do: {:error, reason}
end

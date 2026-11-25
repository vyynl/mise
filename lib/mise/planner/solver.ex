defmodule Mise.Planner.Solver do
  @moduledoc """
  Deterministic meal-plan selection: greedy fill, then local search.

  The solver never calls a model. The pool (LLM-tagged or catalog fallback) is
  input; this module only chooses among candidates. Waste is the primary
  objective (`mise-spec.md` §5), and it is measured with `Mise.Planner.Waste`
  against the prospective slots.

  ## Assignment unit

  Slots are per eater, but a household cooks once for a meal. Open `planned`
  slots are grouped by `(date, slot_type)`. For a group the solver either:

    * **cooks**: one member becomes the producer (recipe, cook, batch); the rest
      become `leftover` slots pointing at it; or
    * **eats leftovers**: every member points at an earlier producer, if all of
      them accept leftovers and the producer has capacity.

  The batch size is always `max(1, ceil(eaters / servings))`, where eaters are
  the producer's eater plus every leftover slot that points at it. This is the
  handoff's portion/batch contract; portions are whole numbers.

  ## Search

  Greedy fills groups chronologically. Local search then revisits each group
  with the rest of the plan fixed and keeps any strictly better assignment.
  Both passes compare the same lexicographic score: waste, surplus, macro
  penalty, ingredient overlap, variety, cook time. If the preferred pool still
  wastes, `solve/3` re-runs with the full eligible pool and keeps the better
  result — the spec's "soft fail triggers a wider pool" rule.
  """

  alias Mise.Ingredients.Ingredient
  alias Mise.Planner.{AssumedIntake, Candidate, Macros, Waste}
  alias Mise.Planning
  alias Mise.Planning.InternalApi, as: PlanningApi
  alias Mise.Recipes.InternalApi, as: RecipesApi
  alias Mise.Recipes.Recipe
  alias Mise.Week
  alias Mise.WeekPlans.Slot

  defmodule Selection do
    @moduledoc """
    A proposed assignment. `slot_updates` is what `Mise.WeekPlans` applies;
    `proposed_slots` and `audit` are for the waste panel and tests. Nothing here
    is written until `Mise.Planner.apply/3`.
    """

    @type t :: %__MODULE__{
            slot_updates: %{integer() => map()},
            proposed_slots: [struct()],
            audit: map(),
            groups: [map()],
            blocked_groups: [map()],
            score: tuple(),
            attempts: pos_integer()
          }

    defstruct [
      :slot_updates,
      :proposed_slots,
      :audit,
      :groups,
      :blocked_groups,
      :score,
      attempts: 1
    ]
  end

  @update_fields [:source, :recipe_id, :cook_user_id, :batch_size, :leftover_of_slot_id]

  @doc """
  Selects a plan for `slots` from `candidates`.

  Options: `:profiles`, `:recipes`, `:ingredients` (test seams),
  `:preferred_limit` (first-pass pool size; default 5), `:max_passes` (local
  search bound; default 3). All are optional.
  """
  def solve(slots, candidates, opts \\ []) do
    ctx = context(slots, candidates, opts)
    preferred = preferred_candidates(ctx.candidates, opts)
    first = run(ctx, preferred, opts)

    if retry?(first, preferred, ctx) do
      second = run(ctx, ctx.candidates, opts)

      if selection_rank(second) < selection_rank(first) do
        %{second | attempts: 2}
      else
        %{first | attempts: 2}
      end
    else
      first
    end
  end

  defp selection_rank(%Selection{blocked_groups: blocked, score: score}),
    do: {length(blocked), score}

  defp retry?(%Selection{audit: audit, blocked_groups: blocked}, preferred, ctx) do
    (audit.waste_g > 0 or audit.surplus_portions > 0 or blocked != []) and
      length(preferred) < length(ctx.candidates)
  end

  defp preferred_candidates(candidates, opts) do
    limit = Keyword.get(opts, :preferred_limit) || config(:preferred_candidates, 5)
    if limit > 0, do: Enum.take(candidates, limit), else: candidates
  end

  defp run(ctx, candidates, opts) do
    ctx = load_audit_data(ctx, candidates, opts)

    state = %{
      slots: initial_slots(ctx.slots),
      ctx: ctx,
      candidates: sort_candidates(candidates)
    }

    max_passes = Keyword.get(opts, :max_passes) || config(:max_local_search_passes, 3)
    state = greedy(state, ctx.groups)
    state = local_search(state, ctx.groups, 0, max_passes)

    proposed = state.slots |> Map.values() |> sort_slots()
    audit = Waste.audit(proposed, recipes: ctx.recipes, ingredients: ctx.ingredients)

    %Selection{
      slot_updates: diff(ctx.slots, proposed),
      proposed_slots: proposed,
      audit: audit,
      groups: ctx.groups,
      blocked_groups: blocked_groups(ctx.groups, state.slots),
      score: score(state, ctx)
    }
  end

  # ---------------------------------------------------------------------------
  # Context
  # ---------------------------------------------------------------------------

  defp context(slots, candidates, opts) do
    profiles =
      Keyword.get_lazy(opts, :profiles, fn -> PlanningApi.list_profiles() end)
      |> Enum.map(&override_profile(&1, opts))
      |> Map.new(fn profile -> {profile.user_id, profile} end)

    candidates =
      candidates
      |> Enum.map(&normalize_candidate/1)
      |> Enum.filter(&(&1.source != :needs_import and not is_nil(&1.recipe_id)))

    recipes = recipes_for(slots, candidates, opts)
    targets = targets_by_user(profiles)

    %{
      slots: slots,
      candidates: candidates,
      candidate_by_recipe_id: Map.new(candidates, &{&1.recipe_id, &1}),
      recipes: recipes,
      ingredients: Keyword.get(opts, :ingredients),
      profiles: profiles,
      tunables: tunables_by_profile(profiles),
      macros: nil,
      targets: targets,
      fallbacks: fallbacks_by_user(profiles, targets),
      cook_user_ids: Keyword.get(opts, :cook_user_ids),
      batch_ok: Keyword.get(opts, :batch_ok),
      non_repeat_days: Keyword.get(opts, :non_repeat_days),
      groups: build_groups(slots, profiles)
    }
  end

  # Per-generation overrides from the Plan Next Week panel. They only affect
  # this proposal; nothing is written to the profile.
  defp override_profile(profile, opts) do
    profile
    |> maybe_override(:leftover_preference, opts)
    |> maybe_override_time_budget(opts)
  end

  defp maybe_override(profile, key, opts) do
    case Keyword.get(opts, key) do
      nil -> profile
      value -> Map.put(profile, key, value)
    end
  end

  defp maybe_override_time_budget(profile, opts) do
    case Keyword.get(opts, :max_minutes) do
      minutes when is_integer(minutes) and minutes > 0 ->
        budgets = Map.new(Week.days(), fn day -> {day, minutes} end)
        %{profile | time_budget_minutes: budgets}

      _other ->
        profile
    end
  end

  # Ingredient lines and macros are loaded per pass, not for the whole catalog.
  # The first pass usually considers only `preferred_candidates`; the full load
  # happens only when the solver retries.
  defp load_audit_data(ctx, candidates, opts) do
    provided = Keyword.get(opts, :ingredients)

    recipe_ids =
      (Enum.map(candidates, & &1.recipe_id) ++ Enum.map(ctx.slots, & &1.recipe_id))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    ingredients =
      provided ||
        recipe_ids
        |> Enum.flat_map(fn recipe_id ->
          case Map.fetch(ctx.recipes, recipe_id) do
            {:ok, recipe} -> [{recipe_id, RecipesApi.core_ingredients(recipe)}]
            :error -> []
          end
        end)
        |> Map.new()

    macros =
      ctx.recipes
      |> Map.take(recipe_ids)
      |> macros_by_recipe(ingredients)

    %{ctx | ingredients: ingredients, macros: macros}
  end

  defp normalize_candidate(%Candidate{} = candidate), do: candidate
  defp normalize_candidate(%{} = attributes), do: struct(Candidate, attributes)

  defp recipes_for(slots, candidates, opts) do
    supplied = Keyword.get(opts, :recipes, %{})

    from_candidates =
      candidates
      |> Enum.filter(& &1.recipe)
      |> Map.new(&{&1.recipe_id, &1.recipe})

    slot_recipe_ids =
      slots
      |> Enum.map(& &1.recipe_id)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    loaded =
      slot_recipe_ids
      |> Enum.reject(fn id ->
        Map.has_key?(from_candidates, id) or Map.has_key?(supplied, id)
      end)
      |> Map.new(fn id -> {id, RecipesApi.get_recipe(id)} end)
      |> Enum.reject(fn {_id, recipe} -> is_nil(recipe) end)
      |> Map.new()

    supplied
    |> Map.merge(from_candidates)
    |> Map.merge(loaded)
  end

  defp tunables_by_profile(profiles) do
    Map.new(profiles, fn {user_id, profile} ->
      {user_id, PlanningApi.variety_tunables(profile)}
    end)
  end

  defp targets_by_user(profiles) do
    Map.new(profiles, fn {user_id, profile} -> {user_id, PlanningApi.macro_targets(profile)} end)
  end

  # Assumed meals are read only when goals are enabled, and only complete rows
  # contribute. They are never rendered here; they adjust the day's intake.
  defp fallbacks_by_user(profiles, targets) do
    Map.new(profiles, fn {user_id, profile} ->
      if match?({:ok, _target}, Map.get(targets, user_id)) do
        {user_id, PlanningApi.fallback_meals(profile)}
      else
        {user_id, %{}}
      end
    end)
  end

  defp macros_by_recipe(recipes, ingredients) do
    Map.new(recipes, fn {recipe_id, recipe} ->
      {recipe_id, Macros.for_recipe(recipe, Map.get(ingredients, recipe_id, []))}
    end)
  end

  # ---------------------------------------------------------------------------
  # Groups
  # ---------------------------------------------------------------------------

  defp build_groups(slots, profiles) do
    fixed_leftovers =
      Enum.filter(slots, &(&1.source == :leftover and not is_nil(&1.leftover_of_slot_id)))

    slots
    |> Enum.filter(&(&1.source == :planned))
    |> Enum.group_by(fn slot ->
      {slot.date, slot.slot_type, leftover_preference(profiles, slot.user_id)}
    end)
    |> Enum.map(fn {{date, slot_type, preference}, members} ->
      members = Enum.sort_by(members, & &1.id)
      member_ids = MapSet.new(members, & &1.id)

      consumers =
        Enum.filter(fixed_leftovers, &MapSet.member?(member_ids, &1.leftover_of_slot_id))

      %{
        date: date,
        slot_type: slot_type,
        preference: preference,
        members: members,
        member_ids: member_ids,
        fixed_leftovers: consumers,
        producer: choose_producer(members, consumers),
        must_cook?: consumers != []
      }
    end)
    # `Date` structs compare by day-of-month under term ordering, which breaks
    # across a month boundary. Sort on the ISO string (chronological).
    |> Enum.sort_by(&{Date.to_iso8601(&1.date), Week.meal_index(&1.slot_type), &1.preference})
  end

  defp leftover_preference(profiles, user_id) do
    case Map.get(profiles, user_id) do
      nil -> :eat_leftovers
      profile -> profile.leftover_preference
    end
  end

  defp choose_producer(members, consumers) do
    targets = Enum.map(consumers, & &1.leftover_of_slot_id)

    Enum.find(members, fn member -> Enum.member?(targets, member.id) end) ||
      hd(members)
  end

  # ---------------------------------------------------------------------------
  # Initial state and diff
  # ---------------------------------------------------------------------------

  defp initial_slots(slots) do
    Map.new(slots, fn slot ->
      slot =
        if slot.source == :planned do
          %{
            slot
            | recipe_id: nil,
              batch_size: 1,
              leftover_of_slot_id: nil
          }
        else
          slot
        end

      {slot.id, slot}
    end)
  end

  defp diff(original, proposed) do
    originals = Map.new(original, &{&1.id, &1})

    proposed
    |> Enum.reduce(%{}, fn slot, acc ->
      changes = changes_for(Map.fetch!(originals, slot.id), slot)
      if changes == %{}, do: acc, else: Map.put(acc, slot.id, changes)
    end)
  end

  defp changes_for(before, slot) do
    Enum.reduce(@update_fields, %{}, fn field, changes ->
      if Map.get(before, field) == Map.get(slot, field) do
        changes
      else
        Map.put(changes, field, Map.get(slot, field))
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # Greedy and local search
  # ---------------------------------------------------------------------------

  defp greedy(state, groups) do
    Enum.reduce(groups, state, fn group, state ->
      case best_action(state, group, :assign) do
        {:ok, next} -> next
        :none -> state
      end
    end)
  end

  defp local_search(state, _groups, pass, max) when pass >= max, do: state

  defp local_search(state, groups, pass, max) do
    {state, improved?} =
      Enum.reduce(groups, {state, false}, fn group, {state, improved?} ->
        case best_action(state, group, :improve) do
          {:ok, next} -> {next, true}
          :none -> {state, improved?}
        end
      end)

    if improved?, do: local_search(state, groups, pass + 1, max), else: state
  end

  defp best_action(state, group, mode) do
    floor = score(state, state.ctx)
    actions = actions(state, group)

    actions
    |> Enum.reduce(nil, fn action, best -> consider_action(state, action, best) end)
    |> case do
      nil -> :none
      {score, next} -> acceptable(mode, score, floor, next)
    end
  end

  defp consider_action(state, action, best) do
    case apply_action(state, action) do
      {:ok, next} -> better(best, score(next, state.ctx), next)
      :error -> best
    end
  end

  defp better(nil, score, next), do: {score, next}

  defp better({best_score, _next} = best, score, next),
    do: if(score < best_score, do: {score, next}, else: best)

  defp acceptable(:assign, _score, _floor, next), do: {:ok, next}
  defp acceptable(:improve, score, floor, next) when score < floor, do: {:ok, next}
  defp acceptable(:improve, _score, _floor, _next), do: :none

  # ---------------------------------------------------------------------------
  # Actions
  # ---------------------------------------------------------------------------

  defp actions(state, group) do
    cook_actions(state, group) ++ leftover_actions(state, group)
  end

  defp cook_actions(state, group) do
    state.candidates
    |> Enum.flat_map(fn candidate ->
      with :ok <- role_ok(candidate, group),
           {:ok, cook_user_id} <- pick_cook(state, group, candidate),
           true <- eligible?(state, group, candidate),
           true <- batch_allowed?(state, group, candidate) do
        [%{type: :cook, group: group, candidate: candidate, cook_user_id: cook_user_id}]
      else
        _ -> []
      end
    end)
  end

  defp leftover_actions(state, group) do
    if must_cook?(state, group) or not leftover_ok?(state, group) do
      []
    else
      state.slots
      |> Map.values()
      |> Enum.filter(fn slot ->
        slot.source == :planned and not is_nil(slot.recipe_id) and
          not MapSet.member?(group.member_ids, slot.id) and
          earlier_meal?(slot, group)
      end)
      |> Enum.sort_by(& &1.id)
      |> Enum.filter(fn producer -> leftover_capacity?(state, group, producer) end)
      |> Enum.map(fn producer -> %{type: :leftover, group: group, producer_id: producer.id} end)
    end
  end

  defp earlier_meal?(producer, group) do
    case Date.compare(producer.date, group.date) do
      :lt -> true
      :eq -> Week.meal_index(producer.slot_type) <= Week.meal_index(group.slot_type)
      :gt -> false
    end
  end

  defp must_cook?(state, group) do
    group.must_cook? or
      Enum.any?(state.slots, fn {_id, slot} ->
        slot.source == :leftover and MapSet.member?(group.member_ids, slot.leftover_of_slot_id)
      end)
  end

  defp leftover_ok?(state, group) do
    Enum.all?(group.members, fn member ->
      case Map.get(state.ctx.profiles, member.user_id) do
        nil -> true
        profile -> profile.leftover_preference == :eat_leftovers
      end
    end)
  end

  defp leftover_capacity?(state, group, producer) do
    recipe = Map.get(state.ctx.recipes, producer.recipe_id)
    candidate = Map.get(state.ctx.candidate_by_recipe_id, producer.recipe_id)
    servings = if recipe, do: recipe.servings || 1, else: 1
    eaters = eaters_for(state.slots, producer.id)
    batch = batch_for(eaters + length(group.members), servings)

    recipe != nil and
      cuisine_ok?(state, group, recipe.cuisine) and
      soup_ok?(state, group, candidate) and
      batch <= max_batch_size() and
      batch_ok_for_eaters?(state, producer, batch, Enum.map(group.members, & &1.user_id))
  end

  # ---------------------------------------------------------------------------
  # Eligibility
  # ---------------------------------------------------------------------------

  defp role_ok(%Candidate{recipe: %Recipe{} = recipe}, group) do
    if RecipesApi.slot_compatible?(recipe, group.slot_type), do: :ok, else: :error
  end

  defp role_ok(_candidate, _group), do: :error

  defp pick_cook(state, group, candidate) do
    existing =
      group.members
      |> Enum.map(& &1.cook_user_id)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    case existing do
      [cook_id | _rest] -> existing_cook(state, group, candidate, cook_id)
      [] -> default_cook(state, group, candidate)
    end
  end

  defp existing_cook(state, group, candidate, cook_id) do
    with true <- cook_allowed?(state.ctx, cook_id),
         %{} = profile <- Map.get(state.ctx.profiles, cook_id),
         true <- can_cook?(profile, group.date, candidate) do
      {:ok, cook_id}
    else
      _other -> :error
    end
  end

  defp default_cook(state, group, candidate) do
    group.members
    |> Enum.map(& &1.user_id)
    |> Enum.uniq()
    |> Enum.filter(&cook_allowed?(state.ctx, &1))
    |> Enum.flat_map(&profile_choice(state, &1))
    |> Enum.sort_by(fn {user_id, _profile, skill} -> {-skill, user_id} end)
    |> Enum.find_value(:error, fn {user_id, profile, _skill} ->
      if can_cook?(profile, group.date, candidate), do: {:ok, user_id}
    end)
  end

  defp cook_allowed?(%{cook_user_ids: nil}, _user_id), do: true
  defp cook_allowed?(%{cook_user_ids: ids}, user_id), do: user_id in ids

  defp profile_choice(state, user_id) do
    case Map.get(state.ctx.profiles, user_id) do
      nil -> []
      profile -> [{user_id, profile, PlanningApi.skill_level(profile)}]
    end
  end

  defp can_cook?(profile, date, candidate) do
    PlanningApi.skill_level(profile) >= candidate.est_skill_required and
      PlanningApi.time_budget_for(profile, date) >= candidate.est_time_minutes
  end

  defp eligible?(state, group, candidate) do
    non_repeat_ok?(state, group, candidate) and
      cuisine_cap_ok?(state, group, candidate) and
      soup_cap_ok?(state, group, candidate)
  end

  defp non_repeat_ok?(_state, _group, %{recipe_id: nil}), do: true

  defp non_repeat_ok?(state, group, candidate),
    do: recipe_repeat_ok?(state, group, candidate.recipe_id)

  defp recipe_repeat_ok?(state, group, recipe_id) do
    Enum.all?(group.members, fn member ->
      window =
        state.ctx.non_repeat_days ||
          tunable(state.ctx, member.user_id, group.slot_type).non_repeat_window_days

      window == 0 or
        not Enum.any?(eaten_slots(state, member.user_id, group.slot_type), fn slot ->
          eaten_recipe_id(state, slot) == recipe_id and
            abs(Date.diff(slot.date, group.date)) < window
        end)
    end)
  end

  defp cuisine_cap_ok?(_state, _group, %{cuisine: nil}), do: true
  defp cuisine_cap_ok?(_state, _group, %{cuisine: ""}), do: true

  defp cuisine_cap_ok?(state, group, candidate),
    do: cuisine_ok?(state, group, candidate.cuisine)

  defp cuisine_ok?(_state, _group, cuisine) when cuisine in [nil, ""], do: true

  defp cuisine_ok?(state, group, cuisine) do
    Enum.all?(group.members, fn member ->
      cap =
        Map.get(tunable(state.ctx, member.user_id, group.slot_type).cuisine_max_per_week, cuisine)

      is_nil(cap) or
        Enum.count(eaten_slots(state, member.user_id, group.slot_type), fn slot ->
          recipe = Map.get(state.ctx.recipes, eaten_recipe_id(state, slot))
          recipe && same_cuisine?(recipe.cuisine, cuisine)
        end) < cap
    end)
  end

  defp soup_cap_ok?(state, group, candidate), do: soup_ok?(state, group, candidate)

  defp soup_ok?(_state, _group, nil), do: true

  defp soup_ok?(state, group, candidate) do
    not soup?(candidate) or
      Enum.all?(group.members, &soup_cap_for_member?(state, group, &1))
  end

  defp soup_cap_for_member?(state, group, member) do
    cap = tunable(state.ctx, member.user_id, group.slot_type).soup_max_per_month

    count =
      Enum.count(eaten_slots(state, member.user_id, group.slot_type), &soup_slot?(state, &1))

    count < cap
  end

  defp soup_slot?(state, slot) do
    case Map.get(state.ctx.candidate_by_recipe_id, eaten_recipe_id(state, slot)) do
      nil -> false
      candidate -> soup?(candidate)
    end
  end

  defp same_cuisine?(nil, _cuisine), do: false

  defp same_cuisine?(left, right),
    do: String.downcase(to_string(left)) == String.downcase(to_string(right))

  defp soup?(candidate) do
    text = "#{candidate.title} #{candidate.cuisine}"

    Regex.match?(~r/\b(soup|stew|chowder|broth|bisque)\b/iu, text)
  end

  defp eaten_slots(state, user_id, slot_type) do
    state.slots
    |> Map.values()
    |> Enum.filter(&(&1.user_id == user_id and &1.slot_type == slot_type))
  end

  defp eaten_recipe_id(state, slot) do
    cond do
      slot.source == :planned -> slot.recipe_id
      slot.source == :leftover -> producer_recipe_id(state, slot.leftover_of_slot_id)
      true -> nil
    end
  end

  defp producer_recipe_id(_state, nil), do: nil

  defp producer_recipe_id(state, slot_id) do
    case Map.get(state.slots, slot_id) do
      nil -> nil
      producer -> producer.recipe_id
    end
  end

  defp tunable(ctx, user_id, slot_type) do
    ctx.tunables
    |> Map.get(user_id, %{})
    |> Map.get(slot_type, Planning.Profile.tunable_defaults(slot_type))
  end

  defp batch_allowed?(state, group, candidate) do
    servings = max(candidate.servings, 1)
    eaters = length(group.members) + length(group.fixed_leftovers)
    batch = batch_for(eaters, servings)
    batch <= max_batch_size() and batch_ok_for_group?(state, group, batch)
  end

  defp batch_ok_for_group?(state, group, batch) do
    batch <= 1 or
      (state.ctx.batch_ok != false and
         Enum.all?(group.members, fn member ->
           tunable(state.ctx, member.user_id, group.slot_type).batch_ok != false
         end))
  end

  defp batch_ok_for_eaters?(state, producer, batch, extra_user_ids \\ []) do
    batch <= 1 or
      (state.ctx.batch_ok != false and
         (producer_eaters(state.slots, producer.id) ++ extra_user_ids)
         |> Enum.uniq()
         |> Enum.all?(fn user_id ->
           case Map.get(state.ctx.profiles, user_id) do
             nil -> true
             _profile -> producer_batch_ok?(state, user_id, producer.slot_type)
           end
         end))
  end

  defp producer_batch_ok?(state, user_id, slot_type),
    do: tunable(state.ctx, user_id, slot_type).batch_ok != false

  defp producer_eaters(slots, producer_id) do
    consumers =
      slots
      |> Map.values()
      |> Enum.filter(&(&1.source == :leftover and &1.leftover_of_slot_id == producer_id))
      |> Enum.map(& &1.user_id)

    producer = Enum.find_value(slots, fn {_id, slot} -> if slot.id == producer_id, do: slot end)

    [producer && producer.user_id | consumers]
    |> Enum.reject(&is_nil/1)
  end

  defp eaters_for(slots, producer_id), do: length(producer_eaters(slots, producer_id))

  defp batch_for(eaters, servings), do: max(1, ceil_div(eaters, servings))

  defp ceil_div(numerator, denominator), do: div(numerator + denominator - 1, denominator)

  defp max_batch_size, do: Slot.max_batch_size()

  # ---------------------------------------------------------------------------
  # Apply an action
  # ---------------------------------------------------------------------------

  defp apply_action(state, %{type: :cook, group: group, candidate: candidate} = action) do
    producer_id = group.producer.id

    state =
      Enum.reduce(group.members, state, fn member, state ->
        changes =
          if member.id == producer_id do
            %{
              source: :planned,
              recipe_id: candidate.recipe_id,
              cook_user_id: action.cook_user_id,
              leftover_of_slot_id: nil,
              batch_size: 1
            }
          else
            %{
              source: :leftover,
              recipe_id: nil,
              cook_user_id: nil,
              leftover_of_slot_id: producer_id,
              batch_size: 1
            }
          end

        put_slot(state, member.id, changes)
      end)

    state =
      state.slots
      |> Map.values()
      |> Enum.filter(
        &(&1.source == :leftover and MapSet.member?(group.member_ids, &1.leftover_of_slot_id))
      )
      |> Enum.reduce(state, fn slot, state ->
        put_slot(state, slot.id, %{leftover_of_slot_id: producer_id})
      end)

    normalize_batches(state)
  end

  defp apply_action(state, %{type: :leftover, group: group, producer_id: producer_id}) do
    state =
      Enum.reduce(group.members, state, fn member, state ->
        put_slot(state, member.id, %{
          source: :leftover,
          recipe_id: nil,
          cook_user_id: nil,
          leftover_of_slot_id: producer_id,
          batch_size: 1
        })
      end)

    normalize_batches(state)
  end

  defp put_slot(state, slot_id, changes) do
    slots = Map.update!(state.slots, slot_id, fn slot -> struct(slot, changes) end)
    %{state | slots: slots}
  end

  defp normalize_batches(state) do
    state.slots
    |> Map.values()
    |> Enum.filter(&(&1.source == :planned and not is_nil(&1.recipe_id)))
    |> Enum.reduce_while({:ok, state}, fn producer, {:ok, state} ->
      recipe = Map.get(state.ctx.recipes, producer.recipe_id)
      servings = if recipe, do: recipe.servings || 1, else: 1
      eaters = eaters_for(state.slots, producer.id)
      batch = batch_for(eaters, servings)

      cond do
        batch > max_batch_size() ->
          {:halt, :error}

        not batch_ok_for_eaters?(state, producer, batch) ->
          {:halt, :error}

        true ->
          {:cont, {:ok, put_slot(state, producer.id, %{batch_size: batch})}}
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # Scoring
  # ---------------------------------------------------------------------------

  defp score(state, ctx) do
    audit =
      Waste.audit(Map.values(state.slots), recipes: ctx.recipes, ingredients: ctx.ingredients)

    {
      audit.waste_g,
      audit.surplus_portions,
      macro_penalty(state, ctx),
      -overlap(state, ctx),
      protein_variety_shortfall(state, ctx),
      -protein_variety(state, ctx),
      total_minutes(state, ctx)
    }
  end

  defp macro_penalty(state, ctx) do
    ctx.targets
    |> Enum.reduce(0, fn {user_id, targets}, acc ->
      case targets do
        {:ok, target} -> acc + user_day_penalty(state, ctx, user_id, target)
        _none -> acc
      end
    end)
  end

  defp user_day_penalty(state, ctx, user_id, target) do
    state.slots
    |> Map.values()
    |> Enum.filter(&(&1.user_id == user_id))
    |> Enum.group_by(& &1.date)
    |> Enum.reduce(0, fn {_date, slots}, acc ->
      acc + day_penalty(state, ctx, slots, target, user_id)
    end)
  end

  # Intake = eaten recipe macros + assumed meals for meal types that produced no
  # recipe (skipped or absent). A planned meal suppresses its fallback as soon
  # as the solver assigns a recipe, so nothing is double-counted. Breakfast,
  # lunch and dinner are judged per meal; snacks are replaced by a real snack.
  defp day_penalty(state, ctx, slots, target, user_id) do
    {actual, consumed} =
      Enum.reduce(slots, {%{kcal: 0.0, protein_g: 0.0}, MapSet.new()}, fn slot, {acc, eaten} ->
        case eaten_recipe_id(state, slot) do
          nil ->
            {acc, eaten}

          recipe_id ->
            {add_slot_macros(acc, Map.get(ctx.macros, recipe_id)),
             MapSet.put(eaten, slot.slot_type)}
        end
      end)

    assumed =
      AssumedIntake.for_day(consumed, Map.get(ctx.fallbacks, user_id, %{}))

    total_kcal = actual.kcal + assumed.macros.kcal
    total_protein = actual.protein_g + assumed.macros.protein_g

    target_kcal = Decimal.to_float(target.kcal)
    target_protein = Decimal.to_float(target.protein_g)
    protein_shortfall = max(target_protein - total_protein, 0.0)

    kcal_deviation =
      if target_kcal > 0, do: abs(total_kcal - target_kcal) / target_kcal, else: 0.0

    round(protein_shortfall) * 100 + round(kcal_deviation * 100)
  end

  defp add_slot_macros(acc, nil), do: acc

  defp add_slot_macros(acc, macros) do
    %{kcal: acc.kcal + macros.kcal, protein_g: acc.protein_g + macros.protein_g}
  end

  defp overlap(state, ctx) do
    recipe_ids =
      state.slots
      |> Map.values()
      |> Enum.filter(&(&1.source == :planned and not is_nil(&1.recipe_id)))
      |> Enum.map(& &1.recipe_id)
      |> Enum.uniq()

    recipe_ids
    |> Enum.flat_map(fn recipe_id ->
      ctx.ingredients
      |> Map.get(recipe_id, [])
      |> Enum.map(fn line -> line.ingredient && line.ingredient.id end)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.map(&{&1, recipe_id})
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.reduce(0, fn {_ingredient_id, recipes}, acc ->
      acc + max(length(Enum.uniq(recipes)) - 1, 0)
    end)
  end

  defp protein_variety_shortfall(state, ctx) do
    state.slots
    |> Map.values()
    |> Enum.group_by(&{&1.user_id, &1.slot_type})
    |> Enum.reduce(0, fn {{user_id, slot_type}, slots}, acc ->
      minimum = effective_protein_minimum(ctx, user_id, slot_type)

      distinct =
        slots
        |> Enum.flat_map(fn slot -> proteins_for(state, ctx, eaten_recipe_id(state, slot)) end)
        |> Enum.uniq()
        |> length()

      acc + max(minimum - distinct, 0)
    end)
  end

  defp effective_protein_minimum(ctx, user_id, slot_type) do
    planned =
      Enum.count(ctx.groups, fn group ->
        group.slot_type == slot_type and Enum.any?(group.members, &(&1.user_id == user_id))
      end)

    min(tunable(ctx, user_id, slot_type).protein_variety_min, planned)
  end

  defp protein_variety(state, ctx) do
    state.slots
    |> Map.values()
    |> Enum.group_by(&{&1.user_id, &1.slot_type})
    |> Enum.reduce(0, fn {{_user_id, _slot_type}, slots}, acc ->
      proteins =
        slots
        |> Enum.flat_map(fn slot -> proteins_for(state, ctx, eaten_recipe_id(state, slot)) end)
        |> Enum.uniq()

      acc + length(proteins)
    end)
  end

  defp proteins_for(_state, _ctx, nil), do: []

  defp proteins_for(_state, ctx, recipe_id) do
    case Map.get(ctx.candidate_by_recipe_id, recipe_id) do
      %Candidate{core_proteins: [_ | _] = proteins} ->
        proteins

      _candidate ->
        ctx.ingredients
        |> Map.get(recipe_id, [])
        |> Enum.flat_map(fn line ->
          case line.ingredient do
            %Ingredient{category: category, canonical_name: name}
            when category in [:meat, :cold] ->
              [name]

            _other ->
              []
          end
        end)
    end
  end

  defp total_minutes(state, ctx) do
    state.slots
    |> Map.values()
    |> Enum.filter(&(&1.source == :planned and not is_nil(&1.recipe_id)))
    |> Enum.reduce(0, fn slot, acc ->
      case Map.get(ctx.candidate_by_recipe_id, slot.recipe_id) do
        nil -> acc
        candidate -> acc + candidate.est_time_minutes * (slot.batch_size || 1)
      end
    end)
  end

  # A group is blocked only when one of its members has neither a recipe of
  # its own nor a leftover link to an earlier producer that does. A group that
  # resolves to leftovers is a valid assignment, not a blocked one.
  defp blocked_groups(groups, slots) do
    Enum.filter(groups, fn group ->
      Enum.any?(group.members, &blocked_member?(&1, slots))
    end)
  end

  defp blocked_member?(member, slots) do
    case Map.get(slots, member.id) do
      nil ->
        true

      %{source: :planned} = slot ->
        is_nil(slot.recipe_id) or is_nil(slot.cook_user_id)

      %{source: :leftover, leftover_of_slot_id: producer_id} ->
        leftover_unresolved?(slots, producer_id)

      _slot ->
        false
    end
  end

  defp leftover_unresolved?(slots, producer_id) do
    case Map.get(slots, producer_id) do
      nil -> true
      producer -> is_nil(producer.recipe_id)
    end
  end

  # ---------------------------------------------------------------------------
  # Ordering and config
  # ---------------------------------------------------------------------------

  defp sort_candidates(candidates), do: Enum.sort_by(candidates, & &1.recipe_id)

  defp sort_slots(slots),
    do:
      Enum.sort_by(
        slots,
        &{
          Date.to_iso8601(&1.date),
          Week.meal_index(&1.slot_type),
          &1.user_id,
          &1.id
        }
      )

  defp config(key, default) do
    :mise
    |> Application.get_env(:planner, [])
    |> Keyword.get(key, default)
  end
end

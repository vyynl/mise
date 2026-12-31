defmodule Mise.Planner do
  @moduledoc """
  Meal planning: candidate pool, deterministic selection, waste audit and
  approval gate (`mise-spec.md` §5).

  ## The three stages

  1. **Pool**: `Mise.Planner.Pool` asks the model to tag local recipes for the
     week. Output is an internal payload; it is never rendered.
  2. **Selection**: `Mise.Planner.Solver` fills meal groups with a deterministic
     greedy pass and local search. The model is never consulted for selection.
  3. **Narrative**: `Mise.Planner.Narrative` builds the friendly per-day text
     and passes it through `Mise.Nutrition.filter/2`.

  ## Waste is a gate, not a warning

  `approval_blockers/1` combines slot readiness with the waste audit. Readiness
  (`WeekPlans.readiness_blockers/1`) is necessary but not sufficient: a plan
  with a half onion or unclaimed batch surplus is not approvable until the row
  is fixed or explicitly acknowledged with a reason.

  ## No cross-context writes

  The planner owns `planner_waste_acknowledgements` only. Slots are written
  through `Mise.WeekPlans.InternalApi.apply_plan/2`; recipes and ingredients are
  read through their `InternalApi`s.
  """

  import Ecto.Query

  alias Mise.Accounts.User
  alias Mise.Freezer.InternalApi, as: FreezerApi
  alias Mise.Planner.{Macros, Pool, Proposal, Solver, Waste, WasteAcknowledgement}
  alias Mise.Planning.InternalApi, as: PlanningApi
  alias Mise.Recipes.InternalApi, as: RecipesApi
  alias Mise.Repo
  alias Mise.Schedule.InternalApi, as: ScheduleApi
  alias Mise.Week
  alias Mise.WeekPlans.InternalApi, as: WeekPlansApi
  alias Mise.WeekPlans.{PrepSession, Slot, WeekPlan}

  @doc """
  Proposes a plan for `week_plan` (a struct or id).

  Options:

    * `:pool`: a `%Mise.Planner.Pool{}` or a candidate list (test seam).
    * `:recipes`, `:profiles`, `:slots`: preloaded data (test seam).
    * `:preferred_limit`, `:max_passes`: solver bounds.
    * `:show_nutrition`: used only to filter the safe preference statement in
      the pool prompt; selection never reads it.
  """
  def propose(week_plan_or_id, opts \\ []) do
    with {:ok, week_plan} <- load_plan(week_plan_or_id),
         {:ok, pool} <- ensure_pool(week_plan, opts),
         :ok <- ensure_candidates(pool.candidates) do
      candidates = Enum.reject(pool.candidates, &(Map.get(&1, :source) == :needs_import))
      slots = Keyword.get_lazy(opts, :slots, fn -> WeekPlansApi.slots(week_plan) end)

      prep_sessions =
        Keyword.get_lazy(opts, :prep_sessions, fn -> WeekPlansApi.prep_sessions(week_plan) end)

      blocked_minutes =
        Keyword.get_lazy(opts, :blocked_minutes, fn ->
          ScheduleApi.blocked_minutes_for_week(week_plan.week_start_date)
        end)

      dishes = Keyword.get_lazy(opts, :dishes, fn -> WeekPlansApi.dishes(week_plan) end)

      freezer_batches =
        Keyword.get_lazy(opts, :freezer_batches, fn -> FreezerApi.list_available() end)

      selection =
        Solver.solve(
          slots,
          candidates,
          solver_opts(opts) ++
            [
              prep_sessions: prep_sessions,
              blocked_minutes: blocked_minutes,
              dishes: dishes,
              freezer_batches: freezer_batches
            ]
        )

      {:ok,
       %Proposal{
         week_plan_id: week_plan.id,
         selection: selection,
         audit: apply_acknowledgements(selection.audit, week_plan.id),
         pool: pool
       }}
    end
  end

  defp ensure_candidates(candidates) do
    if Enum.any?(candidates, &(Map.get(&1, :source) != :needs_import)) do
      :ok
    else
      {:error, :no_candidates}
    end
  end

  @doc """
  Writes a proposal's slot assignments atomically for `week_plan`.

  The actor must be a household member, and the proposal and target plan must be
  the same. Slot ids outside the plan are rejected at the write boundary. This
  is a plan-level permission because the planner legitimately fills every
  eater's slot; callers still re-authorize the user before invoking it.
  """
  def apply(week_plan_or_id, %Proposal{} = proposal, %User{} = actor) do
    with {:ok, week_plan} <- load_plan(week_plan_or_id),
         :ok <- same_plan(week_plan.id, proposal.week_plan_id),
         {:ok, _actor} <- authorize_user(actor) do
      updates = proposal.selection.slot_updates
      prep_sessions = proposal.selection.prep_sessions || []
      prep_deletions = proposal.selection.prep_session_deletions || []

      case WeekPlansApi.apply_plan(week_plan.id, updates, prep_sessions, prep_deletions) do
        {:ok, _result} -> {:ok, map_size(updates)}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp same_plan(plan_id, plan_id), do: :ok
  defp same_plan(_target, _proposal), do: {:error, :plan_mismatch}

  @doc """
  Audits the live plan, marking rows a household member has acknowledged.

  Returns the `Mise.Planner.Waste.audit/2` map plus `:acknowledged`.
  """
  def audit(week_plan_or_id, opts \\ []) do
    with {:ok, week_plan} <- load_plan(week_plan_or_id) do
      slots = Keyword.get_lazy(opts, :slots, fn -> WeekPlansApi.slots(week_plan) end)

      prep_sessions =
        Keyword.get_lazy(opts, :prep_sessions, fn -> WeekPlansApi.prep_sessions(week_plan) end)

      dishes = Keyword.get_lazy(opts, :dishes, fn -> WeekPlansApi.dishes(week_plan) end)
      {recipes, ingredients} = audit_context(slots, prep_sessions, opts, dishes)

      audit =
        Waste.audit(slots,
          recipes: recipes,
          ingredients: ingredients,
          prep_sessions: prep_sessions,
          dishes: dishes
        )
        |> apply_acknowledgements(week_plan.id)

      {:ok, audit}
    end
  end

  @doc """
  Everything that blocks approval: slot readiness and unresolved waste.

  A future `plan.approve` handler must call this (or `approvable?/1`) and refuse
  on a non-empty list. `WeekPlans.slots_ready?/1` alone is not enough.
  """
  def approval_blockers(week_plan_or_id) do
    case load_plan(week_plan_or_id) do
      {:ok, week_plan} ->
        slots = WeekPlansApi.slots(week_plan)

        empty = if slots == [], do: [{:week_plan, :no_slots}], else: []

        empty ++
          readiness_blockers(week_plan) ++
          waste_blockers(week_plan, slots) ++
          freezer_blockers(week_plan, slots)

      {:error, reason} ->
        [{:week_plan, reason}]
    end
  end

  defp readiness_blockers(week_plan) do
    week_plan
    |> WeekPlansApi.readiness_blockers()
    |> Enum.map(fn
      {%Slot{} = slot, reason} -> {:slot, slot, reason}
      {%PrepSession{} = prep, reason} -> {:prep, prep, reason}
    end)
  end

  defp waste_blockers(week_plan, slots) do
    case audit(week_plan, slots: slots) do
      {:ok, audit} -> Enum.map(audit.blocking, &{:waste, &1})
      {:error, reason} -> [{:audit, reason}]
    end
  end

  defp freezer_blockers(week_plan, slots) do
    case freezer_entries(week_plan, slots) do
      {:ok, entries} ->
        case FreezerApi.validate_allocation(entries, week_plan.id) do
          :ok -> []
          {:error, reason} -> [{:freezer, reason}]
        end

      {:error, reason} ->
        [{:freezer, reason}]
    end
  end

  @doc "True only when readiness and the waste panel are both resolved."
  def approvable?(week_plan_or_id), do: approval_blockers(week_plan_or_id) == []

  @doc """
  Persists approval for a fully ready, waste-clean plan.

  This is the only surface that may write an approval. It re-reads the live
  plan, checks **both** gates explicitly, `WeekPlans.readiness_blockers/1` and
  the combined `approval_blockers/1`, and only then writes
  `week_plans.approved_at`/`approved_by_id`. A blocked gate returns
  `{:error, {:blocked, blockers}}` and writes nothing.

  The caller (a LiveView or a future chat handler) still authorizes `actor`;
  this function verifies the actor still exists but does not decide who may
  approve. The product is one household, so any signed-in member may.
  """
  def approve(week_plan_or_id, %User{} = actor) do
    with {:ok, week_plan} <- load_plan(week_plan_or_id),
         {:ok, actor} <- authorize_user(actor),
         :ok <- readiness_gate(week_plan),
         slots <- WeekPlansApi.slots(week_plan),
         [] <- approval_blockers(week_plan) do
      mark_and_deduct(week_plan, slots, actor)
    else
      blockers when is_list(blockers) -> {:error, {:blocked, blockers}}
      {:error, _reason} = error -> error
    end
  end

  def approve(_week_plan, _actor), do: {:error, :forbidden}

  defp mark_and_deduct(week_plan, slots, actor) do
    case WeekPlansApi.mark_approved(week_plan, actor) do
      {:ok, approved} -> deduct_approval(week_plan, slots, approved)
      other -> other
    end
  end

  defp deduct_approval(week_plan, slots, approved) do
    with {:ok, entries} <- freezer_entries(week_plan, slots),
         {:ok, _count} <- FreezerApi.deduct_for_plan(week_plan.id, entries) do
      {:ok, approved}
    else
      {:error, reason} ->
        _ = WeekPlansApi.mark_unapproved(week_plan)
        {:error, {:blocked, [{:freezer, reason}]}}
    end
  end

  @doc """
  Clears a persisted approval, returning the plan to draft.

  Slots are untouched. A blocked plan can still be unapproved; this is the
  escape hatch when an approved plan is edited into a state the gate would now
  refuse.
  """
  def unapprove(week_plan_or_id, %User{} = actor) do
    with {:ok, week_plan} <- load_plan(week_plan_or_id),
         {:ok, _actor} <- authorize_user(actor) do
      _ = FreezerApi.release_for_plan(week_plan.id)
      WeekPlansApi.mark_unapproved(week_plan)
    end
  end

  def unapprove(_week_plan, _actor), do: {:error, :forbidden}

  @doc """
  Explicitly accepts one waste row, with a reason.

  Only a blocking row can be accepted; the fingerprint includes the amount, so
  the acceptance dies with the plan edit that changes it.
  """
  def acknowledge_waste(week_plan_or_id, entry, %User{} = user, reason) do
    with {:ok, week_plan} <- load_plan(week_plan_or_id),
         {:ok, user} <- authorize_user(user),
         {:ok, fingerprint} <- acknowledgement_fingerprint(entry),
         {:ok, audit} <- audit(week_plan),
         {:ok, live_entry} <- live_blocking_entry(audit, fingerprint),
         {:ok, reason} <- required_reason(reason) do
      %WasteAcknowledgement{}
      |> WasteAcknowledgement.changeset(%{
        week_plan_id: week_plan.id,
        fingerprint: live_entry.fingerprint,
        kind: Atom.to_string(live_entry.kind),
        reason: reason,
        acknowledged_by: user.id
      })
      |> Repo.insert(
        on_conflict: {:replace, [:reason, :acknowledged_by, :updated_at]},
        conflict_target: [:week_plan_id, :fingerprint]
      )
    end
  end

  @doc "Removes every acknowledgement for a week (used when explicitly resetting)."
  def clear_acknowledgements(week_plan_or_id) do
    with {:ok, week_plan} <- load_plan(week_plan_or_id) do
      {count, _} =
        Repo.delete_all(from a in WasteAcknowledgement, where: a.week_plan_id == ^week_plan.id)

      {:ok, count}
    end
  end

  @doc "Freezer portion entries for a plan's draft (used by approval)."
  def freezer_entries(%WeekPlan{} = week_plan, slots \\ nil) do
    slots = slots || WeekPlansApi.slots(week_plan)
    dishes_map = WeekPlansApi.dishes(week_plan)

    leftover_counts =
      slots
      |> Enum.filter(&(&1.source == :leftover and not is_nil(&1.leftover_of_slot_id)))
      |> Enum.frequencies_by(& &1.leftover_of_slot_id)

    entries =
      slots
      |> Enum.filter(&(&1.source == :planned))
      |> Enum.flat_map(&slot_freezer_entries(&1, dishes_map, leftover_counts))

    if Enum.any?(entries, &(is_nil(&1.batch_id) or is_nil(&1.dish_id))) do
      {:error, :freezer_dish_not_saved}
    else
      {:ok, entries}
    end
  end

  defp slot_freezer_entries(slot, dishes_map, leftover_counts) do
    Map.get(dishes_map, slot.id, [])
    |> Enum.filter(&(&1.source == :freezer))
    |> Enum.map(&freezer_entry(slot, &1, leftover_counts))
  end

  defp freezer_entry(slot, dish, leftover_counts) do
    %{
      batch_id: dish.freezer_batch_id,
      slot_id: slot.id,
      dish_id: dish.id,
      meal_date: slot.date,
      portions: 1 + Map.get(leftover_counts, slot.id, 0)
    }
  end

  @doc """
  Compares a plan's average daily macros for each goals-opt-in profile against
  the profile's target ranges. Used only for the non-blocking choice panel.
  """
  def range_status(%WeekPlan{} = week_plan) do
    slots = WeekPlansApi.slots(week_plan)
    dishes = WeekPlansApi.dishes(week_plan)
    prep_sessions = WeekPlansApi.prep_sessions(week_plan)
    {recipes, ingredients} = audit_context(slots, prep_sessions, [], dishes)
    macros = recipe_macros(recipes, ingredients)

    statuses =
      PlanningApi.list_profiles()
      |> Enum.flat_map(&profile_range_status(&1, week_plan, slots, dishes, prep_sessions, macros))

    %{outside?: Enum.any?(statuses, & &1.outside), profiles: statuses}
  end

  defp recipe_macros(recipes, ingredients) do
    Map.new(recipes, fn {id, recipe} ->
      {id, Macros.for_recipe(recipe, Map.get(ingredients, id, []))}
    end)
  end

  defp profile_range_status(profile, week_plan, slots, dishes, prep_sessions, macros) do
    case PlanningApi.macro_targets(profile) do
      {:ok, target} ->
        [range_status_for(profile, target, week_plan, slots, dishes, prep_sessions, macros)]

      _disabled ->
        []
    end
  end

  defp range_status_for(profile, target, week_plan, slots, dishes, prep_sessions, macros) do
    totals = week_macros(profile.user_id, week_plan, slots, dishes, prep_sessions, macros)
    avg = average_daily(totals)
    out = outside_metrics(avg, target)

    %{user_id: profile.user_id, outside: out != [], outside_metrics: out}
  end

  defp week_macros(user_id, week_plan, slots, dishes, prep_sessions, macros) do
    week_plan.week_start_date
    |> Week.dates()
    |> Enum.reduce(Macros.zero(), fn date, acc ->
      Macros.add(acc, day_macros(user_id, date, slots, dishes, prep_sessions, macros))
    end)
  end

  defp day_macros(user_id, date, slots, dishes, prep_sessions, macros) do
    slots
    |> Enum.filter(&(&1.user_id == user_id and &1.date == date))
    |> Enum.reduce(Macros.zero(), fn slot, acc ->
      slot
      |> slot_recipe_ids(slots, dishes, prep_sessions)
      |> Enum.reduce(acc, &Macros.add(&2, Map.get(macros, &1, Macros.zero())))
    end)
  end

  defp average_daily(totals) do
    totals
    |> Map.put_new(:fiber_g, 0.0)
    |> Map.new(fn {key, value} ->
      if is_number(value), do: {key, value / 7}, else: {key, value}
    end)
  end

  defp outside_metrics(avg, target) do
    Enum.filter([:kcal, :protein_g, :carbs_g, :fat_g], fn key ->
      value = Map.get(avg, key)
      min = Map.get(target, :"#{key}_min") || Map.get(target, key)
      max = Map.get(target, :"#{key}_max") || Map.get(target, key)

      is_number(value) and match?(%Decimal{}, min) and match?(%Decimal{}, max) and
        (value < Decimal.to_float(min) or value > Decimal.to_float(max))
    end)
  end

  defp slot_recipe_ids(%{source: :planned} = slot, _slots, dishes, _prep_sessions) do
    ids =
      dishes
      |> Map.get(slot.id, [])
      |> Enum.map(& &1.recipe_id)
      |> Enum.reject(&is_nil/1)

    if ids == [], do: List.wrap(slot.recipe_id), else: ids
  end

  defp slot_recipe_ids(%{source: :leftover, prep_session_id: id}, _slots, _dishes, prep_sessions)
       when not is_nil(id) do
    case Enum.find(prep_sessions, &(&1.id == id)) do
      %{recipe_id: recipe_id} when not is_nil(recipe_id) -> [recipe_id]
      _other -> []
    end
  end

  defp slot_recipe_ids(
         %{source: :leftover, leftover_of_slot_id: id},
         slots,
         dishes,
         prep_sessions
       )
       when not is_nil(id) do
    case Enum.find(slots, &(&1.id == id)) do
      nil -> []
      producer -> slot_recipe_ids(%{producer | source: :planned}, slots, dishes, prep_sessions)
    end
  end

  defp slot_recipe_ids(_slot, _slots, _dishes, _prep_sessions), do: []

  # ---------------------------------------------------------------------------
  # Internals
  # ---------------------------------------------------------------------------

  defp load_plan(%WeekPlan{id: id}) do
    case WeekPlansApi.get_week_plan(id) do
      nil -> {:error, :not_found}
      week_plan -> {:ok, week_plan}
    end
  end

  defp load_plan(id) when is_integer(id) do
    case WeekPlansApi.get_week_plan(id) do
      nil -> {:error, :not_found}
      week_plan -> {:ok, week_plan}
    end
  end

  defp load_plan(_other), do: {:error, :not_found}

  defp ensure_pool(week_plan, opts) do
    case Keyword.get(opts, :pool) do
      %Pool{} = pool -> {:ok, pool}
      candidates when is_list(candidates) -> {:ok, %Pool{candidates: candidates}}
      nil -> Pool.build(week_plan, opts)
    end
  end

  defp solver_opts(opts) do
    [
      :profiles,
      :recipes,
      :ingredients,
      :preferred_limit,
      :max_passes,
      :cook_user_ids,
      :batch_ok,
      :leftover_preference,
      :prep_sessions,
      :max_minutes,
      :non_repeat_days,
      :rating_summaries,
      :dishes,
      :freezer_batches,
      :strictness_override
    ]
    |> Enum.reduce([], fn key, acc ->
      case Keyword.fetch(opts, key) do
        {:ok, value} -> [{key, value} | acc]
        :error -> acc
      end
    end)
  end

  defp audit_context(slots, prep_sessions, opts, dishes) do
    dish_recipe_ids =
      dishes
      |> Map.values()
      |> List.flatten()
      |> Enum.map(& &1.recipe_id)
      |> Enum.reject(&is_nil/1)

    recipe_ids =
      (Enum.map(slots, & &1.recipe_id) ++
         Enum.map(prep_sessions, & &1.recipe_id) ++
         dish_recipe_ids)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    recipes = Keyword.get_lazy(opts, :recipes, fn -> RecipesApi.get_recipes(recipe_ids) end)

    ingredients =
      Keyword.get_lazy(opts, :ingredients, fn ->
        Map.new(recipes, fn {recipe_id, recipe} ->
          {recipe_id, RecipesApi.core_ingredients(recipe)}
        end)
      end)

    {recipes, ingredients}
  end

  defp apply_acknowledgements(audit, week_plan_id) do
    acknowledgements =
      Repo.all(
        from a in WasteAcknowledgement,
          where: a.week_plan_id == ^week_plan_id,
          select: {a.fingerprint, a}
      )
      |> Map.new()

    entries =
      Enum.map(audit.entries, fn entry ->
        case Map.get(acknowledgements, entry.fingerprint) do
          nil ->
            entry

          acknowledgement ->
            %{
              entry
              | acknowledged?: true,
                acknowledgement_reason: acknowledgement.reason,
                acknowledged_by: acknowledgement.acknowledged_by
            }
        end
      end)

    blocking =
      Enum.filter(entries, &(&1.blocking? and not &1.acknowledged?))

    acknowledged = Enum.filter(entries, & &1.acknowledged?)

    audit
    |> Map.put(:entries, entries)
    |> Map.put(:blocking, blocking)
    |> Map.put(:acknowledged, acknowledged)
  end

  defp authorize_user(%User{id: id} = user) do
    if Mise.Accounts.get_user(id), do: {:ok, user}, else: {:error, :forbidden}
  end

  # Explicit readiness check before the combined gate: the approval contract
  # names both gates, and a missing/empty plan is never approvable even though
  # it has no per-slot blockers.
  defp readiness_gate(week_plan) do
    slots = WeekPlansApi.slots(week_plan)
    readiness = WeekPlansApi.readiness_blockers(week_plan)

    cond do
      slots == [] ->
        {:error, {:blocked, [{:week_plan, :no_slots}]}}

      readiness == [] ->
        :ok

      true ->
        {:error,
         {:blocked,
          Enum.map(readiness, fn
            {%Mise.WeekPlans.Slot{} = slot, reason} -> {:slot, slot, reason}
            {%Mise.WeekPlans.PrepSession{} = prep, reason} -> {:prep, prep, reason}
          end)}}
    end
  end

  defp acknowledgement_fingerprint(%Waste.Entry{fingerprint: fingerprint}),
    do: {:ok, fingerprint}

  defp acknowledgement_fingerprint(fingerprint) when is_binary(fingerprint),
    do: {:ok, fingerprint}

  defp acknowledgement_fingerprint(_entry), do: {:error, :invalid_entry}

  defp live_blocking_entry(audit, fingerprint) do
    case Enum.find(audit.entries, &(&1.fingerprint == fingerprint and &1.blocking?)) do
      nil -> {:error, :not_blocking}
      entry -> {:ok, entry}
    end
  end

  defp required_reason(reason) when is_binary(reason) do
    case String.trim(reason) do
      "" -> {:error, :reason_required}
      trimmed -> {:ok, trimmed}
    end
  end

  defp required_reason(_reason), do: {:error, :reason_required}
end

defmodule Mise.WeekPlans do
  @moduledoc """
  Household week plans and their slots.

  This context owns `week_plans` and `week_plan_slots`. Users are read through
  `Mise.Accounts`, planning defaults through `Mise.Planning.InternalApi`, and
  recipes by id through `Mise.Recipes.InternalApi`; it never writes those
  tables.

  ## Authorization model

  A week plan is household-scoped: any signed-in member may create one and read
  it. A single slot may be edited by its eater, its cook, or an administrator
  (`authorize_slot_edit/2`); that covers "skip my breakfast on Friday" without
  letting one partner silently rewrite the other's week.

  ## Defaults vs. this week

  Slot generation reads each user's `PlanningProfile` availability to decide
  which slots exist. After that, every edit is local to the week: cook
  assignment, source, leftover link, batch size and `override_notes` are slot
  fields, and this context never writes planning profiles.

  ## Approval

  `approved_at`/`approved_by_id` record that the household asserted the plan is
  complete. `mark_approved/2` checks slot readiness; the planner adds the
  perishable-waste gate in `Mise.Planner.approve/2`, which is the surface the UI
  uses. Any slot write — an edit, a planner apply, or newly generated slots —
  clears the approval in the same transaction, because the waste audit may no
  longer hold. The shopping list is reconciled by its own context after an
  approval change.
  """

  import Ecto.Query

  alias Mise.Accounts
  alias Mise.Planning.InternalApi, as: PlanningApi
  alias Mise.Recipes.InternalApi, as: RecipesApi
  alias Mise.Repo
  alias Mise.Week
  alias Mise.WeekPlans.{Slot, WeekPlan}

  # ---------------------------------------------------------------------------
  # Week plans
  # ---------------------------------------------------------------------------

  @doc """
  Week plans with slot counts, newest week first.

  Counts are aggregated in SQL: the index must not load every slot of every plan.
  """
  def list_week_plans do
    WeekPlan
    |> join(:left, [w], s in assoc(w, :slots))
    |> group_by([w], w.id)
    |> order_by([w], desc: w.week_start_date)
    |> select([w, s], %{
      w
      | slot_count: count(s.id),
        unassigned_count:
          type(
            coalesce(
              sum(
                fragment(
                  "CASE WHEN ? = 'planned' AND ? IS NULL THEN 1 ELSE 0 END",
                  s.source,
                  s.cook_user_id
                )
              ),
              0
            ),
            :integer
          )
    })
    |> Repo.all()
  end

  def get_week_plan(id) when is_integer(id) do
    WeekPlan |> Repo.get(id) |> Repo.preload(:slots)
  end

  def get_week_plan(_), do: nil

  def get_week_plan_by_week_start(%Date{} = date) do
    Repo.get_by(WeekPlan, week_start_date: date)
  end

  def create_week_plan(attrs) do
    %WeekPlan{} |> WeekPlan.changeset(attrs) |> Repo.insert()
  end

  @doc """
  Returns the plan for the given date's ISO week, creating it and generating
  slots from every profile's default availability on first use.

  Slot generation is idempotent: existing slots are left untouched, so calling
  this again after a new household member fills in a profile only adds their
  missing slots.

  When it inserts slots it also clears any existing approval, because a new slot
  has no cook or recipe and the approval is no longer true. Callers should
  reconcile the derived shopping list (`Mise.ShoppingList.sync_for_plan/1`)
  afterwards.
  """
  def ensure_week(%Date{} = date) do
    week_start = Week.monday(date)

    Repo.transaction(fn ->
      week_plan = fetch_or_create_week(week_start)
      {:ok, count} = generate_slots(week_plan)
      week_plan = revoke_approval_after_generation(week_plan, count)
      Repo.preload(week_plan, :slots)
    end)
  end

  def ensure_week(_date), do: {:error, :invalid_date}

  @doc """
  Returns the week plan for `date`'s ISO week, creating it **without**
  generating default slots.

  The Plan Next Week panel uses this so Generate is driven by the explicit
  panel selection rather than every profile's availability.
  """
  def ensure_week_plan(%Date{} = date) do
    week_start = Week.monday(date)
    Repo.transaction(fn -> fetch_or_create_week(week_start) end)
  end

  def ensure_week_plan(_date), do: {:error, :invalid_date}

  @doc """
  Inserts the missing slots implied by each profile's default availability.

  Cooks are intentionally left unassigned; the planner (or the household)
  assigns them, and `readiness_blockers/1` reports what is still missing.
  """
  def generate_slots(%WeekPlan{} = week_plan) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    rows =
      for profile <- PlanningApi.list_profiles(),
          date <- Week.dates(week_plan.week_start_date),
          slot_type <- Week.slot_types(),
          PlanningApi.available?(profile, date, slot_type) do
        %{
          week_plan_id: week_plan.id,
          date: date,
          slot_type: slot_type,
          user_id: profile.user_id,
          source: :planned,
          batch_size: 1,
          inserted_at: now,
          updated_at: now
        }
      end

    case Repo.insert_all(Slot, rows, on_conflict: :nothing) do
      {count, _} -> {:ok, count}
    end
  end

  @doc """
  Reconciles the week's empty slots with an explicit panel selection.

  The *Plan Next Week* panel is the week's configuration: selected slots are
  inserted, and empty unselected slots are pruned so unchecking a meal really
  removes it. Slots with a recipe, cook or note are preserved. Any change
  clears an existing approval. Returns `{:ok, changed_count}`.
  """
  def ensure_slots(%WeekPlan{} = week_plan, selections) when is_list(selections) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    selected =
      selections
      |> Enum.uniq()
      |> Enum.filter(fn {date, slot_type, user_id} ->
        Week.within_week?(week_plan.week_start_date, date) and
          slot_type in Slot.slot_types() and is_integer(user_id)
      end)
      |> MapSet.new()

    rows =
      Enum.map(selected, fn {date, slot_type, user_id} ->
        %{
          week_plan_id: week_plan.id,
          date: date,
          slot_type: slot_type,
          user_id: user_id,
          source: :planned,
          batch_size: 1,
          inserted_at: now,
          updated_at: now
        }
      end)

    {inserted, _} = Repo.insert_all(Slot, rows, on_conflict: :nothing)
    deleted = prune_unselected_empty_slots(week_plan, selected)
    changed = inserted + deleted

    revoke_approval_after_generation(week_plan, changed)
    {:ok, changed}
  rescue
    # A member can be deleted between the panel building and this write. Never
    # crash the LiveView over a stale reference; the panel can be regenerated.
    Ecto.ConstraintError -> {:error, :stale_reference}
  end

  defp prune_unselected_empty_slots(week_plan, selected) do
    ids =
      Slot
      |> where([s], s.week_plan_id == ^week_plan.id)
      |> Repo.all()
      |> Enum.filter(fn slot ->
        not MapSet.member?(selected, {slot.date, slot.slot_type, slot.user_id}) and
          slot.source == :planned and is_nil(slot.recipe_id) and is_nil(slot.cook_user_id) and
          is_nil(slot.override_notes)
      end)
      |> Enum.map(& &1.id)

    case ids do
      [] ->
        0

      ids ->
        {count, _} = Repo.delete_all(from s in Slot, where: s.id in ^ids)
        count
    end
  end

  def delete_week_plan(%WeekPlan{} = week_plan), do: Repo.delete(week_plan)

  # ---------------------------------------------------------------------------
  # Approval
  # ---------------------------------------------------------------------------

  @doc "True when the plan has been approved by a household member."
  def approved?(%WeekPlan{approved_at: approved_at}), do: not is_nil(approved_at)
  def approved?(_other), do: false

  @doc """
  Persists approval for `week_plan` by `user`.

  This is the state write, not the whole gate. It checks slot readiness itself,
  so a direct call can never approve an incomplete plan; the planner's waste
  audit lives in `Mise.Planner.approve/2`, which is the surface callers should
  use because it adds the perishable-waste gate.

  Returns `{:error, {:blocked, blockers}}` when slots are missing a cook,
  recipe or leftover source, or when the plan has no slots.
  """
  def mark_approved(week_plan_or_id, %Accounts.User{id: user_id}) do
    with %WeekPlan{} = week_plan <- fetch_week_plan(week_plan_or_id),
         %Accounts.User{} = user <- Accounts.get_user(user_id),
         :ok <- approval_readiness(week_plan) do
      week_plan
      |> Ecto.Changeset.change(
        approved_at: DateTime.utc_now() |> DateTime.truncate(:second),
        approved_by_id: user.id
      )
      |> Repo.update()
    else
      nil -> {:error, :not_found}
      {:error, _reason} = error -> error
    end
  end

  def mark_approved(_week_plan, _user), do: {:error, :forbidden}

  @doc "Clears approval. Slots are untouched; the plan returns to draft."
  def mark_unapproved(week_plan_or_id) do
    case fetch_week_plan(week_plan_or_id) do
      %WeekPlan{} = week_plan ->
        week_plan
        |> Ecto.Changeset.change(approved_at: nil, approved_by_id: nil)
        |> Repo.update()

      nil ->
        {:error, :not_found}
    end
  end

  # ---------------------------------------------------------------------------
  # Slots
  # ---------------------------------------------------------------------------

  def get_slot(id) when is_integer(id), do: Repo.get(Slot, id)
  def get_slot(_), do: nil

  @doc """
  Slots in the plan. Eaters and cooks are user ids; resolve names through
  `Mise.Accounts` rather than preloading another context's table.
  """
  def list_slots(%WeekPlan{id: week_plan_id}) do
    Slot
    |> where([s], s.week_plan_id == ^week_plan_id)
    |> order_by([s], asc: s.date, asc: s.slot_type, asc: s.user_id)
    |> Repo.all()
  end

  def update_slot(%Slot{} = slot, attrs) do
    week_plan = Repo.get!(WeekPlan, slot.week_plan_id)
    changeset = Slot.changeset(slot, attrs, week_plan.week_start_date)

    with {:ok, changeset} <- validate_leftover_link(changeset, slot),
         {:ok, changeset} <- validate_user_reference(changeset, :cook_user_id),
         {:ok, changeset} <- validate_recipe_reference(changeset, :recipe_id) do
      persist_slot(changeset, week_plan)
    end
  rescue
    # Foreign keys are checked in the changeset, but a row can be deleted between
    # that check and the update. Never crash the LiveView over it.
    Ecto.ConstraintError -> {:error, :stale_reference}
  end

  def assign_cook(%Slot{} = slot, user_id), do: update_slot(slot, %{cook_user_id: user_id})

  def assign_recipe(%Slot{} = slot, recipe_id),
    do: update_slot(slot, %{recipe_id: recipe_id, source: :planned})

  @doc """
  Applies a planner selection atomically.

  `slot_updates` is `%{slot_id => attrs}`. Planned producers are updated before
  leftover consumers so the producer exists with its recipe when the link is
  validated. Any invalid row rolls the whole plan back; a partially applied week
  would be worse than a rejected one.
  """
  def apply_plan(week_plan_id, slot_updates) do
    allowed =
      Slot
      |> where([s], s.week_plan_id == ^week_plan_id)
      |> select([s], s.id)
      |> Repo.all()
      |> MapSet.new()

    if Enum.all?(Map.keys(slot_updates), &MapSet.member?(allowed, &1)) do
      do_apply_plan(slot_updates)
    else
      {:error, :foreign_slot}
    end
  end

  defp do_apply_plan(slot_updates) do
    updates =
      slot_updates
      |> Enum.sort_by(fn {slot_id, attrs} ->
        source = Map.get(attrs, :source)
        {if(source == :planned, do: 0, else: 1), slot_id}
      end)

    Repo.transaction(fn ->
      Enum.each(updates, fn {slot_id, attrs} -> apply_update(slot_id, attrs) end)
    end)
  end

  defp apply_update(slot_id, attrs) do
    slot = Repo.get(Slot, slot_id) || Repo.rollback({:missing_slot, slot_id})

    case update_slot(slot, attrs) do
      {:ok, _slot} -> :ok
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  @doc """
  Whether `user` may edit `slot`: the eater, the assigned cook, or an admin.
  """
  def authorize_slot_edit(%Slot{} = slot, %Accounts.User{} = user) do
    cond do
      user.id == slot.user_id -> :ok
      not is_nil(slot.cook_user_id) and user.id == slot.cook_user_id -> :ok
      Accounts.admin?(user) -> :ok
      true -> {:error, :forbidden}
    end
  end

  def authorize_slot_edit(_slot, _user), do: {:error, :forbidden}

  @doc """
  Slot-completeness problems, as `{slot, reason}` pairs.

  A planned slot needs a cook and a recipe; a leftover slot needs a producer that
  has a recipe. This is **necessary but not sufficient** for approval: the
  planner's perishable-waste audit
  (`Mise.Planner.approval_blockers/1`) must also be empty.
  """
  def readiness_blockers(%WeekPlan{} = week_plan) do
    week_plan |> list_slots() |> readiness_blockers()
  end

  def readiness_blockers(slots) when is_list(slots) do
    by_id = Map.new(slots, &{&1.id, &1})
    Enum.flat_map(slots, &slot_blockers(&1, by_id))
  end

  @doc "True when every slot is complete. Does not imply the waste gate passed."
  def slots_ready?(week_plan_or_slots), do: readiness_blockers(week_plan_or_slots) == []

  # ---------------------------------------------------------------------------
  # Internals
  # ---------------------------------------------------------------------------

  defp fetch_week_plan(%WeekPlan{id: id}), do: get_week_plan(id)
  defp fetch_week_plan(id) when is_integer(id), do: get_week_plan(id)
  defp fetch_week_plan(_other), do: nil

  defp approval_readiness(%WeekPlan{} = week_plan) do
    slots = list_slots(week_plan)
    readiness = readiness_blockers(slots)

    cond do
      slots == [] ->
        {:error, {:blocked, [{:week_plan, :no_slots}]}}

      readiness == [] ->
        :ok

      true ->
        {:error, {:blocked, Enum.map(readiness, fn {slot, reason} -> {:slot, slot, reason} end)}}
    end
  end

  # Approval is a claim about a specific set of slots. A successful edit makes
  # that claim stale, so the approval is cleared in the same transaction. The
  # caller reconciles the derived shopping list afterwards.
  defp persist_slot(changeset, week_plan) do
    Repo.transaction(fn -> do_persist_slot(changeset, week_plan) end)
  end

  defp do_persist_slot(changeset, week_plan) do
    case Repo.update(changeset) do
      {:ok, updated} ->
        revoke_approval(week_plan)
        updated

      {:error, changeset} ->
        Repo.rollback(changeset)
    end
  end

  # Slot generation is a slot write path too: a newly generated slot has no cook
  # or recipe, so an existing approval is no longer a true statement. Re-read the
  # plan so the caller receives the cleared state.
  defp revoke_approval_after_generation(week_plan, 0), do: week_plan

  defp revoke_approval_after_generation(week_plan, count) when count > 0 do
    revoke_approval(week_plan)
    Repo.get!(WeekPlan, week_plan.id)
  end

  defp revoke_approval(%WeekPlan{approved_at: nil}), do: :ok

  defp revoke_approval(%WeekPlan{} = week_plan) do
    week_plan
    |> Ecto.Changeset.change(approved_at: nil, approved_by_id: nil)
    |> Repo.update()

    :ok
  end

  defp fetch_or_create_week(week_start) do
    case Repo.get_by(WeekPlan, week_start_date: week_start) do
      nil ->
        case create_week_plan(%{week_start_date: week_start}) do
          {:ok, created} -> created
          {:error, changeset} -> Repo.rollback(changeset)
        end

      existing ->
        existing
    end
  end

  defp slot_blockers(%Slot{source: :skip}, _by_id), do: []

  defp slot_blockers(%Slot{source: :planned} = slot, _by_id) do
    []
    |> add_blocker(slot, is_nil(slot.cook_user_id), :no_cook)
    |> add_blocker(slot, is_nil(slot.recipe_id), :no_recipe)
  end

  defp slot_blockers(%Slot{source: :leftover} = slot, by_id) do
    producer = Map.get(by_id, slot.leftover_of_slot_id)

    cond do
      is_nil(producer) -> [{slot, :no_leftover_source}]
      is_nil(producer.recipe_id) -> [{slot, :leftover_source_without_recipe}]
      true -> []
    end
  end

  defp add_blocker(blockers, _slot, false, _reason), do: blockers
  defp add_blocker(blockers, slot, true, reason), do: blockers ++ [{slot, reason}]

  defp validate_user_reference(changeset, field) do
    case Ecto.Changeset.get_field(changeset, field) do
      nil ->
        {:ok, changeset}

      user_id ->
        if Accounts.get_user(user_id) do
          {:ok, changeset}
        else
          {:error, Ecto.Changeset.add_error(changeset, field, "is not a household member")}
        end
    end
  end

  defp validate_recipe_reference(changeset, field) do
    case Ecto.Changeset.get_field(changeset, field) do
      nil ->
        {:ok, changeset}

      recipe_id ->
        if RecipesApi.get_recipe(recipe_id) do
          {:ok, changeset}
        else
          {:error, Ecto.Changeset.add_error(changeset, field, "does not exist")}
        end
    end
  end

  defp validate_leftover_link(changeset, %Slot{} = slot) do
    if Ecto.Changeset.get_field(changeset, :source) == :leftover do
      case Ecto.Changeset.get_field(changeset, :leftover_of_slot_id) do
        nil ->
          # The changeset already reports the missing required target.
          {:ok, changeset}

        target_id ->
          check_leftover_target(changeset, slot, Repo.get(Slot, target_id))
      end
    else
      {:ok, changeset}
    end
  end

  defp check_leftover_target(changeset, _slot, nil) do
    {:error, Ecto.Changeset.add_error(changeset, :leftover_of_slot_id, "does not exist")}
  end

  defp check_leftover_target(changeset, slot, %Slot{} = target) do
    slot_date = Ecto.Changeset.get_field(changeset, :date)
    slot_type = Ecto.Changeset.get_field(changeset, :slot_type)

    cond do
      target.id == slot.id ->
        {:error,
         Ecto.Changeset.add_error(changeset, :leftover_of_slot_id, "cannot point at itself")}

      target.week_plan_id != slot.week_plan_id ->
        {:error,
         Ecto.Changeset.add_error(
           changeset,
           :leftover_of_slot_id,
           "must come from the same week"
         )}

      Date.compare(target.date, slot_date) == :gt ->
        {:error,
         Ecto.Changeset.add_error(
           changeset,
           :leftover_of_slot_id,
           "must not be after the leftover meal"
         )}

      Date.compare(target.date, slot_date) == :eq and
          Week.meal_index(target.slot_type) > Week.meal_index(slot_type) ->
        {:error,
         Ecto.Changeset.add_error(
           changeset,
           :leftover_of_slot_id,
           "must not come from a later meal on the same day"
         )}

      target.source == :skip ->
        {:error,
         Ecto.Changeset.add_error(
           changeset,
           :leftover_of_slot_id,
           "cannot come from a skipped slot"
         )}

      true ->
        {:ok, changeset}
    end
  end
end

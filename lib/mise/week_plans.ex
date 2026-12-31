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
  uses. Any slot write, an edit, a planner apply, or newly generated slots,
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
  alias Mise.WeekPlans.{PrepSession, Slot, SlotDish, WeekPlan}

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
  Returns the plan for the given date's Sunday-start household week, creating
  it and generating slots from every profile's default availability on first
  use.

  Slot generation is idempotent: existing slots are left untouched, so calling
  this again after a new household member fills in a profile only adds their
  missing slots.

  When it inserts slots it also clears any existing approval, because a new slot
  has no cook or recipe and the approval is no longer true. Callers should
  reconcile the derived shopping list (`Mise.ShoppingList.sync_for_plan/1`)
  afterwards.
  """
  def ensure_week(%Date{} = date) do
    week_start = Week.start(date)

    Repo.transaction(fn ->
      week_plan = fetch_or_create_week(week_start)
      {:ok, count} = generate_slots(week_plan)
      week_plan = revoke_approval_after_generation(week_plan, count)
      Repo.preload(week_plan, :slots)
    end)
  end

  def ensure_week(_date), do: {:error, :invalid_date}

  @doc """
  Returns the week plan for `date`'s Sunday-start week, creating it **without**
  generating default slots.

  The Plan Next Week panel uses this so Generate is driven by the explicit
  panel selection rather than every profile's availability.
  """
  def ensure_week_plan(%Date{} = date) do
    week_start = Week.start(date)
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

    Repo.transaction(fn ->
      {inserted, _} = Repo.insert_all(Slot, rows, on_conflict: :nothing)
      deleted = prune_unselected_empty_slots(week_plan, selected)
      changed = inserted + deleted

      revoke_approval_after_generation(week_plan, changed)
      changed
    end)
  rescue
    # A member can be deleted between the panel building and this write. Never
    # crash the LiveView over a stale reference; the panel can be regenerated.
    Ecto.ConstraintError -> {:error, :stale_reference}
  end

  @doc """
  Adds missing slots for explicit `{date, slot_type, user_id}` selections.

  Unlike `ensure_slots/2`, it never prunes or edits existing slots, so it can
  express "I am available for these meals this week" without deleting the rest.
  Any inserted slot revokes an existing approval. Returns `{:ok, inserted}`.
  """
  def add_slots(%WeekPlan{} = week_plan, selections) when is_list(selections) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    rows =
      selections
      |> Enum.uniq()
      |> Enum.filter(fn {date, slot_type, user_id} ->
        Week.within_week?(week_plan.week_start_date, date) and
          slot_type in Slot.slot_types() and is_integer(user_id)
      end)
      |> Enum.map(fn {date, slot_type, user_id} ->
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

    case Repo.transaction(fn -> insert_slots(week_plan, rows) end) do
      {:ok, count} -> {:ok, count}
      {:error, _reason} -> {:error, :write_failed}
    end
  rescue
    # A member can be deleted between the panel building and this write.
    Ecto.ConstraintError -> {:error, :stale_reference}
  end

  defp insert_slots(week_plan, rows) do
    {count, _} = Repo.insert_all(Slot, rows, on_conflict: :nothing)
    revoke_approval_after_generation(week_plan, count)
    count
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
  # Multi-dish slots
  # ---------------------------------------------------------------------------

  @doc """
  Dishes per slot id for a plan. Legacy single-recipe slots are returned as one
  synthesized main dish so callers can use one representation everywhere.
  """
  def list_dishes(%WeekPlan{} = plan) do
    plan
    |> list_slots()
    |> list_dishes_for_slots()
  end

  def list_dishes_for_slots(slots) when is_list(slots) do
    slot_ids = Enum.map(slots, & &1.id)

    dishes =
      if slot_ids == [] do
        []
      else
        Repo.all(
          from d in SlotDish,
            where: d.slot_id in ^slot_ids,
            order_by: [asc: d.slot_id, asc: d.display_order, asc: d.id]
        )
      end
      |> Enum.group_by(& &1.slot_id)

    recipe_ids =
      (Enum.flat_map(dishes, fn {_slot, rows} -> Enum.map(rows, & &1.recipe_id) end) ++
         Enum.map(slots, & &1.recipe_id))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    recipes = RecipesApi.get_recipes(recipe_ids)

    Map.new(slots, fn slot ->
      rows = Map.get(dishes, slot.id, [])

      entries =
        cond do
          rows != [] ->
            Enum.map(rows, &Map.put(&1, :recipe, Map.get(recipes, &1.recipe_id)))

          not is_nil(slot.recipe_id) ->
            [
              %SlotDish{
                id: nil,
                slot_id: slot.id,
                recipe_id: slot.recipe_id,
                part: part_for_recipe(Map.get(recipes, slot.recipe_id)),
                batch_size: slot.batch_size || 1,
                source: :cooked,
                display_order: 0,
                recipe: Map.get(recipes, slot.recipe_id)
              }
            ]

          true ->
            []
        end

      {slot.id, entries}
    end)
  end

  @doc "Replaces all dishes on a planned slot with `attrs_list`."
  def set_slot_dishes(%Slot{} = slot, attrs_list) when is_list(attrs_list) do
    week_plan = Repo.get!(WeekPlan, slot.week_plan_id)

    Repo.transaction(fn ->
      slot = Repo.get!(Slot, slot.id)
      revoke_approval(week_plan)
      persist_slot_dishes(slot, attrs_list)
    end)
  end

  def set_slot_dishes(%Slot{} = slot, attrs) when is_map(attrs),
    do: set_slot_dishes(slot, [attrs])

  defp persist_slot_dishes(slot, attrs_list) do
    Repo.delete_all(from d in SlotDish, where: d.slot_id == ^slot.id)

    rows =
      attrs_list
      |> Enum.with_index()
      |> Enum.map(fn {attrs, index} -> normalize_dish_attrs(attrs, index) end)
      |> Enum.reject(&is_nil/1)

    inserted =
      Enum.map(rows, fn attrs ->
        %SlotDish{}
        |> SlotDish.changeset(Map.put(attrs, :slot_id, slot.id))
        |> Repo.insert()
        |> case do
          {:ok, dish} -> dish
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)

    main = Enum.find(inserted, &(&1.part == :main)) || List.first(inserted)

    slot_changes =
      %{
        source: :planned,
        recipe_id: main && main.recipe_id,
        batch_size: (main && main.batch_size) || 1
      }

    case update_slot_internal(slot, slot_changes, clear_dishes: false) do
      {:ok, updated_slot} -> updated_slot
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp normalize_dish_attrs(attrs, index) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)

    recipe_id = int_or_nil(attrs["recipe_id"])
    source = dish_source(attrs["source"])
    freezer_batch_id = int_or_nil(attrs["freezer_batch_id"])

    if recipe_id == nil and (source != :freezer or freezer_batch_id == nil) do
      nil
    else
      %{
        recipe_id: recipe_id,
        part: dish_part(attrs["part"], recipe_id),
        batch_size: int_or_nil(attrs["batch_size"]) || 1,
        source: source,
        freezer_batch_id: freezer_batch_id,
        display_order: int_or_nil(attrs["display_order"]) || index
      }
    end
  end

  defp dish_source("freezer"), do: :freezer
  defp dish_source(:freezer), do: :freezer
  defp dish_source(_), do: :cooked

  defp dish_part(nil, recipe_id),
    do: part_for_recipe(recipe_id && RecipesApi.get_recipe(recipe_id))

  defp dish_part("main", _), do: :main
  defp dish_part("side", _), do: :side
  defp dish_part("sauce", _), do: :sauce
  defp dish_part("other", _), do: :other
  defp dish_part(:main, _), do: :main
  defp dish_part(:side, _), do: :side
  defp dish_part(:sauce, _), do: :sauce
  defp dish_part(:other, _), do: :other
  defp dish_part(_, recipe_id), do: part_for_recipe(recipe_id && RecipesApi.get_recipe(recipe_id))

  defp part_for_recipe(%{role: :entree}), do: :main
  defp part_for_recipe(%{role: :breakfast}), do: :main
  defp part_for_recipe(%{role: :side}), do: :side
  defp part_for_recipe(%{role: :sauce}), do: :sauce
  defp part_for_recipe(_), do: :other

  defp int_or_nil(value) when is_integer(value), do: value

  defp int_or_nil(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp int_or_nil(_), do: nil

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
        if approved?(week_plan), do: Mise.Freezer.InternalApi.release_for_plan(week_plan.id)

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

  @doc """
  Most recent past or today plan date that included `recipe_id`.

  Used as a read-only fallback for the recipe page's last-cooked piece before
  someone explicitly marks the recipe cooked.
  """
  def last_cooked_on(recipe_id) when is_integer(recipe_id) do
    today = Date.utc_today()

    slot_date =
      Repo.one(
        from s in Slot,
          where:
            s.recipe_id == ^recipe_id and s.date <= ^today and
              s.source in [:planned, :leftover],
          select: max(s.date)
      )

    prep_date =
      Repo.one(
        from p in PrepSession,
          where: p.recipe_id == ^recipe_id and p.date <= ^today,
          select: max(p.date)
      )

    [slot_date, prep_date]
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      dates -> Enum.max_by(dates, &Date.to_iso8601/1)
    end
  end

  def last_cooked_on(_recipe_id), do: nil

  def update_slot(%Slot{} = slot, attrs) do
    week_plan = Repo.get!(WeekPlan, slot.week_plan_id)
    changeset = Slot.changeset(slot, attrs, week_plan.week_start_date)

    with {:ok, changeset} <- validate_leftover_link(changeset, slot),
         {:ok, changeset} <- validate_prep_link(changeset, slot),
         {:ok, changeset} <- validate_user_reference(changeset, :cook_user_id),
         {:ok, changeset} <- validate_recipe_reference(changeset, :recipe_id) do
      persist_slot(changeset, week_plan)
    end
  rescue
    # Foreign keys are checked in the changeset, but a row can be deleted between
    # that check and the update. Never crash the LiveView over it.
    Ecto.ConstraintError -> {:error, :stale_reference}
  end

  defp update_slot_internal(slot, attrs, opts) do
    week_plan = Repo.get!(WeekPlan, slot.week_plan_id)
    changeset = Slot.changeset(slot, attrs, week_plan.week_start_date)

    with {:ok, changeset} <- validate_leftover_link(changeset, slot),
         {:ok, changeset} <- validate_prep_link(changeset, slot),
         {:ok, changeset} <- validate_user_reference(changeset, :cook_user_id),
         {:ok, changeset} <- validate_recipe_reference(changeset, :recipe_id) do
      changeset =
        if Keyword.get(opts, :clear_dishes, true) and
             not is_nil(Ecto.Changeset.get_change(changeset, :recipe_id)) do
          changeset
        else
          changeset
        end

      updated = do_persist_slot(changeset, week_plan)

      if Keyword.get(opts, :clear_dishes, true) and
           Ecto.Changeset.get_change(changeset, :recipe_id) not in [nil] do
        Repo.delete_all(from d in SlotDish, where: d.slot_id == ^updated.id)
      end

      {:ok, updated}
    end
  rescue
    Ecto.ConstraintError -> {:error, :stale_reference}
  end

  def assign_cook(%Slot{} = slot, user_id), do: update_slot(slot, %{cook_user_id: user_id})

  def assign_recipe(%Slot{} = slot, recipe_id),
    do: update_slot(slot, %{recipe_id: recipe_id, source: :planned})

  @doc """
  Places `recipe_id` in `user`'s slot for `date` and `slot_type`.

  Creates the week plan and slot when needed and marks the slot `locked` so a
  deterministic planner run preserves it. An existing slot for the same date,
  meal and user is overwritten. Past dates are refused.
  """
  def schedule_recipe(recipe_id, date, slot_type, user, opts \\ [])

  def schedule_recipe(recipe_id, %Date{} = date, slot_type, %Accounts.User{} = user, opts)
      when is_integer(recipe_id) do
    with :ok <- validate_schedule_date(date),
         {:ok, slot_type} <- normalize_slot_type(slot_type),
         :ok <- validate_schedule_user(user),
         {:ok, week_plan} <- ensure_week_plan(date) do
      companions = Keyword.get(opts, :companions, []) |> Enum.filter(&is_integer/1) |> Enum.uniq()

      case upsert_recipe_slot(week_plan, date, slot_type, recipe_id, user) do
        {:ok, slot} when companions != [] -> apply_companion_dishes(slot, recipe_id, companions)
        other -> other
      end
    end
  rescue
    Ecto.ConstraintError -> {:error, :stale_reference}
  end

  def schedule_recipe(_recipe_id, _date, _slot_type, _user, _opts),
    do: {:error, :invalid_schedule}

  defp apply_companion_dishes(slot, recipe_id, companions) do
    dishes =
      [%{recipe_id: recipe_id, part: :main, batch_size: 1, source: :cooked}] ++
        Enum.map(companions, fn id -> %{recipe_id: id} end)

    set_slot_dishes(slot, dishes)
  end

  defp validate_schedule_date(%Date{} = date) do
    if Date.compare(date, Date.utc_today()) == :lt do
      {:error, :past_date}
    else
      :ok
    end
  end

  defp normalize_slot_type(slot_type) when slot_type in [:breakfast, :lunch, :dinner, :snack],
    do: {:ok, slot_type}

  defp normalize_slot_type(slot_type) when is_binary(slot_type) do
    case Enum.find(Week.slot_types(), &(Atom.to_string(&1) == slot_type)) do
      nil -> {:error, :invalid_slot_type}
      atom -> {:ok, atom}
    end
  end

  defp normalize_slot_type(_slot_type), do: {:error, :invalid_slot_type}

  defp validate_schedule_user(%Accounts.User{id: id}) do
    if Accounts.get_user(id), do: :ok, else: {:error, :forbidden}
  end

  defp upsert_recipe_slot(week_plan, date, slot_type, recipe_id, user) do
    case Repo.get_by(Slot,
           week_plan_id: week_plan.id,
           date: date,
           slot_type: slot_type,
           user_id: user.id
         ) do
      %Slot{} = existing ->
        Repo.delete_all(from d in SlotDish, where: d.slot_id == ^existing.id)

        update_slot(existing, %{
          recipe_id: recipe_id,
          source: :planned,
          cook_user_id: existing.cook_user_id || user.id,
          locked: true
        })

      nil ->
        insert_recipe_slot(week_plan, date, slot_type, recipe_id, user)
    end
  end

  defp insert_recipe_slot(week_plan, date, slot_type, recipe_id, user) do
    attrs = %{
      date: date,
      slot_type: slot_type,
      user_id: user.id,
      cook_user_id: user.id,
      source: :planned,
      recipe_id: recipe_id,
      batch_size: 1,
      locked: true
    }

    changeset =
      %Slot{week_plan_id: week_plan.id}
      |> Slot.changeset(attrs, week_plan.week_start_date)

    with {:ok, changeset} <- validate_user_reference(changeset, :cook_user_id),
         {:ok, changeset} <- validate_recipe_reference(changeset, :recipe_id) do
      persist_new_slot(changeset, week_plan)
    end
  end

  defp persist_new_slot(changeset, week_plan) do
    Repo.transaction(fn ->
      case Repo.insert(changeset) do
        {:ok, inserted} ->
          revoke_approval(week_plan)
          inserted

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # Prep sessions
  # ---------------------------------------------------------------------------

  @doc "Batch-prep cook events for a plan, oldest first."
  def list_prep_sessions(%WeekPlan{id: week_plan_id}) do
    PrepSession
    |> where([p], p.week_plan_id == ^week_plan_id)
    |> order_by([p], asc: p.date, asc: p.id)
    |> Repo.all()
  end

  def get_prep_session(id) when is_integer(id), do: Repo.get(PrepSession, id)
  def get_prep_session(_), do: nil

  @doc "Creates a prep session, re-reading the plan so its week bound is enforced."
  def create_prep_session(%WeekPlan{} = week_plan, attrs) do
    changeset =
      %PrepSession{week_plan_id: week_plan.id}
      |> PrepSession.changeset(attrs, week_plan.week_start_date)

    with {:ok, changeset} <- validate_prep_references(changeset) do
      persist_prep(week_plan, :insert, changeset)
    end
  rescue
    Ecto.ConstraintError -> {:error, :stale_reference}
  end

  @doc "Updates a prep session's fields. Any change clears an existing approval."
  def update_prep_session(%PrepSession{} = prep, attrs) do
    week_plan = Repo.get!(WeekPlan, prep.week_plan_id)
    changeset = PrepSession.changeset(prep, attrs, week_plan.week_start_date)

    with {:ok, changeset} <- validate_prep_references(changeset),
         {:ok, changeset} <- validate_prep_consumers(changeset, prep) do
      persist_prep(week_plan, :update, changeset)
    end
  rescue
    Ecto.ConstraintError -> {:error, :stale_reference}
  end

  defp persist_prep(week_plan, operation, changeset) do
    Repo.transaction(fn ->
      result = if operation == :insert, do: Repo.insert(changeset), else: Repo.update(changeset)

      case result do
        {:ok, prep} ->
          revoke_approval(week_plan)
          prep

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  @doc """
  Deletes a prep session. Consumers lose their producer link and become
  readiness blockers until they are reassigned or skipped.
  """
  def delete_prep_session(%PrepSession{} = prep) do
    week_plan = Repo.get!(WeekPlan, prep.week_plan_id)

    Repo.transaction(fn ->
      case Repo.delete(prep) do
        {:ok, deleted} ->
          revoke_approval(week_plan)
          deleted

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  @doc """
  Whether `user` may edit a prep session.

  An unassigned prep is a shared draft; once a cook is assigned, only that cook
  or an administrator may edit it.
  """
  def authorize_prep_edit(%PrepSession{} = prep, %Accounts.User{} = user) do
    cond do
      is_nil(prep.cook_user_id) -> :ok
      user.id == prep.cook_user_id -> :ok
      Accounts.admin?(user) -> :ok
      true -> {:error, :forbidden}
    end
  end

  def authorize_prep_edit(_prep, _user), do: {:error, :forbidden}

  @doc """
  Applies a planner selection atomically.

  `slot_updates` is `%{slot_id => attrs}`. Planned producers are updated before
  leftover consumers so the producer exists with its recipe when the link is
  validated. `prep_sessions` are created first, so a consumer's
  `:prep_session_ref` can be resolved to a real id in the same transaction. Any
  invalid row rolls the whole plan back; a partially applied week would be worse
  than a rejected one.
  """
  def apply_plan(week_plan_id, slot_updates, prep_sessions \\ [], prep_deletions \\ []) do
    allowed =
      Slot
      |> where([s], s.week_plan_id == ^week_plan_id)
      |> select([s], s.id)
      |> Repo.all()
      |> MapSet.new()

    if Enum.all?(Map.keys(slot_updates), &MapSet.member?(allowed, &1)) do
      do_apply_plan(week_plan_id, slot_updates, prep_sessions, prep_deletions)
    else
      {:error, :foreign_slot}
    end
  end

  defp do_apply_plan(week_plan_id, slot_updates, prep_sessions, prep_deletions) do
    updates =
      slot_updates
      |> Enum.sort_by(fn {slot_id, attrs} ->
        source = Map.get(attrs, :source)
        {if(source == :planned, do: 0, else: 1), slot_id}
      end)

    Repo.transaction(fn ->
      delete_plan_prep_sessions(week_plan_id, prep_deletions)
      refs = create_plan_prep_sessions(week_plan_id, prep_sessions)
      Enum.each(updates, fn {slot_id, attrs} -> apply_update(slot_id, attrs, refs) end)
    end)
  end

  defp delete_plan_prep_sessions(_week_plan_id, []), do: :ok

  defp delete_plan_prep_sessions(week_plan_id, ids) do
    week_plan = Repo.get!(WeekPlan, week_plan_id)
    revoke_approval(week_plan)

    {_count, _} =
      PrepSession
      |> where([p], p.week_plan_id == ^week_plan_id and p.id in ^ids)
      |> Repo.delete_all()

    :ok
  end

  defp create_plan_prep_sessions(_week_plan_id, []), do: %{}

  defp create_plan_prep_sessions(week_plan_id, prep_sessions) do
    new_preps = Enum.reject(prep_sessions, &(not is_nil(Map.get(&1, :id))))

    if new_preps == [] do
      %{}
    else
      create_new_prep_sessions(week_plan_id, new_preps)
    end
  end

  defp create_new_prep_sessions(week_plan_id, prep_sessions) do
    week_plan = Repo.get!(WeekPlan, week_plan_id)
    revoke_approval(week_plan)

    Enum.reduce(prep_sessions, %{}, fn attrs, refs ->
      attrs = Map.new(attrs)
      ref = Map.get(attrs, :ref) || Map.get(attrs, "ref")

      changeset =
        %PrepSession{week_plan_id: week_plan.id}
        |> PrepSession.changeset(attrs, week_plan.week_start_date)

      changeset =
        case validate_prep_references(changeset) do
          {:ok, changeset} -> changeset
          {:error, changeset} -> Repo.rollback(changeset)
        end

      %PrepSession{} =
        prep =
        case Repo.insert(changeset) do
          {:ok, prep} -> prep
          {:error, changeset} -> Repo.rollback(changeset)
        end

      if is_nil(ref), do: refs, else: Map.put(refs, ref, prep.id)
    end)
  end

  defp apply_update(slot_id, attrs, refs) do
    slot = Repo.get(Slot, slot_id) || Repo.rollback({:missing_slot, slot_id})
    {dishes, attrs_map} = attrs |> Map.new() |> Map.pop(:dishes)
    attrs_map = resolve_prep_ref(attrs_map, refs)
    persist_slot_update(slot, attrs_map, dishes)
  end

  defp resolve_prep_ref(attrs_map, refs) do
    case Map.pop(attrs_map, :prep_session_ref) do
      {nil, attrs} ->
        attrs

      {ref, attrs} ->
        case Map.fetch(refs, ref) do
          {:ok, prep_session_id} ->
            attrs
            |> Map.put(:prep_session_id, prep_session_id)
            |> Map.put(:leftover_of_slot_id, nil)

          :error ->
            Repo.rollback({:unknown_prep_session, ref})
        end
    end
  end

  defp persist_slot_update(slot, attrs_map, dishes) do
    case update_slot_internal(slot, attrs_map, clear_dishes: not is_list(dishes)) do
      {:ok, updated_slot} ->
        if is_list(dishes), do: persist_slot_dishes(updated_slot, dishes)
        :ok

      {:error, changeset} ->
        Repo.rollback(changeset)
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
    readiness_blockers(list_slots(week_plan), list_prep_sessions(week_plan))
  end

  def readiness_blockers(slots) when is_list(slots), do: readiness_blockers(slots, [])

  @doc """
  Slot and prep-session completeness problems as `{subject, reason}` pairs.

  Slot subjects are `%Slot{}`; prep subjects are `%PrepSession{}`. A leftover
  consumer is ready only when its producer slot or prep session has a recipe.
  """
  def readiness_blockers(slots, prep_sessions) when is_list(slots) and is_list(prep_sessions) do
    by_id = Map.new(slots, &{&1.id, &1})
    prep_by_id = Map.new(prep_sessions, &{&1.id, &1})
    dishes = list_dishes_for_slots(slots)

    Enum.flat_map(slots, &slot_blockers(&1, by_id, prep_by_id, dishes)) ++
      Enum.flat_map(prep_sessions, &prep_blockers/1)
  end

  @doc "True when every slot and prep session is complete. Does not imply the waste gate passed."
  def slots_ready?(%WeekPlan{} = week_plan), do: readiness_blockers(week_plan) == []
  def slots_ready?(slots) when is_list(slots), do: readiness_blockers(slots) == []

  # ---------------------------------------------------------------------------
  # Internals
  # ---------------------------------------------------------------------------

  defp fetch_week_plan(%WeekPlan{id: id}), do: get_week_plan(id)
  defp fetch_week_plan(id) when is_integer(id), do: get_week_plan(id)
  defp fetch_week_plan(_other), do: nil

  defp approval_readiness(%WeekPlan{} = week_plan) do
    slots = list_slots(week_plan)
    readiness = readiness_blockers(week_plan)

    cond do
      slots == [] ->
        {:error, {:blocked, [{:week_plan, :no_slots}]}}

      readiness == [] ->
        :ok

      true ->
        {:error,
         {:blocked,
          Enum.map(readiness, fn
            {%Slot{} = slot, reason} -> {:slot, slot, reason}
            {%PrepSession{} = prep, reason} -> {:prep, prep, reason}
          end)}}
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
    Mise.Freezer.InternalApi.release_for_plan(week_plan.id)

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

  defp slot_blockers(%Slot{source: :skip}, _by_id, _prep_by_id, _dishes), do: []

  defp slot_blockers(%Slot{source: :planned} = slot, _by_id, _prep_by_id, dishes) do
    slot_dishes = Map.get(dishes, slot.id, [])
    has_dish? = slot_dishes != [] or not is_nil(slot.recipe_id)

    []
    |> add_blocker(slot, is_nil(slot.cook_user_id), :no_cook)
    |> add_blocker(slot, not has_dish?, :no_recipe)
    |> add_blocker(slot, not main_ok?(slot, slot_dishes), :needs_main)
  end

  defp slot_blockers(
         %Slot{source: :leftover, prep_session_id: prep_session_id} = slot,
         _by_id,
         prep_by_id,
         _dishes
       )
       when not is_nil(prep_session_id) do
    case Map.get(prep_by_id, prep_session_id) do
      nil -> [{slot, :no_leftover_source}]
      %PrepSession{recipe_id: nil} -> [{slot, :leftover_source_without_recipe}]
      %PrepSession{} -> []
    end
  end

  defp slot_blockers(%Slot{source: :leftover} = slot, by_id, _prep_by_id, _dishes) do
    producer = Map.get(by_id, slot.leftover_of_slot_id)

    cond do
      is_nil(producer) -> [{slot, :no_leftover_source}]
      is_nil(producer.recipe_id) -> [{slot, :leftover_source_without_recipe}]
      true -> []
    end
  end

  defp prep_blockers(%PrepSession{} = prep) do
    []
    |> add_blocker(prep, is_nil(prep.cook_user_id), :no_prep_cook)
    |> add_blocker(prep, is_nil(prep.recipe_id), :no_prep_recipe)
  end

  defp main_ok?(%Slot{slot_type: slot_type}, _dishes) when slot_type not in [:lunch, :dinner],
    do: true

  defp main_ok?(%Slot{slot_type: slot_type}, dishes) when slot_type in [:lunch, :dinner] do
    Enum.any?(dishes, fn
      %SlotDish{part: :main} -> true
      %SlotDish{recipe: %{role: :entree}} -> true
      _ -> false
    end)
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

  defp validate_prep_references(changeset) do
    case validate_user_reference(changeset, :cook_user_id) do
      {:ok, changeset} -> validate_recipe_reference(changeset, :recipe_id)
      {:error, _} = error -> error
    end
  end

  # A prep link is only meaningful on a leftover slot, and it must belong to
  # the same plan. The changeset already clears a stale slot link when a prep
  # link is present, so the two producer forms cannot both win.
  # Moving a prep day after one of its consumers would leave that leftover
  # pointing into the future. Refuse the edit instead of silently breaking it.
  defp validate_prep_consumers(changeset, %PrepSession{} = prep) do
    case Ecto.Changeset.get_field(changeset, :date) do
      %Date{} = prep_date ->
        consumer_dates =
          Slot
          |> where([s], s.prep_session_id == ^prep.id)
          |> select([s], s.date)
          |> Repo.all()

        if Enum.any?(consumer_dates, &(Date.compare(&1, prep_date) == :lt)) do
          {:error,
           Ecto.Changeset.add_error(changeset, :date, "must not be after a meal it feeds")}
        else
          {:ok, changeset}
        end

      _other ->
        {:ok, changeset}
    end
  end

  defp validate_prep_link(changeset, %Slot{} = slot) do
    case Ecto.Changeset.get_field(changeset, :prep_session_id) do
      nil ->
        {:ok, changeset}

      prep_session_id ->
        case get_prep_session(prep_session_id) do
          nil ->
            {:error, Ecto.Changeset.add_error(changeset, :prep_session_id, "does not exist")}

          %PrepSession{week_plan_id: week_plan_id, date: prep_date}
          when week_plan_id == slot.week_plan_id ->
            validate_prep_date(changeset, prep_date)

          %PrepSession{} ->
            {:error,
             Ecto.Changeset.add_error(
               changeset,
               :prep_session_id,
               "must come from the same week"
             )}
        end
    end
  end

  defp validate_prep_date(changeset, prep_date) do
    case Ecto.Changeset.get_field(changeset, :date) do
      %Date{} = slot_date ->
        if Date.compare(prep_date, slot_date) == :gt do
          {:error,
           Ecto.Changeset.add_error(
             changeset,
             :prep_session_id,
             "must not be after the leftover meal"
           )}
        else
          {:ok, changeset}
        end

      _other ->
        {:ok, changeset}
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

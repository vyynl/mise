defmodule Mise.ShoppingList do
  @moduledoc """
  The household shopping list (`mise-spec.md` §3, "Shopping list").

  This context owns `shopping_lists` and `shopping_items`. It reads recipes
  through `Mise.Recipes.InternalApi`, ingredients only through the recipe lines
  it is given, and approval/slots through `Mise.WeekPlans.InternalApi`; it never
  writes another context's tables.

  ## Two lists, one store

  The rolling/manual list and the items derived from an approved week plan live
  in the same table. `source` distinguishes them (`:plan_generated` vs.
  `:rolling`/`:manual`/`:chat`), and only plan-generated rows are reconciled by
  `sync_for_plan/1`. Rolling and manual items are never touched by a plan
  approval, edit or unapproval. `:rolling` and `:chat` are reserved vocabulary
  today; the manual add form writes `:manual`.

  Plan-generated rows should be **checked** when bought, or removed by
  unapproving/editing the plan. The UI does not expose per-row delete or category
  moves for them because reconciliation would re-create the row or revert the
  category on the next sync. `clear_bought/1` is the explicit bulk action that
  removes every checked row from the active list, including checked
  plan-generated rows; a later plan reconciliation can re-add a still-planned
  item. A future "I already have this" action should record a dismissed key
  rather than hard-delete the derived row.

  ## Derivation, not duplication

  `sync_for_plan/1` is the only plan → list path:

    * an approved plan adds/updates unchecked plan-generated items for every
      **planned producer slot** and every **prep session** (pairings are not
      recipe ingredient lines, so they are excluded structurally; spices are
      included, with no macro fields). A prep session is counted once with its
      batch size, not once per leftover consumer;
    * an unapproved (or edited, which revokes approval) plan removes unchecked
      plan-generated items and keeps checked ones as purchase history;
    * a re-sync is idempotent, keyed by `ingredient:<id>:<unit>` or
      `raw:<name>:<unit>`.

  Every resolved recipe amount converts through the ingredient conversion
  pipeline (mass, volume via density or unit conversion, count via the count
  factor) into grams before aggregation. Requirements for the same ingredient
  are summed across all recipes and then rounded once to the ingredient's
  default purchase unit (`ceil(required_g / default_grams_per_unit)`), matching
  the planner's waste math. Only unconvertible lines fall back to their own
  quantity/unit. A missing amount stays nil, never a guessed weight.

  ## Master list

  `shopping_master_items` is the household's recurring-item checklist: every
  catalog ingredient and every manual item name ever logged, with a default
  quantity and unit. Checking a master row adds a rolling shopping item with
  that default; unchecking removes the rolling/manual rows. Master rows persist
  after a shopping item is deleted, so "ever logged" survives cleanup. Plan
  rows cannot be removed from the master toggle because plan reconciliation is
  authoritative.

  ## Live co-edit and optimistic updates

  Every committed write broadcasts on `#{inspect(__MODULE__)}`'s topic. The
  LiveView reloads on the message. The checkbox handler updates socket assigns
  first and restores them if the write is rejected; the revert path is tested.

  Approval and unapproval surfaces must call `sync_for_plan/1`. The shopping
  list never polls the planner on its own schedule.

  ## Offline replay

  `replay_operation/2` and `replay_batch/2` are the typed replay boundary for
  the PWA outbox. Each call re-authorizes the actor and applies a validated
  `Mise.ShoppingList.Replay` operation by client UUID:

    * `add` is idempotent: an existing UUID returns `:unchanged`;
    * `check` sets the explicit desired state (last-write-wins per field), it is
      **not** the live compare-and-set toggle;
    * `update` is per-field last-write-wins;
    * a row deleted by `sync_for_plan/1` (or removed by a partner) is
      `:superseded`, not an error;
    * plan-generated rows stay check-only: `delete`/`update` are refused with
      `{:error, :plan_generated_item}`.

  A batch applies in order and broadcasts once after the whole batch, so other
  open clients reload exactly once. See
  `docs/ADRs/0010-offline-replay.md`.
  """

  import Ecto.Query

  alias Mise.Accounts
  alias Mise.Accounts.User
  alias Mise.Categories
  alias Mise.Ingredients.Ingredient
  alias Mise.Ingredients.InternalApi, as: IngredientsApi
  alias Mise.Recipes.InternalApi, as: RecipesApi
  alias Mise.Repo
  alias Mise.ShoppingList.{Item, List, MasterItem, Replay}
  alias Mise.WeekPlans.InternalApi, as: WeekPlansApi

  @pubsub Mise.PubSub
  @topic "shopping:household"
  @default_list_name "Household list"

  # ---------------------------------------------------------------------------
  # Reads
  # ---------------------------------------------------------------------------

  @doc "The active household list, or nil before the first write."
  def default_list, do: Repo.get_by(List, name: @default_list_name)

  @doc """
  Items in the active list, grouped-ready order.

  Options: `:checked`, `true`/`false` to filter; omit for every item.
  """
  def list_items(opts \\ []) do
    case default_list() do
      nil ->
        []

      list ->
        Item
        |> where([i], i.shopping_list_id == ^list.id)
        |> filter_checked(Keyword.get(opts, :checked))
        |> order_by([i], asc: i.category, asc: i.display_order, asc: i.name)
        |> Repo.all()
    end
  end

  def get_item(id) when is_integer(id), do: Repo.get(Item, id)
  def get_item(_id), do: nil

  @doc """
  Finds an item by its client-generated UUID.

  The offline outbox is keyed on this value, never the integer id or the name.
  An unknown or malformed UUID returns nil; replay treats that as superseded.
  """
  def get_item_by_uuid(uuid) when is_binary(uuid) do
    case Ecto.UUID.cast(uuid) do
      {:ok, canonical} -> Repo.get_by(Item, uuid: canonical)
      :error -> nil
    end
  end

  def get_item_by_uuid(_uuid), do: nil

  @doc "Plan-generated items for a week plan (checked and unchecked)."
  def plan_items(%Mise.WeekPlans.WeekPlan{id: week_plan_id}) do
    Item
    |> where([i], i.week_plan_id == ^week_plan_id and i.source == :plan_generated)
    |> order_by([i], asc: i.category, asc: i.name)
    |> Repo.all()
  end

  def plan_items(_plan), do: []

  @doc "Every ingredient and item name ever logged, sorted for the Master view."
  def list_master_items do
    ensure_master_catalog()

    Repo.all(
      from m in MasterItem,
        order_by: [asc: m.category, asc: m.name]
    )
  end

  @doc "Master entries with whether each item is currently on the shopping list."
  def list_master_entries do
    items = list_items()
    by_ingredient = Enum.group_by(Enum.filter(items, & &1.ingredient_id), & &1.ingredient_id)
    by_name = Enum.group_by(items, &name_key(&1.name))

    Enum.map(list_master_items(), fn item ->
      by_id =
        if is_nil(item.ingredient_id),
          do: [],
          else: Map.get(by_ingredient, item.ingredient_id, [])

      matching =
        (by_id ++ Map.get(by_name, item.name_key, []))
        |> Enum.uniq_by(& &1.id)

      %{
        item: item,
        checked: matching != [],
        plan_only: matching != [] and Enum.all?(matching, &(&1.source == :plan_generated))
      }
    end)
  end

  def get_master_item(id) when is_integer(id), do: Repo.get(MasterItem, id)
  def get_master_item(_id), do: nil

  @doc """
  Groups items by category for rendering.

  Every category is returned in catalog order, including empty categories, so
  the UI can keep the store-layout sections visible. Within a category, items
  are sorted alphabetically by name.
  """
  def grouped_by_category(items) when is_list(items) do
    grouped = Enum.group_by(items, & &1.category)

    Categories.categories()
    |> Enum.map(fn category ->
      sorted =
        grouped
        |> Map.get(category, [])
        |> Enum.sort_by(&{String.downcase(&1.name), &1.name, &1.id})

      {category, sorted}
    end)
  end

  # ---------------------------------------------------------------------------
  # Manual / rolling writes
  # ---------------------------------------------------------------------------

  @doc "Adds a manual (or rolling) item. The name is required."
  def add_item(attrs, %User{} = user) do
    attrs = Map.new(attrs)

    with {:ok, user} <- authorize(user),
         {:ok, list} <- ensure_default_list(),
         {:ok, name} <- required_name(attrs[:name]) do
      category = category_for(attrs[:category], name)

      result =
        %Item{}
        |> Item.changeset(
          Map.merge(attrs, %{
            shopping_list_id: list.id,
            uuid: Ecto.UUID.generate(),
            name: name,
            category: category,
            source: :manual,
            created_by_id: user.id
          })
        )
        |> Repo.insert()

      case result do
        {:ok, item} -> ensure_master_from_item(item)
        _other -> :ok
      end

      announce(result, user)
    end
  end

  def add_item(_attrs, _user), do: {:error, :forbidden}

  @doc """
  Edits a manual/rolling item's fields.

  Plan-generated rows are derived and reconciliation owns their fields; editing
  one is refused here as well as in the UI and the replay boundary.
  """
  def update_item(%Item{source: :plan_generated}, _attrs, %User{} = user) do
    with {:ok, _user} <- authorize(user), do: {:error, :plan_generated_item}
  end

  def update_item(%Item{} = item, attrs, %User{} = user) do
    with {:ok, user} <- authorize(user) do
      item
      |> update_item_with_category(attrs)
      |> announce(user)
    end
  end

  def update_item(_item, _attrs, _user), do: {:error, :forbidden}

  defp update_item_with_category(%Item{} = item, attrs) do
    Repo.transaction(fn -> persist_item_update(item, attrs) end)
  end

  defp persist_item_update(item, attrs) do
    case item |> Item.changeset(attrs) |> Repo.update() do
      {:ok, updated} -> sync_linked_or_rollback(item, updated)
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp sync_linked_or_rollback(item, updated) do
    case sync_linked_category(item, updated) do
      {:ok, updated} -> updated
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  # Dragging a linked shopping row changes the catalog category too; an
  # unlinked manual row only updates its own row. Pantry writes go through the
  # Ingredients boundary, never this context's SQL.
  defp sync_linked_category(%Item{category: same}, %Item{category: same} = updated),
    do: {:ok, updated}

  defp sync_linked_category(%Item{} = before, %Item{category: category} = updated) do
    with :ok <- update_linked_ingredient(before, category) do
      update_master_category(updated, category)
      {:ok, updated}
    end
  end

  defp update_linked_ingredient(%Item{ingredient_id: nil}, _category), do: :ok

  defp update_linked_ingredient(%Item{ingredient_id: ingredient_id}, category) do
    case IngredientsApi.update_category(ingredient_id, category) do
      {:ok, _ingredient} -> :ok
      {:error, :not_found} -> :ok
      {:error, _reason} -> {:error, :ingredient_category_failed}
    end
  end

  defp update_master_category(%Item{name: name, ingredient_id: ingredient_id}, category) do
    key = name_key(name)

    query = from(m in MasterItem, where: m.name_key == ^key)

    query =
      if is_nil(ingredient_id) do
        query
      else
        from(m in query, or_where: m.ingredient_id == ^ingredient_id)
      end

    Repo.update_all(query, set: [category: category, updated_at: now()])
  end

  @doc "Checks or unchecks an item. Recording the checker is idempotent."
  def check_item(%Item{checked: checked} = item, %User{} = user, checked) do
    with {:ok, _user} <- authorize(user), do: {:ok, item}
  end

  def check_item(%Item{} = item, %User{} = user, checked?) do
    with {:ok, user} <- authorize(user) do
      item
      |> Item.changeset(check_attrs(user, checked?))
      |> Repo.update()
      |> announce(user)
    end
  end

  def check_item(_item, _user, _checked?), do: {:error, :forbidden}

  @doc """
  Optimistic checkbox write: toggles only when the stored state still matches
  the state the caller saw.

  A concurrent co-editor changing the same item returns `{:error, :stale}`;
  the LiveView restores its previous assigns and reloads. The compare-and-set
  is one SQL statement, so the check and write cannot interleave.
  """
  def toggle_item(id, %User{} = user, expected_checked) when is_integer(id) do
    with {:ok, user} <- authorize(user) do
      {count, _} =
        Item
        |> where([i], i.id == ^id and i.checked == ^expected_checked)
        |> Repo.update_all(set: check_set(user, not expected_checked))

      case count do
        1 ->
          item = get_item(id)
          broadcast_change(user.id)
          {:ok, item}

        0 ->
          {:error, :stale}
      end
    end
  end

  def toggle_item(_id, _user, _expected_checked), do: {:error, :forbidden}

  @doc """
  Deletes a manual/rolling item. Any household member may remove a line.

  Plan-generated rows are refused: they are removed by unapproving or editing
  the plan so reconciliation stays authoritative. The UI hides the control, the
  chat handler clarifies, and replay gets the same refusal.
  """
  def delete_item(%Item{source: :plan_generated}, %User{} = user) do
    with {:ok, _user} <- authorize(user), do: {:error, :plan_generated_item}
  end

  def delete_item(%Item{} = item, %User{} = user) do
    with {:ok, user} <- authorize(user) do
      item
      |> Repo.delete()
      |> announce(user)
    end
  end

  def delete_item(_item, _user), do: {:error, :forbidden}

  @doc """
  Removes every bought item from the current shopping list.

  This is the explicit "Clear bought" action: all checked rows in the active
  list are removed, including checked plan-generated rows. The next plan
  reconciliation can recreate a plan row if the plan still calls for it.

  Returns `{:ok, count}`; the removal is announced so other open lists reload.
  """
  def clear_bought(%User{} = user) do
    with {:ok, user} <- authorize(user),
         {:ok, list} <- ensure_default_list() do
      {count, _} =
        Repo.delete_all(
          from i in Item,
            where: i.shopping_list_id == ^list.id and i.checked == true
        )

      broadcast_change(user.id)
      {:ok, count}
    end
  end

  def clear_bought(_user), do: {:error, :forbidden}

  @doc """
  Updates a master item's default quantity and unit.

  The default is used the next time the master checkbox adds the item to the
  shopping list.
  """
  def update_master_item(id, attrs, %User{} = user) do
    with {:ok, user} <- authorize(user),
         {:ok, master} <- fetch_master(id) do
      attrs = normalize_master_attrs(attrs)

      case master |> MasterItem.changeset(attrs) |> Repo.update() do
        {:ok, updated} ->
          broadcast_change(user.id)
          {:ok, updated}

        {:error, _reason} = error ->
          error
      end
    end
  end

  def update_master_item(_id, _attrs, _user), do: {:error, :forbidden}

  @doc """
  Moves a master item to another category.

  Linked catalog ingredients move with it through the Ingredients boundary and
  matching non-plan rows on the active shopping list follow the new category so
  both views stay in sync. A master item whose active rows are all
  plan-generated refuses the move with `{:error, :plan_generated_item}`; plan
  rows stay on their plan category until reconciliation updates them.
  """
  def move_master_item(id, category, %User{} = user) do
    with {:ok, user} <- authorize(user),
         {:ok, category} <- normalize_category(category),
         {:ok, master} <- fetch_master(id) do
      move_master_if_needed(master, category, user)
    end
  end

  def move_master_item(_id, _category, _user), do: {:error, :forbidden}

  defp move_master_if_needed(%MasterItem{category: category} = master, category, _user),
    do: {:ok, master}

  defp move_master_if_needed(%MasterItem{} = master, category, user) do
    case move_master_transaction(master, category) do
      {:ok, updated} ->
        broadcast_change(user.id)
        {:ok, updated}

      {:error, _reason} = error ->
        error
    end
  end

  defp move_master_transaction(%MasterItem{} = master, category) do
    Repo.transaction(fn ->
      matching = active_matching_items(master)

      if plan_only?(matching) do
        Repo.rollback(:plan_generated_item)
      else
        persist_master_move(master, category, matching)
      end
    end)
  end

  defp plan_only?([_ | _] = matching),
    do: Enum.all?(matching, &(&1.source == :plan_generated))

  defp plan_only?(_matching), do: false

  defp persist_master_move(master, category, matching) do
    with {:ok, updated} <- update_master_category_row(master, category),
         :ok <- update_master_ingredient_category(master, category) do
      update_matching_item_categories(matching, category)
      updated
    else
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp update_master_category_row(%MasterItem{} = master, category) do
    master
    |> MasterItem.changeset(%{category: category})
    |> Repo.update()
  end

  defp update_master_ingredient_category(%MasterItem{ingredient_id: nil}, _category), do: :ok

  defp update_master_ingredient_category(%MasterItem{ingredient_id: ingredient_id}, category) do
    case IngredientsApi.update_category(ingredient_id, category) do
      {:ok, _ingredient} -> :ok
      {:error, :not_found} -> :ok
      {:error, _reason} -> {:error, :ingredient_category_failed}
    end
  end

  defp active_matching_items(%MasterItem{} = master) do
    case default_list() do
      nil ->
        []

      list ->
        Item
        |> where([i], i.shopping_list_id == ^list.id)
        |> Repo.all()
        |> Enum.filter(&item_matches_master?(&1, master))
    end
  end

  defp update_matching_item_categories(items, category) do
    ids =
      items
      |> Enum.reject(&(&1.source == :plan_generated))
      |> Enum.map(& &1.id)

    if ids != [] do
      Repo.update_all(
        from(i in Item, where: i.id in ^ids),
        set: [category: category, updated_at: now()]
      )
    end

    :ok
  end

  @doc """
  Adds or removes a master item on the current shopping list.

  Checking adds a `:rolling` item with the master default quantity/unit;
  unchecking removes the matching rolling/manual/chat rows. A row that exists
  only because of an approved plan refuses removal with
  `{:error, :plan_generated_item}`.
  """
  def toggle_master_item(id, %User{} = user) do
    with {:ok, user} <- authorize(user),
         {:ok, master} <- fetch_master(id),
         {:ok, list} <- ensure_default_list() do
      items = Repo.all(from i in Item, where: i.shopping_list_id == ^list.id)
      matching = Enum.filter(items, &item_matches_master?(&1, master))
      removable = Enum.reject(matching, &(&1.source == :plan_generated))

      cond do
        matching == [] ->
          add_master_to_list(master, list, user)

        removable == [] ->
          {:error, :plan_generated_item}

        true ->
          ids = Enum.map(removable, & &1.id)
          {count, _} = Repo.delete_all(from i in Item, where: i.id in ^ids)
          broadcast_change(user.id)
          {:ok, :removed, count}
      end
    end
  end

  def toggle_master_item(_id, _user), do: {:error, :forbidden}

  @doc """
  Adds a recipe's core ingredients to the active list at their master default
  quantities and units.

  Already-present master entries are skipped. New rows are `:rolling` items.
  Returns `{:ok, %{added: n, skipped: n}}`.
  """
  def add_recipe_to_list(recipe_id, %User{} = user) when is_integer(recipe_id) do
    with {:ok, user} <- authorize(user),
         recipe when not is_nil(recipe) <- RecipesApi.get_recipe(recipe_id),
         {:ok, list} <- ensure_default_list(),
         {:ok, stats} <- add_recipe_transaction(list, recipe, user) do
      announce_recipe_add(stats, user)
      {:ok, stats}
    else
      nil -> {:error, :not_found}
      {:error, _reason} = error -> error
    end
  end

  def add_recipe_to_list(_recipe_id, _user), do: {:error, :forbidden}

  defp add_recipe_transaction(list, recipe, user) do
    Repo.transaction(fn -> add_recipe_lines(list, recipe, user) end)
  end

  defp announce_recipe_add(%{added: added}, user) when added > 0, do: broadcast_change(user.id)
  defp announce_recipe_add(_stats, _user), do: :ok

  # ---------------------------------------------------------------------------
  # Offline replay
  # ---------------------------------------------------------------------------

  @replay_batch_limit 100

  @doc """
  Applies one offline operation after re-authorizing `actor`.

  Accepts a validated `Mise.ShoppingList.Replay` value or the raw operation map
  the outbox posts. Returns:

    * `{:ok, :applied, item}`: a row changed;
    * `{:ok, :unchanged, item}`: an idempotent replay, nothing changed;
    * `{:ok, :superseded, nil}`: the row is gone (for example reconciliation
      removed a plan row); treat the operation as settled, not failed;
    * `{:error, :plan_generated_item}`: plan rows are check-only;
    * `{:error, %Ecto.Changeset{}}`: the payload was valid but the row was not;
    * `{:error, :forbidden}`: the actor no longer exists.
  """
  def replay_operation(operation, %User{} = user) do
    with {:ok, op} <- Replay.new(operation) do
      case apply_replay(op, user) do
        {:ok, :applied, _item} = result ->
          broadcast_change(user.id)
          result

        result ->
          result
      end
    end
  end

  def replay_operation(_operation, _user), do: {:error, :forbidden}

  @doc """
  Applies an ordered batch of offline operations.

  Each operation is authorized and applied in list order; one failure does not
  abort the rest. When anything was applied the batch broadcasts once on the
  shopping topic. Results are maps with `:index`, `:op`, `:uuid`, `:status`
  (`:applied`, `:unchanged`, `:superseded`, `:rejected`, `:forbidden`) and
  `:reason`, so the client can drop settled ops and keep only a transport
  failure for retry.
  """
  def replay_batch(operations, %User{} = user) when is_list(operations) do
    if length(operations) > @replay_batch_limit do
      {:error, :batch_too_large}
    else
      results =
        operations
        |> Enum.with_index()
        |> Enum.map(fn {operation, index} -> apply_batch_operation(operation, user, index) end)

      if Enum.any?(results, &(&1.status == :applied)), do: broadcast_change(user.id)
      {:ok, results}
    end
  end

  def replay_batch(_operations, _user), do: {:error, :forbidden}

  defp apply_batch_operation(operation, user, index) do
    case Replay.new(operation) do
      {:ok, op} ->
        batch_result(index, op, apply_replay(op, user))

      {:error, _reason} ->
        %{index: index, op: nil, uuid: nil, status: :rejected, reason: :invalid_operation}
    end
  end

  defp batch_result(index, %Replay{} = op, {:ok, status, _item}),
    do: replay_result(index, op, status, nil)

  defp batch_result(index, %Replay{} = op, {:error, :forbidden}),
    do: replay_result(index, op, :forbidden, :forbidden)

  defp batch_result(index, %Replay{} = op, {:error, %Ecto.Changeset{}}),
    do: replay_result(index, op, :rejected, :invalid_fields)

  defp batch_result(index, %Replay{} = op, {:error, reason}),
    do: replay_result(index, op, :rejected, reason)

  defp replay_result(index, %Replay{} = op, status, reason) do
    %{index: index, op: op.op, uuid: op.uuid, status: status, reason: reason}
  end

  defp apply_replay(%Replay{op: :add} = op, user), do: replay_add(op, user)
  defp apply_replay(%Replay{op: :check} = op, user), do: replay_check(op, user)
  defp apply_replay(%Replay{op: :update} = op, user), do: replay_update(op, user)
  defp apply_replay(%Replay{op: :delete} = op, user), do: replay_delete(op, user)
  defp apply_replay(_op, _user), do: {:error, :invalid_operation}

  defp replay_add(%Replay{uuid: uuid, fields: fields}, user) do
    with {:ok, user} <- authorize(user) do
      case get_item_by_uuid(uuid) do
        %Item{} = item -> {:ok, :unchanged, item}
        nil -> insert_replayed_item(uuid, fields, user)
      end
    end
  end

  defp insert_replayed_item(uuid, fields, user) do
    with {:ok, list} <- ensure_default_list(),
         {:ok, name} <- required_name(fields["name"]) do
      attrs = %{
        shopping_list_id: list.id,
        uuid: uuid,
        name: name,
        category: category_for(fields["category"], name),
        quantity: fields["quantity"],
        unit: clean_text(fields["unit"]),
        notes: clean_text(fields["notes"]),
        display_order: fields["display_order"] || 0,
        source: :manual,
        created_by_id: user.id
      }

      case %Item{} |> Item.changeset(attrs) |> Repo.insert() do
        {:ok, item} ->
          ensure_master_from_item(item)
          {:ok, :applied, item}

        {:error, changeset} ->
          replay_insert_error(changeset, uuid)
      end
    end
  end

  # A concurrent replay of the same UUID loses the unique index race; use the
  # winner rather than surfacing a duplicate.
  defp replay_insert_error(%Ecto.Changeset{errors: errors} = changeset, uuid) do
    if Keyword.has_key?(errors, :uuid) do
      case get_item_by_uuid(uuid) do
        %Item{} = item -> {:ok, :unchanged, item}
        nil -> {:error, changeset}
      end
    else
      {:error, changeset}
    end
  end

  defp replay_check(%Replay{uuid: uuid, fields: fields}, user) do
    with {:ok, user} <- authorize(user) do
      case get_item_by_uuid(uuid) do
        nil -> {:ok, :superseded, nil}
        %Item{} = item -> set_replayed_check(item, user, fields["checked"])
      end
    end
  end

  defp set_replayed_check(%Item{checked: checked} = item, _user, checked),
    do: {:ok, :unchanged, item}

  defp set_replayed_check(item, user, checked) do
    safely_apply(fn ->
      item
      |> Item.changeset(check_attrs(user, checked))
      |> Repo.update()
      |> case do
        {:ok, updated} -> {:ok, :applied, updated}
        {:error, changeset} -> {:error, changeset}
      end
    end)
  end

  defp replay_update(%Replay{uuid: uuid, fields: fields}, user) do
    with {:ok, _user} <- authorize(user) do
      case get_item_by_uuid(uuid) do
        nil -> {:ok, :superseded, nil}
        %Item{source: :plan_generated} -> {:error, :plan_generated_item}
        %Item{} = item -> update_replayed_item(item, fields)
      end
    end
  end

  defp update_replayed_item(item, fields) do
    attrs = replay_update_attrs(fields)
    changeset = Item.changeset(item, attrs)

    if changeset.changes == %{} do
      {:ok, :unchanged, item}
    else
      safely_apply(fn -> apply_replay_update(item, attrs) end)
    end
  end

  defp apply_replay_update(item, attrs) do
    case update_item_with_category(item, attrs) do
      {:ok, updated} -> {:ok, :applied, updated}
      {:error, %Ecto.Changeset{} = changeset} -> {:error, changeset}
      {:error, reason} -> {:error, reason}
    end
  end

  defp replay_delete(%Replay{uuid: uuid}, user) do
    with {:ok, _user} <- authorize(user) do
      case get_item_by_uuid(uuid) do
        nil -> {:ok, :superseded, nil}
        %Item{source: :plan_generated} -> {:error, :plan_generated_item}
        %Item{} = item -> delete_replayed_item(item)
      end
    end
  end

  defp delete_replayed_item(item) do
    safely_apply(fn ->
      case Repo.delete(item) do
        {:ok, deleted} -> {:ok, :applied, deleted}
        {:error, changeset} -> {:error, changeset}
      end
    end)
  end

  # Reconciliation or a partner can delete the row between our read and write.
  # Ecto raises when an UPDATE/DELETE matches zero rows; that is the documented
  # "superseded" case, not a crash.
  defp safely_apply(fun) do
    fun.()
  rescue
    Ecto.StaleEntryError -> {:ok, :superseded, nil}
  end

  defp replay_update_attrs(fields) do
    %{}
    |> put_replay_field(fields, "name", :name, &trim_text/1)
    |> put_replay_field(fields, "quantity", :quantity, & &1)
    |> put_replay_field(fields, "unit", :unit, &clean_text/1)
    |> put_replay_field(fields, "category", :category, & &1)
    |> put_replay_field(fields, "notes", :notes, &clean_text/1)
    |> put_replay_field(fields, "display_order", :display_order, & &1)
  end

  defp put_replay_field(acc, fields, key, attr, transform) do
    case Map.fetch(fields, key) do
      {:ok, value} -> Map.put(acc, attr, transform.(value))
      :error -> acc
    end
  end

  # ---------------------------------------------------------------------------
  # Plan derivation
  # ---------------------------------------------------------------------------

  @doc """
  Reconciles the list with a week plan's approval state.

  Approved: adds/updates unchecked plan-generated items and removes ones no
  longer needed. Not approved: removes unchecked plan-generated items. Checked
  plan items are always preserved. Returns
  `{:ok, %{added: n, updated: n, removed: n, kept: n}}`.
  """
  def sync_for_plan(week_plan_or_id) do
    with {:ok, plan} <- load_plan(week_plan_or_id) do
      if WeekPlansApi.approved?(plan) do
        reconcile(plan)
      else
        remove_plan_items(plan)
      end
    end
  end

  @doc """
  Removes unchecked plan-generated items for a plan, keeping checked ones.

  This is the unapproval path; `sync_for_plan/1` calls it when the plan is not
  approved.
  """
  def remove_plan_items(week_plan_or_id) do
    with {:ok, plan} <- load_plan(week_plan_or_id) do
      result =
        Repo.transaction(fn ->
          kept = checked_plan_item_count(plan)
          {removed, _} = Repo.delete_all(unchecked_plan_items_query(plan))
          %{added: 0, updated: 0, removed: removed, kept: kept}
        end)

      with {:ok, stats} <- result do
        announce_if_changed(stats)
        {:ok, stats}
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Live co-edit
  # ---------------------------------------------------------------------------

  @doc "Subscribes the caller to shopping-list changes."
  def subscribe, do: Phoenix.PubSub.subscribe(@pubsub, @topic)

  @doc "Broadcasts a committed change so other open lists reload."
  def broadcast_change(actor_id) do
    Phoenix.PubSub.broadcast(@pubsub, @topic, {:shopping_list_changed, actor_id})
  end

  # ---------------------------------------------------------------------------
  # Internals
  # ---------------------------------------------------------------------------

  defp load_plan(%Mise.WeekPlans.WeekPlan{id: id}), do: load_plan(id)

  defp load_plan(id) when is_integer(id) do
    case WeekPlansApi.get_week_plan(id) do
      nil -> {:error, :not_found}
      plan -> {:ok, plan}
    end
  end

  defp load_plan(_other), do: {:error, :not_found}

  defp reconcile(plan) do
    with {:ok, list} <- ensure_default_list() do
      desired = desired_items(plan)
      result = Repo.transaction(fn -> do_reconcile(plan, list, desired) end)

      with {:ok, stats} <- result do
        announce_if_changed(stats)
        {:ok, stats}
      end
    end
  end

  defp do_reconcile(plan, list, desired) do
    existing = plan_items(plan)
    stats = reconcile_existing(existing, desired)
    existing_keys = MapSet.new(existing, & &1.key)

    new_items = Enum.reject(desired, fn {key, _attrs} -> MapSet.member?(existing_keys, key) end)
    Enum.each(new_items, fn {_key, attrs} -> insert_plan_item!(list, plan, attrs) end)

    %{stats | added: stats.added + length(new_items)}
  end

  defp reconcile_existing(existing, desired) do
    Enum.reduce(existing, empty_stats(), fn item, stats ->
      reconcile_item(item, desired, stats)
    end)
  end

  defp reconcile_item(item, desired, stats) do
    case Map.get(desired, item.key) do
      nil -> remove_or_keep(item, stats)
      attrs -> update_or_keep(item, attrs, stats)
    end
  end

  defp remove_or_keep(%Item{checked: true}, stats), do: %{stats | kept: stats.kept + 1}

  defp remove_or_keep(item, stats) do
    {:ok, _deleted} = Repo.delete(item)
    %{stats | removed: stats.removed + 1}
  end

  defp update_or_keep(%Item{checked: true}, _attrs, stats),
    do: %{stats | kept: stats.kept + 1}

  defp update_or_keep(item, attrs, stats) do
    case item |> Item.changeset(item_attrs(attrs)) |> Repo.update() do
      {:ok, _updated} -> %{stats | updated: stats.updated + 1}
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp empty_stats, do: %{added: 0, updated: 0, removed: 0, kept: 0}

  defp announce_if_changed(stats) do
    if stats_changed?(stats), do: broadcast_change(nil)
  end

  defp stats_changed?(stats), do: stats.added + stats.updated + stats.removed > 0

  defp insert_plan_item!(list, plan, attrs) do
    case insert_plan_item(list, plan, attrs) do
      {:ok, item} -> item
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp insert_plan_item(list, plan, attrs) do
    case %Item{}
         |> Item.changeset(
           Map.merge(attrs, %{
             shopping_list_id: list.id,
             uuid: Ecto.UUID.generate(),
             source: :plan_generated,
             week_plan_id: plan.id,
             checked: false
           })
         )
         |> Repo.insert() do
      {:ok, item} ->
        ensure_master_from_item(item)
        {:ok, item}

      {:error, _reason} = error ->
        error
    end
  end

  defp item_attrs(attrs) do
    Map.take(attrs, [:name, :ingredient_id, :category, :quantity, :unit, :notes, :display_order])
  end

  defp desired_items(plan) do
    slots = WeekPlansApi.slots(plan)
    prep_sessions = WeekPlansApi.prep_sessions(plan)
    dishes = WeekPlansApi.dishes(plan)

    cooked_dishes =
      slots
      |> Enum.filter(&(&1.source == :planned))
      |> Enum.flat_map(fn slot ->
        Map.get(dishes, slot.id, [])
        |> Enum.filter(&(&1.source == :cooked and not is_nil(&1.recipe_id)))
        |> Enum.map(&{slot, &1})
      end)

    prep_recipe_ids =
      prep_sessions
      |> Enum.filter(&(not is_nil(&1.recipe_id)))
      |> Enum.map(& &1.recipe_id)

    recipe_ids =
      (Enum.map(cooked_dishes, fn {_slot, dish} -> dish.recipe_id end) ++ prep_recipe_ids)
      |> Enum.uniq()

    recipes = RecipesApi.get_recipes(recipe_ids)

    acc =
      slots
      |> Enum.filter(&(&1.source == :planned))
      |> Enum.reduce(%{}, fn slot, acc ->
        collect_slot_dishes(slot, dishes, recipes, acc)
      end)

    prep_sessions
    |> Enum.reduce(acc, fn prep, acc -> collect_prep(prep, recipes, acc) end)
    |> Enum.map(fn {key, entry} -> {key, finalize(entry)} end)
    |> Map.new()
  end

  defp collect_slot_dishes(slot, dishes, recipes, acc) do
    slot_dishes = Map.get(dishes, slot.id, [])

    selected_ids =
      slot_dishes
      |> Enum.map(& &1.recipe_id)
      |> Enum.reject(&is_nil/1)

    slot_dishes
    |> Enum.filter(&(&1.source == :cooked))
    |> Enum.reduce(acc, fn dish, acc ->
      collect_dish_recipe(dish, recipes, selected_ids, acc)
    end)
  end

  defp collect_dish_recipe(dish, recipes, selected_ids, acc) do
    case Map.get(recipes, dish.recipe_id) do
      nil ->
        acc

      recipe ->
        exclude = selected_ids -- [dish.recipe_id]
        collect_recipe(recipe, max(dish.batch_size || 1, 1), acc, exclude)
    end
  end

  defp collect_prep(prep, recipes, acc) do
    case Map.get(recipes, prep.recipe_id) do
      nil -> acc
      recipe -> collect_recipe(recipe, max(prep.batch_size || 1, 1), acc, [])
    end
  end

  defp collect_recipe(recipe, batch, acc, exclude_component_ids) do
    recipe
    |> RecipesApi.expanded_ingredients(exclude_component_ids: exclude_component_ids)
    |> Enum.reduce(acc, fn %{line: line, factor: factor}, acc ->
      scaled_batch = Decimal.mult(Decimal.new(batch), factor)
      collect_line(line, scaled_batch, acc)
    end)
  end

  # Ingredient requirements convert to grams and accumulate before purchase
  # units are rounded, so two recipes needing 75 g each buy one onion, and a
  # count line and a gram line for the same ingredient become one row in that
  # ingredient's default purchase unit. That is the same order of operations as
  # the planner's waste audit.
  defp collect_line(%{ingredient: %Ingredient{} = ingredient} = line, batch, acc) do
    entry = ingredient_entry(ingredient, line, batch)
    Map.update(acc, entry.key, entry, &merge_entry(&1, entry))
  end

  defp collect_line(%{ingredient: nil} = line, batch, acc) do
    raw = clean_text(Map.get(line, :raw_text)) || "Ingredient"
    unit = clean_text(Map.get(line, :unit))

    entry = %{
      key: "raw:#{name_key(raw)}:#{unit || "none"}",
      name: raw,
      ingredient_id: nil,
      category: Categories.infer(raw),
      unit: unit,
      notes: Map.get(line, :raw_text),
      display_order: Map.get(line, :display_order) || 0,
      mode: :line,
      grams: nil,
      grams_per_unit: nil,
      count_per_purchase_unit: nil,
      quantity: multiplied(Map.get(line, :quantity), batch)
    }

    Map.update(acc, entry.key, entry, &merge_entry(&1, entry))
  end

  defp collect_line(_line, _batch, acc), do: acc

  defp ingredient_entry(%Ingredient{} = ingredient, line, batch) do
    base = base_entry(ingredient, line)
    quantity = multiplied(Map.get(line, :quantity), batch)
    line_unit = clean_text(Map.get(line, :unit))
    grams = line_grams(ingredient, line, batch)

    if purchase_unit?(ingredient) and not is_nil(grams) do
      purchase_entry(
        base,
        ingredient,
        grams,
        ingredient.default_unit,
        ingredient.default_grams_per_unit
      )
    else
      fallback_entry(base, ingredient, line, quantity, line_unit, grams)
    end
  end

  defp fallback_entry(base, ingredient, line, quantity, line_unit, grams) do
    cond do
      count_amount?(line) ->
        count_entry(
          base,
          ingredient,
          quantity,
          line_unit || ingredient.default_unit,
          line
        )

      purchase_quantity?(ingredient, line, line_unit) ->
        purchase_entry(
          base,
          ingredient,
          Decimal.mult(quantity, ingredient.default_grams_per_unit),
          ingredient.default_unit,
          ingredient.default_grams_per_unit
        )

      not is_nil(grams) ->
        grams_entry(base, ingredient, grams, line)

      true ->
        line_entry(base, ingredient, quantity, line_unit, line)
    end
  end

  defp purchase_quantity?(ingredient, line, line_unit) do
    purchase_unit?(ingredient) and not is_nil(Map.get(line, :quantity)) and
      same_unit?(line_unit, ingredient.default_unit)
  end

  # The recipe line usually already carries grams from the import/edit
  # conversion pipeline. Older or manually inserted lines may not, so run the
  # same pipeline here before falling back to the raw quantity.
  defp line_grams(%Ingredient{} = ingredient, line, batch) do
    case Map.get(line, :grams) do
      nil ->
        quantity = Map.get(line, :quantity)

        if is_nil(quantity) do
          nil
        else
          {grams, _source} =
            IngredientsApi.grams_for(
              ingredient,
              quantity,
              clean_text(Map.get(line, :unit)),
              Map.get(line, :amount_dimension)
            )

          multiplied(grams, batch)
        end

      grams ->
        multiplied(grams, batch)
    end
  end

  defp count_amount?(line) do
    Map.get(line, :amount_dimension) == :count and not is_nil(Map.get(line, :quantity))
  end

  defp base_entry(ingredient, line) do
    %{
      key: nil,
      name: ingredient.canonical_name,
      ingredient_id: ingredient.id,
      category: ingredient_category(ingredient),
      unit: nil,
      notes: nil,
      display_order: Map.get(line, :display_order) || 0,
      mode: :line,
      grams: nil,
      grams_per_unit: nil,
      count_per_purchase_unit: nil,
      quantity: nil
    }
  end

  defp purchase_entry(base, ingredient, grams, unit, grams_per_unit) do
    %{
      base
      | key: "ingredient:#{ingredient.id}:#{unit}",
        unit: unit,
        mode: :purchase,
        grams: grams,
        grams_per_unit: grams_per_unit
    }
  end

  defp count_entry(base, ingredient, quantity, unit, line) do
    %{
      base
      | key: "ingredient:#{ingredient.id}:count:#{unit}",
        unit: unit,
        mode: :count,
        quantity: quantity,
        notes: Map.get(line, :raw_text),
        count_per_purchase_unit: count_per_purchase_unit(ingredient, unit)
    }
  end

  defp count_per_purchase_unit(ingredient, unit) do
    cond do
      not is_nil(ingredient.count_per_purchase_unit) and
          Decimal.compare(ingredient.count_per_purchase_unit, Decimal.new(0)) == :gt ->
        ingredient.count_per_purchase_unit

      ingredient.default_unit == unit ->
        Decimal.new(1)

      true ->
        nil
    end
  end

  defp grams_entry(base, ingredient, grams, line) do
    %{
      base
      | key: "ingredient:#{ingredient.id}:g",
        unit: "g",
        mode: :grams,
        grams: grams,
        notes: Map.get(line, :raw_text)
    }
  end

  defp line_entry(base, ingredient, quantity, line_unit, line) do
    %{
      base
      | key: "ingredient:#{ingredient.id}:#{line_unit || "none"}",
        unit: line_unit,
        mode: :line,
        quantity: quantity,
        notes: Map.get(line, :raw_text)
    }
  end

  defp same_unit?(nil, _default_unit), do: true
  defp same_unit?(unit, default_unit), do: unit == default_unit

  defp purchase_unit?(%Ingredient{} = ingredient) do
    not is_nil(ingredient.default_unit) and not is_nil(ingredient.default_grams_per_unit) and
      Decimal.compare(ingredient.default_grams_per_unit, Decimal.new(0)) == :gt
  end

  defp finalize(%{mode: :purchase} = entry) do
    entry
    |> Map.put(:quantity, purchase_units(entry.grams, entry.grams_per_unit))
    |> Map.drop([:mode, :grams, :grams_per_unit, :count_per_purchase_unit])
  end

  defp finalize(%{mode: :count} = entry) do
    entry
    |> Map.put(:quantity, count_units(entry.quantity, entry.count_per_purchase_unit))
    |> Map.drop([:mode, :grams, :grams_per_unit, :count_per_purchase_unit])
  end

  defp finalize(%{mode: :grams} = entry) do
    entry
    |> Map.put(:quantity, entry.grams)
    |> Map.drop([:mode, :grams, :grams_per_unit, :count_per_purchase_unit])
  end

  defp finalize(entry),
    do: Map.drop(entry, [:mode, :grams, :grams_per_unit, :count_per_purchase_unit])

  defp purchase_units(grams, grams_per_unit) do
    grams
    |> Decimal.div(grams_per_unit)
    |> Decimal.round(0, :up)
    |> Decimal.to_integer()
    |> Decimal.new()
  end

  defp count_units(nil, _per_unit), do: nil

  defp count_units(quantity, nil), do: quantity

  defp count_units(quantity, per_unit) do
    quantity
    |> Decimal.div(per_unit)
    |> Decimal.round(0, :up)
    |> Decimal.mult(per_unit)
  end

  defp multiplied(nil, _batch), do: nil

  defp multiplied(decimal, %Decimal{} = batch), do: Decimal.mult(decimal, batch)
  defp multiplied(decimal, batch), do: Decimal.mult(decimal, Decimal.new(batch))

  defp merge_entry(existing, incoming) do
    %{
      existing
      | mode: preferred_mode(existing.mode, incoming.mode),
        quantity: add_quantities(existing.quantity, incoming.quantity),
        grams: add_quantities(existing.grams, incoming.grams),
        grams_per_unit: existing.grams_per_unit || incoming.grams_per_unit,
        count_per_purchase_unit:
          existing.count_per_purchase_unit || incoming.count_per_purchase_unit,
        notes: existing.notes || incoming.notes
    }
  end

  defp preferred_mode(:purchase, _mode), do: :purchase
  defp preferred_mode(_mode, :purchase), do: :purchase
  defp preferred_mode(:count, _mode), do: :count
  defp preferred_mode(_mode, :count), do: :count
  defp preferred_mode(:grams, _mode), do: :grams
  defp preferred_mode(_mode, :grams), do: :grams
  defp preferred_mode(mode, _incoming), do: mode

  defp add_quantities(nil, quantity), do: quantity
  defp add_quantities(quantity, nil), do: quantity
  defp add_quantities(left, right), do: Decimal.add(left, right)

  defp ingredient_category(%Ingredient{category: category, canonical_name: name}) do
    if category in Categories.categories(), do: category, else: Categories.infer(name)
  end

  defp ensure_default_list do
    case default_list() do
      nil -> create_default_list()
      list -> {:ok, list}
    end
  end

  defp fetch_master(id) do
    case get_master_item(id) do
      %MasterItem{} = master -> {:ok, master}
      nil -> {:error, :not_found}
    end
  end

  defp normalize_master_attrs(attrs) when is_map(attrs) do
    attrs = Map.new(attrs)

    %{
      default_quantity: blank_to_nil(Map.get(attrs, :default_quantity)),
      unit: clean_text(Map.get(attrs, :unit))
    }
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value),
    do: if(String.trim(value) == "", do: nil, else: value)

  defp blank_to_nil(value), do: value

  defp add_master_to_list(%MasterItem{} = master, list, user) do
    case insert_rolling_item(master, list, user) do
      {:ok, item} ->
        broadcast_change(user.id)
        {:ok, :added, item}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  defp insert_rolling_item(%MasterItem{} = master, list, user) do
    attrs = %{
      shopping_list_id: list.id,
      uuid: Ecto.UUID.generate(),
      name: master.name,
      ingredient_id: master.ingredient_id,
      category: master.category,
      quantity: master.default_quantity,
      unit: master.unit,
      source: :rolling,
      created_by_id: user.id
    }

    %Item{} |> Item.changeset(attrs) |> Repo.insert()
  end

  defp add_recipe_lines(list, recipe, user) do
    items = Repo.all(from i in Item, where: i.shopping_list_id == ^list.id)

    {added, skipped, _items, _seen} =
      recipe
      |> RecipesApi.core_ingredients()
      |> Enum.reduce({0, 0, items, MapSet.new()}, fn line, acc ->
        add_recipe_line(line, list, user, acc)
      end)

    %{added: added, skipped: skipped}
  end

  defp add_recipe_line(line, list, user, {added, skipped, items, seen}) do
    case line_master(line) do
      {:ok, master} ->
        maybe_insert_recipe_master(master, list, user, {added, skipped, items, seen})

      :skip ->
        {added, skipped + 1, items, seen}
    end
  end

  defp maybe_insert_recipe_master(master, list, user, {added, skipped, items, seen}) do
    key = master.name_key

    if MapSet.member?(seen, key) or Enum.any?(items, &item_matches_master?(&1, master)) do
      {added, skipped + 1, items, seen}
    else
      insert_recipe_master(master, list, user, key, {added, skipped, items, seen})
    end
  end

  defp insert_recipe_master(master, list, user, key, {added, skipped, items, seen}) do
    case insert_rolling_item(master, list, user) do
      {:ok, item} ->
        {added + 1, skipped, [item | items], MapSet.put(seen, key)}

      {:error, changeset} ->
        Repo.rollback(changeset)
    end
  end

  defp line_master(%{ingredient: %Ingredient{} = ingredient}) do
    ensure_master_from_ingredient(ingredient)

    case Repo.get_by(MasterItem, name_key: name_key(ingredient.canonical_name)) do
      %MasterItem{} = master -> {:ok, master}
      nil -> :skip
    end
  end

  defp line_master(line) do
    case clean_text(Map.get(line, :raw_text)) do
      nil -> :skip
      raw -> raw_master(raw, line)
    end
  end

  defp raw_master(raw, line) do
    key = name_key(raw)

    case Repo.get_by(MasterItem, name_key: key) do
      %MasterItem{} = master -> {:ok, master}
      nil -> insert_raw_master(raw, line, key)
    end
  end

  defp insert_raw_master(raw, line, key) do
    attrs = %{
      name: raw,
      name_key: key,
      category: Categories.infer(raw),
      default_quantity: Map.get(line, :quantity) || Decimal.new(1),
      unit: clean_text(Map.get(line, :unit))
    }

    case %MasterItem{} |> MasterItem.changeset(attrs) |> Repo.insert() do
      {:ok, master} -> {:ok, master}
      {:error, _changeset} -> :skip
    end
  end

  defp ensure_master_catalog do
    existing = Repo.all(MasterItem) |> Map.new(&{&1.name_key, &1})

    desired =
      ((IngredientsApi.list_ingredients() |> Enum.map(&master_attrs_from_ingredient/1)) ++
         (list_items() |> Enum.map(&master_attrs_from_item/1)))
      |> Enum.reduce(%{}, fn attrs, acc ->
        Map.update(acc, attrs.name_key, attrs, &merge_master_attrs(&1, attrs))
      end)

    now = DateTime.utc_now() |> DateTime.truncate(:second)

    inserts =
      desired
      |> Enum.reject(fn {key, _attrs} -> Map.has_key?(existing, key) end)
      |> Enum.map(fn {_key, attrs} ->
        attrs
        |> Map.put(:inserted_at, now)
        |> Map.put(:updated_at, now)
      end)

    if inserts != [] do
      Repo.insert_all(MasterItem, inserts, on_conflict: :nothing)
    end

    Enum.each(desired, fn {key, attrs} ->
      case Map.get(existing, key) do
        %MasterItem{} = master -> enrich_master_item(master, attrs)
        nil -> :ok
      end
    end)

    :ok
  end

  defp master_attrs_from_ingredient(%Ingredient{} = ingredient) do
    %{
      name: ingredient.canonical_name,
      name_key: name_key(ingredient.canonical_name),
      ingredient_id: ingredient.id,
      category: category_for(ingredient.category, ingredient.canonical_name),
      default_quantity: if(ingredient.default_unit, do: Decimal.new(1), else: nil),
      unit: ingredient.default_unit
    }
  end

  defp master_attrs_from_item(%Item{} = item) do
    %{
      name: item.name,
      name_key: name_key(item.name),
      ingredient_id: item.ingredient_id,
      category: item.category,
      default_quantity: item.quantity || if(item.unit, do: Decimal.new(1), else: nil),
      unit: item.unit
    }
  end

  defp merge_master_attrs(first, second) do
    %{
      name: first.name,
      name_key: first.name_key,
      ingredient_id: first.ingredient_id || second.ingredient_id,
      category: first.category || second.category,
      default_quantity: first.default_quantity || second.default_quantity,
      unit: first.unit || second.unit
    }
  end

  defp ensure_master_from_ingredient(%Ingredient{} = ingredient) do
    upsert_master_item(master_attrs_from_ingredient(ingredient))
  end

  defp ensure_master_from_item(%Item{} = item) do
    upsert_master_item(master_attrs_from_item(item))
  end

  defp upsert_master_item(attrs) do
    case Repo.get_by(MasterItem, name_key: attrs.name_key) do
      %MasterItem{} = existing ->
        enrich_master_item(existing, attrs)

      nil ->
        %MasterItem{}
        |> MasterItem.changeset(attrs)
        |> Repo.insert(on_conflict: :nothing)

        :ok
    end
  end

  defp enrich_master_item(%MasterItem{} = existing, attrs) do
    updates =
      %{}
      |> maybe_put_master(:ingredient_id, existing.ingredient_id, attrs[:ingredient_id])
      |> maybe_put_master(:unit, existing.unit, attrs[:unit])
      |> maybe_put_master(
        :default_quantity,
        existing.default_quantity,
        attrs[:default_quantity]
      )

    if updates != %{} do
      existing |> MasterItem.changeset(updates) |> Repo.update()
    end

    :ok
  end

  defp maybe_put_master(acc, _field, existing, _new) when not is_nil(existing), do: acc
  defp maybe_put_master(acc, _field, _existing, nil), do: acc
  defp maybe_put_master(acc, field, _existing, new), do: Map.put(acc, field, new)

  defp item_matches_master?(%Item{} = item, %MasterItem{} = master) do
    (not is_nil(master.ingredient_id) and item.ingredient_id == master.ingredient_id) or
      name_key(item.name) == master.name_key
  end

  defp create_default_list do
    case %List{} |> List.changeset(%{name: @default_list_name}) |> Repo.insert() do
      {:ok, list} ->
        {:ok, list}

      {:error, %Ecto.Changeset{errors: errors}} ->
        recover_default_list(errors)
    end
  end

  # A concurrent first write can lose the unique race; use the winner.
  defp recover_default_list(errors) do
    if Keyword.has_key?(errors, :name) do
      existing_default_list()
    else
      {:error, :list_unavailable}
    end
  end

  defp existing_default_list do
    case default_list() do
      nil -> {:error, :list_unavailable}
      list -> {:ok, list}
    end
  end

  defp authorize(%User{id: id}) do
    case Accounts.get_user(id) do
      %User{} = user -> {:ok, user}
      nil -> {:error, :forbidden}
    end
  end

  defp required_name(name) when is_binary(name) do
    case String.trim(name) do
      "" -> {:error, :name_required}
      trimmed -> {:ok, trimmed}
    end
  end

  defp required_name(_name), do: {:error, :name_required}

  defp category_for(category, _name) when is_atom(category) and not is_nil(category),
    do: category

  defp category_for(category, name) when is_binary(category) do
    case String.trim(category) do
      "" -> Categories.infer(name)
      value -> value
    end
  end

  defp category_for(_category, name), do: Categories.infer(name)

  defp normalize_category(category) when is_atom(category) do
    if category in Categories.categories(),
      do: {:ok, category},
      else: {:error, :invalid_category}
  end

  defp normalize_category(category) when is_binary(category) do
    case Enum.find(Categories.categories(), &(Atom.to_string(&1) == category)) do
      nil -> {:error, :invalid_category}
      match -> {:ok, match}
    end
  end

  defp normalize_category(_category), do: {:error, :invalid_category}

  defp filter_checked(query, nil), do: query
  defp filter_checked(query, checked), do: where(query, [i], i.checked == ^checked)

  defp unchecked_plan_items_query(plan) do
    from i in Item,
      where:
        i.week_plan_id == ^plan.id and i.source == :plan_generated and
          i.checked == false
  end

  defp checked_plan_item_count(plan) do
    Repo.aggregate(
      from(i in Item,
        where: i.week_plan_id == ^plan.id and i.source == :plan_generated and i.checked == true
      ),
      :count
    )
  end

  defp announce({:ok, item}, user) do
    broadcast_change(user.id)
    {:ok, item}
  end

  defp announce({:error, reason}, _user), do: {:error, reason}

  defp check_attrs(user, true), do: %{checked: true, checked_by_id: user.id, checked_at: now()}
  defp check_attrs(_user, false), do: %{checked: false, checked_by_id: nil, checked_at: nil}

  defp check_set(user, true),
    do: [checked: true, checked_by_id: user.id, checked_at: now(), updated_at: now()]

  defp check_set(_user, false),
    do: [checked: false, checked_by_id: nil, checked_at: nil, updated_at: now()]

  defp clean_text(nil), do: nil

  defp clean_text(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp clean_text(_value), do: nil

  defp trim_text(value) when is_binary(value), do: String.trim(value)
  defp trim_text(value), do: value

  defp name_key(name) do
    name
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "_")
    |> String.trim("_")
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end

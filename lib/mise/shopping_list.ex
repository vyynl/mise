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
  override for them because reconciliation would re-create the row or revert the
  category on the next sync. A future "I already have this" action should record
  a dismissed key rather than hard-delete the derived row.

  ## Derivation, not duplication

  `sync_for_plan/1` is the only plan → list path:

    * an approved plan adds/updates unchecked plan-generated items for every
      **planned producer slot** (pairings are not recipe ingredient lines, so
      they are excluded structurally; spices are included, with no macro
      fields);
    * an unapproved (or edited, which revokes approval) plan removes unchecked
      plan-generated items and keeps checked ones as purchase history;
    * a re-sync is idempotent, keyed by `ingredient:<id>:<unit>` or
      `raw:<name>:<unit>`.

  Quantities are whole purchase units when the ingredient has one
  (`ceil(required_g / grams_per_unit)`), matching the planner's waste math;
  otherwise grams or the line's own quantity/unit. A missing amount stays nil —
  never a guessed weight.

  ## Live co-edit and optimistic updates

  Every committed write broadcasts on `#{inspect(__MODULE__)}`'s topic. The
  LiveView reloads on the message. The checkbox handler updates socket assigns
  first and restores them if the write is rejected; the revert path is tested.

  Approval and unapproval surfaces must call `sync_for_plan/1`. The shopping
  list never polls the planner on its own schedule.
  """

  import Ecto.Query

  alias Mise.Accounts
  alias Mise.Accounts.User
  alias Mise.Ingredients.Categories
  alias Mise.Ingredients.Ingredient
  alias Mise.Recipes.InternalApi, as: RecipesApi
  alias Mise.Repo
  alias Mise.ShoppingList.{Item, List}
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

  Options: `:checked` — `true`/`false` to filter; omit for every item.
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

  @doc "Plan-generated items for a week plan (checked and unchecked)."
  def plan_items(%Mise.WeekPlans.WeekPlan{id: week_plan_id}) do
    Item
    |> where([i], i.week_plan_id == ^week_plan_id and i.source == :plan_generated)
    |> order_by([i], asc: i.category, asc: i.name)
    |> Repo.all()
  end

  def plan_items(_plan), do: []

  @doc """
  Groups items by category for rendering.

  Categories appear in the catalog order; within a category, unchecked items
  come first, then `display_order`, then name.
  """
  def grouped_by_category(items) when is_list(items) do
    order =
      Map.new(Enum.with_index(Categories.categories()), fn {category, index} ->
        {category, index}
      end)

    items
    |> Enum.group_by(& &1.category)
    |> Enum.sort_by(fn {category, _items} -> Map.get(order, category, 99) end)
    |> Enum.map(fn {category, items} ->
      {category, Enum.sort_by(items, &{&1.checked, &1.display_order, &1.name})}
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
      |> announce(user)
    end
  end

  def add_item(_attrs, _user), do: {:error, :forbidden}

  @doc "Edits a manual/rolling item's fields."
  def update_item(%Item{} = item, attrs, %User{} = user) do
    with {:ok, user} <- authorize(user) do
      item
      |> Item.changeset(attrs)
      |> Repo.update()
      |> announce(user)
    end
  end

  def update_item(_item, _attrs, _user), do: {:error, :forbidden}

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

  @doc "Deletes an item. Any household member may remove a line."
  def delete_item(%Item{} = item, %User{} = user) do
    with {:ok, user} <- authorize(user) do
      item
      |> Repo.delete()
      |> announce(user)
    end
  end

  def delete_item(_item, _user), do: {:error, :forbidden}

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
    %Item{}
    |> Item.changeset(
      Map.merge(attrs, %{
        shopping_list_id: list.id,
        uuid: Ecto.UUID.generate(),
        source: :plan_generated,
        week_plan_id: plan.id,
        checked: false
      })
    )
    |> Repo.insert()
  end

  defp item_attrs(attrs) do
    Map.take(attrs, [:name, :ingredient_id, :category, :quantity, :unit, :notes, :display_order])
  end

  defp desired_items(plan) do
    slots = WeekPlansApi.slots(plan)

    producers =
      Enum.filter(slots, &(&1.source == :planned and not is_nil(&1.recipe_id)))

    recipes =
      producers
      |> Enum.map(& &1.recipe_id)
      |> Enum.uniq()
      |> RecipesApi.get_recipes()

    producers
    |> Enum.reduce(%{}, fn slot, acc -> collect_slot(slot, recipes, acc) end)
    |> Enum.map(fn {key, entry} -> {key, finalize(entry)} end)
    |> Map.new()
  end

  defp collect_slot(slot, recipes, acc) do
    case Map.get(recipes, slot.recipe_id) do
      nil ->
        acc

      recipe ->
        collect_recipe(recipe, max(slot.batch_size || 1, 1), acc)
    end
  end

  defp collect_recipe(recipe, batch, acc) do
    recipe
    |> RecipesApi.core_ingredients()
    |> Enum.reduce(acc, fn line, acc -> collect_line(line, batch, acc) end)
  end

  # Ingredient requirements are accumulated in grams before purchase units are
  # rounded, so two recipes needing 75 g each buy one onion, not two. That is
  # the same order of operations as the planner's waste audit.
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
      quantity: multiplied(Map.get(line, :quantity), batch)
    }

    Map.update(acc, entry.key, entry, &merge_entry(&1, entry))
  end

  defp collect_line(_line, _batch, acc), do: acc

  defp ingredient_entry(%Ingredient{} = ingredient, line, batch) do
    base = base_entry(ingredient, line)
    grams = Map.get(line, :grams)
    quantity = Map.get(line, :quantity)
    line_unit = clean_text(Map.get(line, :unit))

    cond do
      purchase_unit?(ingredient) and not is_nil(grams) ->
        purchase_entry(
          base,
          ingredient,
          multiplied(grams, batch),
          ingredient.default_unit,
          ingredient.default_grams_per_unit
        )

      purchase_unit?(ingredient) and not is_nil(quantity) and
          same_unit?(line_unit, ingredient.default_unit) ->
        purchase_entry(
          base,
          ingredient,
          multiplied(quantity, batch)
          |> Decimal.mult(ingredient.default_grams_per_unit),
          ingredient.default_unit,
          ingredient.default_grams_per_unit
        )

      not is_nil(grams) ->
        grams_entry(base, ingredient, multiplied(grams, batch), line)

      true ->
        line_entry(base, ingredient, multiplied(quantity, batch), line_unit, line)
    end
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
    |> Map.drop([:mode, :grams, :grams_per_unit])
  end

  defp finalize(%{mode: :grams} = entry) do
    entry
    |> Map.put(:quantity, entry.grams)
    |> Map.drop([:mode, :grams, :grams_per_unit])
  end

  defp finalize(entry), do: Map.drop(entry, [:mode, :grams, :grams_per_unit])

  defp purchase_units(grams, grams_per_unit) do
    grams
    |> Decimal.div(grams_per_unit)
    |> Decimal.round(0, :up)
    |> Decimal.to_integer()
    |> Decimal.new()
  end

  defp multiplied(nil, _batch), do: nil

  defp multiplied(decimal, batch) do
    Decimal.mult(decimal, Decimal.new(batch))
  end

  defp merge_entry(existing, incoming) do
    %{
      existing
      | mode: preferred_mode(existing.mode, incoming.mode),
        quantity: add_quantities(existing.quantity, incoming.quantity),
        grams: add_quantities(existing.grams, incoming.grams),
        grams_per_unit: existing.grams_per_unit || incoming.grams_per_unit,
        notes: existing.notes || incoming.notes
    }
  end

  defp preferred_mode(:purchase, _mode), do: :purchase
  defp preferred_mode(_mode, :purchase), do: :purchase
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

  defp name_key(name) do
    name
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "_")
    |> String.trim("_")
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end

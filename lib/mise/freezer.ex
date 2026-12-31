defmodule Mise.Freezer do
  @moduledoc """
  Freezer portion inventory and the approval ledger.

  A batch records cooked portions remaining (`portions_remaining`) and the date
  it was cooked. Portions are reserved in drafts without deducting, deducted
  once when a week plan is approved, and returned for future unconsumed meals
  when approval is revoked. All writes live here; the planner reads through
  `Mise.Freezer.InternalApi`.
  """

  import Ecto.Query

  alias Mise.Accounts.User
  alias Mise.Freezer.{Batch, Deduction}
  alias Mise.Recipes.InternalApi, as: RecipesApi
  alias Mise.Repo

  def list_batches do
    Repo.all(from b in Batch, order_by: [asc: b.cooked_on, asc: b.id])
  end

  def list_available do
    Repo.all(
      from b in Batch,
        where: b.portions_remaining > 0,
        order_by: [asc: b.cooked_on, asc: b.id]
    )
  end

  def get_batch(id) when is_integer(id), do: Repo.get(Batch, id)
  def get_batch(_), do: nil

  @doc "Creates a freezer batch from explicit portions or recipe cook completion."
  def create_batch(attrs, %User{} = user) do
    attrs = Map.new(attrs)
    recipe_id = attr_int(attrs, :recipe_id)
    recipe = recipe_id && RecipesApi.get_recipe(recipe_id)
    portions = attr_int(attrs, :portions) || attr_int(attrs, :portions_initial)
    initial = attr_int(attrs, :portions_initial) || portions
    remaining = attr_int(attrs, :portions_remaining) || portions

    if is_integer(initial) and is_integer(remaining) do
      %Batch{}
      |> Batch.changeset(%{
        recipe_id: recipe_id,
        name: blank_to_nil(attr(attrs, :name)) || (recipe && recipe.title),
        cooked_on: date_or_today(attr(attrs, :cooked_on)),
        portions_initial: initial,
        portions_remaining: remaining,
        notes: blank_to_nil(attr(attrs, :notes)),
        created_by_id: user.id
      })
      |> Repo.insert()
    else
      {:error, :invalid_portions}
    end
  end

  def create_batch(_attrs, _user), do: {:error, :forbidden}

  def update_batch(%Batch{} = batch, attrs) do
    batch
    |> Batch.changeset(
      Map.take(Map.new(attrs), [
        :name,
        :cooked_on,
        :portions_initial,
        :portions_remaining,
        :notes,
        :recipe_id
      ])
    )
    |> Repo.update()
  end

  def adjust_portions(%Batch{} = batch, delta) when is_integer(delta) do
    remaining = (batch.portions_remaining || 0) + delta

    if remaining < 0 do
      {:error, :insufficient_portions}
    else
      initial = max(batch.portions_initial || 0, remaining)

      batch
      |> Ecto.Changeset.change(portions_remaining: remaining, portions_initial: initial)
      |> Repo.update()
    end
  end

  def adjust_portions(_batch, _delta), do: {:error, :invalid_portions}

  @doc "Suggested leftover portions after cooking `servings` for `eaters`."
  def suggest_remaining(servings, opts \\ []) do
    batch_size = Keyword.get(opts, :batch_size, 1)
    eaters = Keyword.get(opts, :eaters, 1)
    max((servings || 1) * max(batch_size, 1) - max(eaters, 0), 0)
  end

  @doc "Available portions for a batch after draft usage in this plan."
  def available_for(batch, plan_usage \\ 0) when is_map(batch) do
    max((Map.get(batch, :portions_remaining) || 0) - plan_usage, 0)
  end

  @doc "Whether the entries fit within the batches' remaining portions."
  def validate_allocation(entries, plan_id \\ nil) when is_list(entries) do
    entries
    |> Enum.reject(fn entry -> active_deduction?(plan_id, entry) end)
    |> Enum.group_by(& &1.batch_id)
    |> Enum.reduce_while(:ok, fn {batch_id, rows}, :ok ->
      required = Enum.reduce(rows, 0, &(&1.portions + &2))

      case get_batch(batch_id) do
        nil ->
          {:halt, {:error, {:missing_batch, batch_id}}}

        %Batch{portions_remaining: remaining} when remaining >= required ->
          {:cont, :ok}

        %Batch{portions_remaining: remaining} ->
          {:halt, {:error, {:insufficient, batch_id, remaining, required}}}
      end
    end)
  end

  defp active_deduction?(plan_id, _entry) when not is_integer(plan_id), do: false

  defp active_deduction?(plan_id, entry) do
    Repo.exists?(
      from d in Deduction,
        where:
          d.week_plan_id == ^plan_id and d.slot_id == ^entry.slot_id and
            d.dish_id == ^entry.dish_id and d.batch_id == ^entry.batch_id and
            d.status in [:deducted, :consumed]
    )
  end

  @doc """
  Deducts portions for a plan approval idempotently. Existing active rows for
  the same plan/slot/dish/batch are skipped; returned rows are reactivated.
  """
  def deduct_for_plan(plan_id, entries) when is_integer(plan_id) and is_list(entries) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.transaction(fn ->
      case validate_allocation(entries, plan_id) do
        :ok ->
          Enum.each(entries, &deduct_entry(plan_id, &1, now))
          {:ok, length(entries)}

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
  end

  def deduct_for_plan(_plan_id, _entries), do: {:error, :invalid}

  defp deduct_entry(plan_id, entry, now) do
    existing =
      Repo.get_by(Deduction,
        week_plan_id: plan_id,
        slot_id: entry.slot_id,
        dish_id: entry.dish_id,
        batch_id: entry.batch_id
      )

    case existing do
      %{status: status} when status in [:deducted, :consumed] ->
        :ok

      %Deduction{} = row ->
        row
        |> Deduction.changeset(%{
          status: :deducted,
          deducted_at: now,
          returned_at: nil,
          consumed_at: nil,
          portions: entry.portions,
          meal_date: entry.meal_date
        })
        |> Repo.update!()

        decrement_batch!(entry.batch_id, entry.portions)

      nil ->
        %Deduction{}
        |> Deduction.changeset(%{
          batch_id: entry.batch_id,
          week_plan_id: plan_id,
          slot_id: entry.slot_id,
          dish_id: entry.dish_id,
          meal_date: entry.meal_date,
          portions: entry.portions,
          status: :deducted,
          deducted_at: now
        })
        |> Repo.insert()

        decrement_batch!(entry.batch_id, entry.portions)
    end
  end

  @doc """
  Returns portions for meals not yet eaten (today/future, not marked consumed)
  when a plan's approval is revoked. Past/consumed rows stay deducted so
  re-approving never deducts twice.
  """
  def release_for_plan(plan_id, today \\ Date.utc_today())

  def release_for_plan(plan_id, today) when is_integer(plan_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.transaction(fn ->
      rows =
        Repo.all(
          from d in Deduction,
            where:
              d.week_plan_id == ^plan_id and d.status == :deducted and
                is_nil(d.consumed_at) and d.meal_date >= ^today
        )

      Enum.each(rows, &release_row(&1, now))
      length(rows)
    end)
  end

  def release_for_plan(_plan_id, _today), do: {:ok, 0}

  defp release_row(row, now) do
    case Repo.get(Batch, row.batch_id) do
      nil -> :ok
      batch -> restore_batch(batch, row.portions)
    end

    row
    |> Deduction.changeset(%{status: :returned, returned_at: now})
    |> Repo.update!()
  end

  defp restore_batch(batch, portions) do
    batch
    |> Ecto.Changeset.change(
      portions_remaining:
        min((batch.portions_remaining || 0) + portions, batch.portions_initial || 0)
    )
    |> Repo.update!()
  end

  @doc "Marks freezer portions for a slot/dish as consumed so revocation keeps them."
  def mark_dish_consumed(slot_id, dish_id \\ nil)

  def mark_dish_consumed(slot_id, dish_id) when is_integer(slot_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    query =
      if is_integer(dish_id) do
        from d in Deduction,
          where: d.slot_id == ^slot_id and d.dish_id == ^dish_id and d.status == :deducted
      else
        from d in Deduction, where: d.slot_id == ^slot_id and d.status == :deducted
      end

    Repo.update_all(query, set: [status: :consumed, consumed_at: now, updated_at: now])
    :ok
  end

  def mark_dish_consumed(_slot_id, _dish_id), do: :ok

  defp decrement_batch!(batch_id, portions) do
    case Repo.get(Batch, batch_id) do
      nil ->
        Repo.rollback({:missing_batch, batch_id})

      %Batch{portions_remaining: remaining} when remaining < portions ->
        Repo.rollback(:insufficient_portions)

      %Batch{} = batch ->
        batch
        |> Ecto.Changeset.change(portions_remaining: batch.portions_remaining - portions)
        |> Repo.update!()
    end
  end

  defp attr(attrs, key), do: Map.get(attrs, key) || Map.get(attrs, Atom.to_string(key))
  defp attr_int(attrs, key), do: int_or_nil(attr(attrs, key))

  defp int_or_nil(nil), do: nil
  defp int_or_nil(value) when is_integer(value), do: value

  defp int_or_nil(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp int_or_nil(_), do: nil

  defp date_or_today(nil), do: Date.utc_today()
  defp date_or_today(%Date{} = date), do: date

  defp date_or_today(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> Date.utc_today()
    end
  end

  defp date_or_today(_), do: Date.utc_today()

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(value), do: value
end

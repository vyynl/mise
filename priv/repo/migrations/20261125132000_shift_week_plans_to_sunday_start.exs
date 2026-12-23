defmodule Mise.Repo.Migrations.ShiftWeekPlansToSundayStart do
  use Ecto.Migration

  @moduledoc """
  Moves existing Monday-start plans to Sunday-start household weeks.

  Every slot is re-homed to the Sunday-start week that contains its date. An old
  Monday-Sunday plan therefore splits into the Sunday plan that owns Monday-
  Saturday and the next Sunday plan that owns the old Sunday. Plans are merged
  when two old weeks contribute to the same Sunday week.

  A leftover link that would cross the new week boundary is cleared and the slot
  becomes an unassigned planned meal, so the plan is honest about needing a new
  producer instead of silently carrying an invalid reference. Approvals are
  cleared because the represented week changed.

  Plan-generated shopping rows are detached from the old plan ids instead of
  being cascade-deleted, so checked purchase history survives the re-home.

  This is a one-way product decision; `down` is intentionally a no-op rather
  than pretending the old boundary can be reconstructed without ambiguity.
  """

  def up do
    plans = original_monday_plans()

    Enum.each(plans, &remap_plan/1)

    detach_shopping_history(plans)
    delete_original_plans(plans)
    clear_cross_week_leftovers()
    clear_approvals()
  end

  def down, do: :ok

  defp original_monday_plans do
    %{rows: rows} =
      query!("""
      SELECT id, week_start_date, notes
      FROM week_plans
      ORDER BY week_start_date, id
      """)

    rows
    |> Enum.map(fn [id, start, notes] ->
      %{id: id, start: Date.from_iso8601!(start), notes: notes}
    end)
    |> Enum.reject(&sunday?(&1.start))
  end

  defp remap_plan(plan) do
    %{rows: rows} =
      query!("SELECT id, date FROM week_plan_slots WHERE week_plan_id = ?", [plan.id])

    rows
    |> Enum.map(fn [id, date] -> {id, Date.from_iso8601!(date)} end)
    |> Enum.group_by(fn {_id, date} -> sunday(date) end)
    |> Enum.each(fn {week_start, slots} ->
      dest_id = ensure_plan(week_start, plan.notes)
      slot_ids = Enum.map(slots, &elem(&1, 0))
      move_slots(slot_ids, dest_id)
    end)
  end

  defp ensure_plan(week_start, notes) do
    case query!("SELECT id FROM week_plans WHERE week_start_date = ?", [to_string(week_start)]) do
      %{rows: [[id] | _]} ->
        id

      %{rows: []} ->
        now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

        %{rows: [[id]]} =
          query!(
            """
            INSERT INTO week_plans (week_start_date, notes, inserted_at, updated_at)
            VALUES (?, ?, ?, ?)
            RETURNING id
            """,
            [to_string(week_start), notes, now, now]
          )

        id
    end
  end

  defp move_slots([], _dest_id), do: :ok

  defp move_slots(slot_ids, dest_id) do
    query!(
      "UPDATE week_plan_slots SET week_plan_id = ? WHERE id IN (#{placeholders(slot_ids)})",
      [dest_id | slot_ids]
    )

    :ok
  end

  defp detach_shopping_history([]), do: :ok

  defp detach_shopping_history(plans) do
    ids = Enum.map(plans, & &1.id)

    query!(
      "UPDATE shopping_items SET week_plan_id = NULL WHERE week_plan_id IN (#{placeholders(ids)})",
      ids
    )

    :ok
  end

  defp delete_original_plans([]), do: :ok

  defp delete_original_plans(plans) do
    ids = Enum.map(plans, & &1.id)

    query!(
      "DELETE FROM week_plans WHERE id IN (#{placeholders(ids)})",
      ids
    )

    :ok
  end

  defp clear_cross_week_leftovers do
    query!("""
    UPDATE week_plan_slots
    SET leftover_of_slot_id = NULL,
        source = 'planned',
        recipe_id = NULL
    WHERE source = 'leftover'
      AND leftover_of_slot_id IS NOT NULL
      AND (
        SELECT producer.week_plan_id
        FROM week_plan_slots AS producer
        WHERE producer.id = week_plan_slots.leftover_of_slot_id
      ) != week_plan_id
    """)

    :ok
  end

  defp clear_approvals do
    query!("UPDATE week_plans SET approved_at = NULL, approved_by_id = NULL")
    :ok
  end

  defp placeholders(values), do: values |> Enum.map(fn _ -> "?" end) |> Enum.join(", ")

  defp sunday?(%Date{} = date), do: Date.day_of_week(date) == 7

  defp sunday(%Date{} = date), do: Date.add(date, -rem(Date.day_of_week(date), 7))

  defp query!(sql, params \\ []) do
    Ecto.Adapters.SQL.query!(repo(), sql, params)
  end
end

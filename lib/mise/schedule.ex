defmodule Mise.Schedule do
  @moduledoc """
  Manual household schedule blocks and weekly recurrence expansion.

  Blocks belong to one user and can be one-off or repeat every 1 to 4 weeks on
  the anchor date's weekday, with an optional end date. The planner reads
  blocked minutes through `Mise.Schedule.InternalApi`; the Plan page renders
  the week's occurrences in its calendar preview.
  """

  import Ecto.Query

  alias Mise.Accounts
  alias Mise.Repo
  alias Mise.Schedule.Block
  alias Mise.Week

  @doc "All blocks ordered by anchor date and time."
  def list_blocks do
    Repo.all(from b in Block, order_by: [asc: b.date, asc: b.starts_at, asc: b.title])
  end

  def get_block(id) when is_integer(id), do: Repo.get(Block, id)
  def get_block(_id), do: nil

  def create_block(attrs, %Accounts.User{} = user) do
    attrs = Map.new(attrs) |> Map.put(:user_id, user.id)
    %Block{} |> Block.changeset(attrs) |> Repo.insert()
  end

  def create_block(_attrs, _user), do: {:error, :forbidden}

  def update_block(%Block{} = block, attrs, %Accounts.User{} = user) do
    if allowed?(block, user) do
      block |> Block.changeset(attrs) |> Repo.update()
    else
      {:error, :forbidden}
    end
  end

  def update_block(_block, _attrs, _user), do: {:error, :forbidden}

  def delete_block(%Block{} = block, %Accounts.User{} = user) do
    if allowed?(block, user) do
      Repo.delete(block)
    else
      {:error, :forbidden}
    end
  end

  def delete_block(_block, _user), do: {:error, :forbidden}

  defp allowed?(%Block{user_id: user_id}, %Accounts.User{id: user_id}), do: true
  defp allowed?(_block, %Accounts.User{} = user), do: Accounts.admin?(user)

  @doc """
  Expands every applicable block into concrete occurrences inside the
  Sunday-start week beginning at `week_start`.

  Returns maps `%{block: %Block{}, date: %Date{}}`, sorted chronologically
  with all-day blocks first within each day.
  """
  def occurrences_for_week(%Date{} = week_start) do
    week_start = Week.start(week_start)
    week_end = Date.add(week_start, 6)

    blocks =
      Repo.all(
        from b in Block,
          where:
            b.date <= ^week_end and
              (is_nil(b.ends_on) or b.ends_on >= ^week_start),
          order_by: [asc: b.date, asc: b.starts_at, asc: b.id]
      )

    dates = Week.dates(week_start)

    blocks
    |> Enum.flat_map(fn block ->
      dates
      |> Enum.filter(&occurs_on?(block, &1))
      |> Enum.map(fn date -> %{block: block, date: date} end)
    end)
    |> Enum.sort_by(fn occurrence ->
      {occurrence.date, sort_time(occurrence.block), occurrence.block.id}
    end)
  end

  def occurrences_for_week(_date), do: []

  @doc "Blocked minutes per `{user_id, date}` for the week."
  def blocked_minutes_for_week(%Date{} = week_start) do
    week_start
    |> occurrences_for_week()
    |> Enum.reduce(%{}, fn %{block: block, date: date}, acc ->
      Map.update(acc, {block.user_id, date}, block_minutes(block), &(&1 + block_minutes(block)))
    end)
  end

  def blocked_minutes_for_week(_date), do: %{}

  @doc "Minutes a block occupies; all-day blocks consume the full day."
  def block_minutes(%Block{all_day: true}), do: 1440

  def block_minutes(%Block{starts_at: %Time{} = starts_at, ends_at: %Time{} = ends_at}) do
    max(Time.diff(ends_at, starts_at, :minute), 0)
  end

  def block_minutes(_block), do: 0

  @doc "Human-readable recurrence label for a block."
  def recurrence_label(%Block{repeat_weeks: 0, date: %Date{} = date}) do
    "Once on #{Calendar.strftime(date, "%a %d %b")}"
  end

  def recurrence_label(%Block{repeat_weeks: 1, date: %Date{} = date}),
    do: "Every #{Calendar.strftime(date, "%A")}"

  def recurrence_label(%Block{repeat_weeks: n, date: %Date{} = date})
      when is_integer(n) and n > 1 do
    "Every #{n} weeks on #{Calendar.strftime(date, "%A")}"
  end

  def recurrence_label(_block), do: "Does not repeat"

  defp occurs_on?(%Block{} = block, %Date{} = date) do
    cond do
      Date.compare(date, block.date) == :lt ->
        false

      not is_nil(block.ends_on) and Date.compare(date, block.ends_on) == :gt ->
        false

      block.repeat_weeks in [nil, 0] ->
        Date.compare(date, block.date) == :eq

      is_integer(block.repeat_weeks) and block.repeat_weeks > 0 ->
        rem(Date.diff(date, block.date), 7 * block.repeat_weeks) == 0

      true ->
        false
    end
  end

  defp sort_time(%Block{all_day: true}), do: {0, 0}
  defp sort_time(%Block{starts_at: nil}), do: {0, 0}
  defp sort_time(%Block{starts_at: %Time{} = time}), do: {1, time.hour * 60 + time.minute}
end

defmodule Mise.Router.TurnLog do
  @moduledoc """
  Bounded local turn log.

  Every routed turn records intent, path, latency, integer micro-USD token cost,
  cache flag and outcome. The table keeps the newest
  `config :mise, :router, turn_log_cap` rows (default 5,000); older rows are
  deleted after each insert. There is deliberately no raw message text.
  """

  import Ecto.Query

  alias Mise.Repo
  alias Mise.Router.TurnLog.Entry

  @default_cap 5_000

  @doc "Records a turn and prunes the table to the configured cap."
  def record(attrs) when is_map(attrs) do
    case %Entry{} |> Entry.changeset(attrs) |> Repo.insert() do
      {:ok, entry} ->
        prune()
        {:ok, entry}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Deletes rows older than the newest `cap` rows.

  `cap` defaults to the configured value. Returns the `Repo.delete_all/1` tuple.
  """
  def prune(cap \\ nil) do
    cap = cap || configured_cap()

    if cap > 0 do
      threshold =
        Repo.one(
          from entry in Entry,
            select: entry.id,
            order_by: [desc: entry.id],
            offset: ^(cap - 1),
            limit: 1
        )

      if threshold do
        Repo.delete_all(from entry in Entry, where: entry.id < ^threshold)
      else
        {0, nil}
      end
    else
      {0, nil}
    end
  end

  @doc "Number of retained turns."
  def count, do: Repo.aggregate(Entry, :count)

  defp configured_cap do
    :mise
    |> Application.get_env(:router, [])
    |> Keyword.get(:turn_log_cap, @default_cap)
  end
end

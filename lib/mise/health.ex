defmodule Mise.Health do
  @moduledoc """
  Cheap liveness probe for container/orchestrator health checks.

  Only confirms the application can reach its database. It deliberately runs a
  single `SELECT 1` instead of a full integrity scan so a frequent probe stays
  cheap regardless of database size; backups perform their own integrity check.
  """

  alias Mise.Repo

  @doc """
  Returns `:ok` when the database answers a simple query, otherwise
  `{:error, reason}`.
  """
  def check do
    case Repo.query("SELECT 1", [], timeout: 5_000) do
      {:ok, %{rows: [[1]]}} -> :ok
      {:ok, _result} -> {:error, :unexpected_result}
      {:error, reason} -> {:error, reason}
    end
  end
end

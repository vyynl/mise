defmodule MiseWeb.HealthController do
  @moduledoc """
  Unauthenticated liveness probe for the container/orchestrator.

  It answers only "is this instance able to reach its database?", never any
  household data. A failure returns 503 with no error details. The Docker image
  and the Portainer stack use this endpoint in their health checks; TLS, DNS and
  routing remain the operator's responsibility (ADR 0013).
  """

  use MiseWeb, :controller

  def show(conn, _params) do
    case database_check() do
      :ok ->
        json(conn, %{status: "ok"})

      {:error, _reason} ->
        conn
        |> put_status(:service_unavailable)
        |> json(%{status: "unavailable"})
    end
  end

  defp database_check do
    case Mise.Repo.query("PRAGMA quick_check", [], timeout: 5_000) do
      {:ok, %{rows: [["ok"]]}} -> :ok
      {:ok, _result} -> {:error, :integrity_check_failed}
      {:error, reason} -> {:error, reason}
    end
  end
end

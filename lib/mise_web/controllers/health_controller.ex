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
    case Mise.Health.check() do
      :ok ->
        json(conn, %{status: "ok"})

      {:error, _reason} ->
        conn
        |> put_status(:service_unavailable)
        |> json(%{status: "unavailable"})
    end
  end
end

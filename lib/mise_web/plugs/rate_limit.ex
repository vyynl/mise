defmodule MiseWeb.Plugs.RateLimit do
  @moduledoc """
  Applies `Mise.RateLimiter` to a route.

  Client identity is the **socket peer address**. Forwarded headers
  (`CF-Connecting-IP`, `X-Forwarded-For`, …) are attacker-controlled unless the
  operator strips/replaces them, and this app does not trust them for access
  control (ADR 0013). Behind a reverse proxy every client may share the proxy
  address; enforce per-client limits at that proxy if that matters.
  """

  import Plug.Conn

  alias Mise.RateLimiter

  def init(opts) do
    %{
      name: Keyword.get(opts, :name, "default"),
      limit: Keyword.get(opts, :limit, 30),
      window_ms: Keyword.get(opts, :window_ms, :timer.minutes(1))
    }
  end

  def call(conn, %{name: name, limit: limit, window_ms: window_ms}) do
    if Application.get_env(:mise, :rate_limit_enabled, true) do
      enforce(conn, name, limit, window_ms)
    else
      conn
    end
  end

  defp enforce(conn, name, limit, window_ms) do
    case RateLimiter.hit({name, client_ip(conn)}, limit, window_ms) do
      :ok ->
        conn

      {:error, :rate_limited} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(div(window_ms, 1000)))
        |> send_resp(429, "Too many requests. Try again shortly.")
        |> halt()
    end
  end

  defp client_ip(conn) do
    conn.remote_ip |> :inet.ntoa() |> to_string()
  end
end

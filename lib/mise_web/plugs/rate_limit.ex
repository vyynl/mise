defmodule MiseWeb.Plugs.RateLimit do
  @moduledoc """
  Applies `Mise.RateLimiter` to a route.

  Client identity prefers `CF-Connecting-IP` (the deployment sits behind a
  Cloudflare Tunnel) and falls back to the socket peer address. Both are
  best-effort: rate limiting is a speed bump for the public surface, not an
  authorization mechanism.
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
    case get_req_header(conn, "cf-connecting-ip") do
      [ip | _] when ip != "" -> ip
      _ -> conn.remote_ip |> :inet.ntoa() |> to_string()
    end
  end
end

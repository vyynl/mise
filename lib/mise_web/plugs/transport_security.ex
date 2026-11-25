defmodule MiseWeb.Plugs.TransportSecurity do
  @moduledoc """
  Sends `Strict-Transport-Security` when the operator declares an HTTPS origin.

  This is a response header derived from `PUBLIC_URL`, not a redirect and not a
  proxy/header-trust decision: it tells a browser that already reached the site
  over HTTPS to keep doing so. HTTP→HTTPS redirects remain the reverse proxy's
  job (ADR 0013).
  """

  @behaviour Plug

  @hsts "max-age=31536000"

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    if Mise.PublicUrl.https?() do
      Plug.Conn.put_resp_header(conn, "strict-transport-security", @hsts)
    else
      conn
    end
  end
end

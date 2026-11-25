defmodule MiseWeb.Plugs.Session do
  @moduledoc """
  `Plug.Session` with a runtime `Secure` cookie flag.

  The flag follows `PUBLIC_URL`: `https` origins get `Secure`, `http` origins do
  not. Deciding at compile time from `MIX_ENV` would make a locally run
  production release unable to sign in over plain HTTP, and deciding from the
  request scheme would trust a proxy header. `PUBLIC_URL` is the operator's
  explicit statement of the external origin (ADR 0013).
  """

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, opts) do
    opts = Keyword.put(opts, :secure, Mise.PublicUrl.secure_cookies?())
    Plug.Session.call(conn, Plug.Session.init(opts))
  end
end

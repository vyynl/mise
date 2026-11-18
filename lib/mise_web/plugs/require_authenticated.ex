defmodule MiseWeb.Plugs.RequireAuthenticated do
  @moduledoc "Halts unauthenticated requests with a redirect to `/login`."
  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts), do: MiseWeb.UserAuth.require_authenticated(conn, [])
end

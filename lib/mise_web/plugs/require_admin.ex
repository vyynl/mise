defmodule MiseWeb.Plugs.RequireAdmin do
  @moduledoc "Requires an authenticated administrator."
  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts), do: MiseWeb.UserAuth.require_admin(conn, [])
end

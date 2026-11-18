defmodule MiseWeb.Plugs.FetchCurrentUser do
  @moduledoc "Assigns `:current_user` from the signed session token."
  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts), do: MiseWeb.UserAuth.fetch_current_user(conn, [])
end

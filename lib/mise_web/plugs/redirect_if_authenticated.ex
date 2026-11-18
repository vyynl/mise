defmodule MiseWeb.Plugs.RedirectIfAuthenticated do
  @moduledoc "Keeps signed-in users away from the sign-in screen."
  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts), do: MiseWeb.UserAuth.redirect_if_authenticated(conn, [])
end

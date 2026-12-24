defmodule MiseWeb.DemoController do
  @moduledoc """
  Gated one-click sign-in for the isolated public demo.

  Disabled unless `DEMO_MODE=true`; returns 404 otherwise. The demo user is a
  seeded, non-admin household member and the demo database is disposable.
  """

  use MiseWeb, :controller

  alias Mise.Accounts
  alias MiseWeb.UserAuth

  @demo_email "demo@example.com"

  def create(conn, _params) do
    if Mise.demo_mode?() do
      case Accounts.get_user_by_email(@demo_email) do
        %Accounts.User{} = user ->
          conn
          |> UserAuth.log_in(user)
          |> put_flash(:info, "Welcome to the Mise demo.")
          |> redirect(to: "/")

        nil ->
          conn
          |> put_flash(:error, "The demo household is not seeded yet.")
          |> redirect(to: ~p"/login")
      end
    else
      send_resp(conn, 404, "Not found")
    end
  end
end

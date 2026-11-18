defmodule MiseWeb.SetupController do
  @moduledoc """
  Redeems an administrator-issued, single-use setup link.

  A valid link signs the user in for the onboarding session; the security page
  then guides them through registering a passkey and (optionally) TOTP.
  """

  use MiseWeb, :controller

  alias Mise.Accounts
  alias MiseWeb.UserAuth

  def show(conn, %{"token" => token}) do
    case Accounts.consume_setup_token(token) do
      {:ok, user} ->
        conn
        |> UserAuth.log_in(user)
        |> put_flash(:info, "Welcome to Mise. Add a passkey to finish setting up your account.")
        |> redirect(to: ~p"/settings/security")

      {:error, _reason} ->
        conn
        |> put_flash(
          :error,
          "That setup link is invalid or has expired. Ask an administrator for a new one."
        )
        |> redirect(to: ~p"/login")
    end
  end
end

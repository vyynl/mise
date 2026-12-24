defmodule MiseWeb.SessionController do
  @moduledoc """
  Passwordless, passkey-first sign-in.

  There is intentionally no registration action: accounts exist only when an
  administrator provisions them.
  """

  use MiseWeb, :controller

  alias Mise.Accounts
  alias MiseWeb.UserAuth

  def new(conn, _params) do
    conn
    |> assign(:pending_2fa, pending_two_factor_user(conn))
    |> assign(:oauth_providers, Mise.OAuth.configured_providers())
    |> assign(:demo_mode, Mise.demo_mode?())
    |> render(:new)
  end

  @doc "Email + TOTP sign-in (recovery-grade when a passkey is unavailable)."
  def create(conn, %{"email" => email, "code" => code}) do
    case authenticate_totp(email, code) do
      {:ok, user} ->
        conn
        |> UserAuth.log_in(user)
        |> put_flash(:info, "Welcome back, #{user.display_name}.")
        |> redirect(to: "/")

      {:error, _reason} ->
        conn
        |> put_flash(:error, "Invalid email or authenticator code.")
        |> redirect(to: ~p"/login")
    end
  end

  def create(conn, _params) do
    conn
    |> put_flash(:error, "Enter your email and authenticator code.")
    |> redirect(to: ~p"/login")
  end

  @doc "Second factor for an OAuth login."
  def verify_two_factor(conn, %{"code" => code}) do
    user =
      conn
      |> get_session(:pending_2fa_user_id)
      |> Accounts.get_user()

    result =
      if user && Accounts.totp_enabled?(user) do
        Accounts.verify_totp(user, code)
      else
        {:error, :not_enrolled}
      end

    case result do
      {:ok, user} ->
        conn
        |> delete_session(:pending_2fa_user_id)
        |> UserAuth.log_in(user)
        |> put_flash(:info, "Welcome back, #{user.display_name}.")
        |> redirect(to: "/")

      {:error, _reason} ->
        conn
        |> put_flash(:error, "Invalid authenticator code.")
        |> redirect(to: ~p"/login")
    end
  end

  def verify_two_factor(conn, _params) do
    conn
    |> put_flash(:error, "Enter your authenticator code.")
    |> redirect(to: ~p"/login")
  end

  def delete(conn, _params) do
    conn
    |> UserAuth.log_out()
    |> put_flash(:info, "Signed out.")
    |> redirect(to: ~p"/login")
  end

  defp authenticate_totp(email, code) when is_binary(email) and is_binary(code) do
    with %Accounts.User{} = user <- Accounts.get_user_by_email(email),
         {:ok, user} <- Accounts.verify_totp(user, code) do
      {:ok, user}
    else
      _ -> {:error, :invalid_credentials}
    end
  end

  defp authenticate_totp(_email, _code), do: {:error, :invalid_credentials}

  defp pending_two_factor_user(conn) do
    conn
    |> get_session(:pending_2fa_user_id)
    |> Accounts.get_user()
  end
end

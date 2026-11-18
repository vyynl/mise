defmodule MiseWeb.OAuthController do
  @moduledoc """
  Starts and completes OAuth sign-in / identity linking.

  If the visitor is already signed in, the callback links the provider identity
  to that account. Otherwise the identity must already be linked to a user;
  an unknown identity is refused (no self-registration).
  """

  use MiseWeb, :controller

  require Logger

  alias Mise.Accounts
  alias MiseWeb.UserAuth

  def request(conn, %{"provider" => provider}) do
    case Mise.OAuth.authorize_url(provider) do
      {:ok, %{url: url, session_params: session_params}} ->
        conn
        |> maybe_mark_identity_link()
        |> put_session(:oauth_session_params, session_params)
        |> redirect(external: url)

      {:error, :not_configured} ->
        conn
        |> put_flash(:error, "That sign-in provider is not configured.")
        |> redirect(to: ~p"/login")

      {:error, reason} ->
        Logger.warning("OAuth request failed: #{inspect(reason)}")

        conn
        |> put_flash(:error, "Could not start sign-in with that provider.")
        |> redirect(to: ~p"/login")
    end
  end

  def callback(conn, %{"provider" => provider} = params) do
    session_params = get_session(conn, :oauth_session_params)
    link_user = get_session(conn, :oauth_link_user_id) |> Accounts.get_user()

    conn =
      conn
      |> delete_session(:oauth_session_params)
      |> delete_session(:oauth_link_user_id)

    params = Map.drop(params, ["provider"])

    case Mise.OAuth.callback(provider, params, session_params) do
      {:ok, %{user: info}} ->
        complete(conn, provider, info, link_user)

      {:error, reason} ->
        Logger.warning("OAuth callback failed: #{inspect(reason)}")

        conn
        |> put_flash(:error, "Sign-in with that provider failed.")
        |> redirect(to: ~p"/login")
    end
  end

  defp complete(conn, provider, info, %Accounts.User{} = link_user) do
    attrs = Mise.OAuth.identity_attrs(provider, info)

    case Accounts.link_identity(link_user, attrs) do
      {:ok, _identity} ->
        conn
        |> put_flash(:info, "Connected #{provider}.")
        |> redirect(to: ~p"/settings/security")

      {:error, _changeset} ->
        conn
        |> put_flash(:error, "That #{provider} account is already linked to someone else.")
        |> redirect(to: ~p"/settings/security")
    end
  end

  defp complete(conn, provider, info, nil) do
    attrs = Mise.OAuth.identity_attrs(provider, info)

    case Accounts.get_user_by_identity(provider, attrs.provider_uid) do
      nil ->
        conn
        |> put_flash(:error, "This account has not been provisioned. Ask an administrator.")
        |> redirect(to: ~p"/login")

      user ->
        if Accounts.totp_enabled?(user) do
          conn
          |> put_session(:pending_2fa_user_id, user.id)
          |> put_flash(:info, "Enter your authenticator code to finish signing in.")
          |> redirect(to: ~p"/login")
        else
          conn
          |> UserAuth.log_in(user)
          |> put_flash(:info, "Welcome back, #{user.display_name}.")
          |> redirect(to: "/")
        end
    end
  end

  defp maybe_mark_identity_link(%{assigns: %{current_user: %Accounts.User{} = user}} = conn) do
    put_session(conn, :oauth_link_user_id, user.id)
  end

  defp maybe_mark_identity_link(conn), do: conn
end

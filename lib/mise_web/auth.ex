defmodule MiseWeb.Auth do
  @moduledoc """
  LiveView `on_mount` hooks for authentication and authorization.

  Every LiveView that mutates data must use `:require_authenticated` or
  `:require_admin`; within `handle_event/3` handlers, authorization is
  re-checked against the socket's `current_user` and the affected record's
  owner.
  """

  alias Mise.Accounts

  def on_mount(:current_user, _params, session, socket) do
    {:cont, assign_current_user(socket, session)}
  end

  def on_mount(:require_authenticated, _params, session, socket) do
    case resolve(session) do
      nil ->
        {:halt,
         socket
         |> Phoenix.LiveView.put_flash(:error, "Sign in to continue.")
         |> Phoenix.LiveView.redirect(to: "/login")}

      user ->
        {:cont, Phoenix.Component.assign(socket, :current_user, user)}
    end
  end

  def on_mount(:require_admin, _params, session, socket) do
    case resolve(session) do
      nil ->
        {:halt,
         socket
         |> Phoenix.LiveView.put_flash(:error, "Sign in to continue.")
         |> Phoenix.LiveView.redirect(to: "/login")}

      %{} = user ->
        if Accounts.admin?(user) do
          {:cont, Phoenix.Component.assign(socket, :current_user, user)}
        else
          {:halt,
           socket
           |> Phoenix.LiveView.put_flash(:error, "Administrators only.")
           |> Phoenix.LiveView.redirect(to: "/")}
        end
    end
  end

  defp assign_current_user(socket, session) do
    Phoenix.Component.assign(socket, :current_user, resolve(session))
  end

  defp resolve(session) do
    session
    |> Map.get("user_token")
    |> Accounts.get_user_by_session_token()
  end
end

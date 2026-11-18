defmodule MiseWeb.UserAuth do
  @moduledoc """
  Session helpers shared by controllers and LiveViews.

  Sessions are opaque tokens: the cookie carries a random value, the database
  carries its SHA-256 hash. Logging in renews the session id (fixation), and
  logging out deletes the token server-side.
  """

  import Plug.Conn
  import Phoenix.Controller, only: [put_flash: 3, redirect: 2]

  alias Mise.Accounts

  def init(opts), do: opts

  def fetch_current_user(conn, _opts) do
    user =
      conn
      |> get_session(:user_token)
      |> Accounts.get_user_by_session_token()

    assign(conn, :current_user, user)
  end

  def require_authenticated(conn, _opts) do
    if conn.assigns[:current_user] do
      conn
    else
      conn
      |> put_flash(:error, "Sign in to continue.")
      |> redirect(to: "/login")
      |> halt()
    end
  end

  def require_admin(conn, _opts) do
    case conn.assigns[:current_user] do
      nil ->
        conn
        |> put_flash(:error, "Sign in to continue.")
        |> redirect(to: "/login")
        |> halt()

      user ->
        if Accounts.admin?(user) do
          conn
        else
          conn
          |> put_flash(:error, "Administrators only.")
          |> redirect(to: "/")
          |> halt()
        end
    end
  end

  def redirect_if_authenticated(conn, _opts) do
    if conn.assigns[:current_user] do
      conn |> redirect(to: "/") |> halt()
    else
      conn
    end
  end

  @doc "Creates a session token and renews the cookie session."
  def log_in(conn, %Accounts.User{} = user) do
    {:ok, token} = Accounts.create_session_token(user)

    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> put_session(:user_token, token)
    |> assign(:current_user, user)
  end

  @doc "Deletes the session token server-side and drops the cookie session."
  def log_out(conn) do
    conn
    |> get_session(:user_token)
    |> Accounts.delete_session_token()

    conn
    |> configure_session(drop: true)
    |> assign(:current_user, nil)
  end
end

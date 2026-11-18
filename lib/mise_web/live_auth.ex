defmodule MiseWeb.LiveAuth do
  @moduledoc """
  Re-authorizes a LiveView event against the current database state.

  `on_mount` authenticates the socket, but a session can be revoked (or the user
  deleted) while the socket stays open. Write handlers call this before
  mutating anything so every event is authorized at handling time, not just at
  mount time.
  """

  alias Mise.Accounts

  def authorize(%{assigns: %{current_user: %Accounts.User{id: id}}}) do
    case Accounts.get_user(id) do
      %Accounts.User{} = user -> {:ok, user}
      nil -> {:error, :unauthenticated}
    end
  end

  def authorize(_socket), do: {:error, :unauthenticated}
end

defmodule Mise.Accounts.UserToken do
  @moduledoc """
  Hashed, single-purpose tokens for sessions and account setup.

  Only the SHA-256 hash is persisted; the raw token lives in the browser cookie
  or in the one-time setup link handed out by an administrator.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @contexts [:session, :setup]

  schema "user_tokens" do
    field :token_hash, :binary
    field :context, Ecto.Enum, values: @contexts
    field :expires_at, :utc_datetime

    belongs_to :user, Mise.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(token, attrs) do
    token
    |> cast(attrs, [:user_id, :token_hash, :context, :expires_at])
    |> validate_required([:user_id, :token_hash, :context, :expires_at])
    |> unique_constraint(:token_hash)
  end

  def contexts, do: @contexts
end

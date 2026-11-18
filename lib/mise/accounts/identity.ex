defmodule Mise.Accounts.Identity do
  @moduledoc """
  An external OAuth identity (GitHub or Google) linked to a `Mise.Accounts.User`.

  Identities are linked by an administrator or by an already-authenticated user;
  an unknown provider identity never creates an account.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @providers [:github, :google]

  schema "identities" do
    field :provider, Ecto.Enum, values: @providers
    field :provider_uid, :string
    field :email, :string

    belongs_to :user, Mise.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(identity, attrs) do
    identity
    |> cast(attrs, [:user_id, :provider, :provider_uid, :email])
    |> validate_required([:user_id, :provider, :provider_uid])
    |> validate_inclusion(:provider, @providers)
    |> unique_constraint([:provider, :provider_uid])
  end

  def providers, do: @providers
end

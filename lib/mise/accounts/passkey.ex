defmodule Mise.Accounts.Passkey do
  @moduledoc """
  A registered WebAuthn credential (passkey or security key).

  `public_key` stores the CBOR-decoded COSE key as a serialized Erlang term,
  which is the representation `wax_` expects on authentication.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "passkeys" do
    field :credential_id, :binary
    field :public_key, :binary
    field :aaguid, :binary
    field :sign_count, :integer, default: 0
    field :transports, :string
    field :name, :string
    field :last_used_at, :utc_datetime

    belongs_to :user, Mise.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(passkey, attrs) do
    passkey
    |> cast(attrs, [
      :user_id,
      :credential_id,
      :public_key,
      :aaguid,
      :sign_count,
      :transports,
      :name,
      :last_used_at
    ])
    |> validate_required([:user_id, :credential_id, :public_key])
    |> validate_length(:name, max: 80)
    |> unique_constraint(:credential_id)
  end

  def transport_list(%__MODULE__{transports: nil}), do: []

  def transport_list(%__MODULE__{transports: transports}),
    do: String.split(transports, ",", trim: true)
end

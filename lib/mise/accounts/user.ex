defmodule Mise.Accounts.User do
  @moduledoc """
  A household member.

  Users are created by an administrator only (no self-registration). The
  `webauthn_user_handle` is the opaque user id sent to authenticators, so
  discoverable credentials can be resolved back to a user without an email.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @roles [:admin, :member]

  schema "users" do
    field :email, :string
    field :display_name, :string
    field :role, Ecto.Enum, values: @roles, default: :member
    field :show_nutrition, :boolean, default: false
    field :webauthn_user_handle, :binary
    field :totp_secret, :string
    field :totp_confirmed_at, :utc_datetime
    field :totp_last_step, :integer, default: 0
    field :setup_completed_at, :utc_datetime

    has_many :passkeys, Mise.Accounts.Passkey
    has_many :identities, Mise.Accounts.Identity
    has_many :tokens, Mise.Accounts.UserToken

    timestamps(type: :utc_datetime)
  end

  @doc """
  Changeset used by administrators when provisioning a user.

  Accepts `:email`, `:display_name`, `:role` and `:show_nutrition`.
  """
  def admin_changeset(user, attrs) do
    user
    |> cast(attrs, [:email, :display_name, :role, :show_nutrition])
    |> normalize_email()
    |> validate_required([:email, :display_name, :role])
    |> validate_length(:email, min: 3, max: 160)
    |> validate_format(:email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/,
      message: "must be a valid email address"
    )
    |> validate_length(:display_name, min: 1, max: 80)
    |> validate_inclusion(:role, @roles)
    |> unique_constraint(:email)
  end

  @doc "Changeset for the user's own profile settings."
  def profile_changeset(user, attrs) do
    user
    |> cast(attrs, [:display_name, :show_nutrition])
    |> validate_required([:display_name])
    |> validate_length(:display_name, min: 1, max: 80)
  end

  @doc "Changeset for TOTP fields; only called from `Mise.Accounts`."
  def totp_changeset(user, attrs) do
    cast(user, attrs, [:totp_secret, :totp_confirmed_at, :totp_last_step])
  end

  def mark_setup_completed_changeset(user) do
    change(user, setup_completed_at: DateTime.utc_now() |> DateTime.truncate(:second))
  end

  defp normalize_email(changeset) do
    update_change(changeset, :email, fn
      nil -> nil
      email -> email |> String.trim() |> String.downcase()
    end)
  end

  def roles, do: @roles
end

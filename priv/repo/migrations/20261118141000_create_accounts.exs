defmodule Mise.Repo.Migrations.CreateAccounts do
  use Ecto.Migration

  def change do
    create table(:users) do
      add :email, :string, null: false
      add :display_name, :string, null: false
      add :role, :string, null: false, default: "member"
      add :show_nutrition, :boolean, null: false, default: false
      add :webauthn_user_handle, :binary, null: false
      add :totp_secret, :binary
      add :totp_confirmed_at, :utc_datetime
      add :totp_last_step, :integer, null: false, default: 0
      add :setup_completed_at, :utc_datetime
      timestamps(type: :utc_datetime)
    end

    create unique_index(:users, [:email])
    create unique_index(:users, [:webauthn_user_handle])

    create table(:passkeys) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :credential_id, :binary, null: false
      add :public_key, :binary, null: false
      add :aaguid, :binary
      add :sign_count, :integer, null: false, default: 0
      add :transports, :string
      add :name, :string
      add :last_used_at, :utc_datetime
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:passkeys, [:credential_id])
    create index(:passkeys, [:user_id])

    create table(:identities) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :provider, :string, null: false
      add :provider_uid, :string, null: false
      add :email, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:identities, [:provider, :provider_uid])
    create index(:identities, [:user_id])

    create table(:user_tokens) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :token_hash, :binary, null: false
      add :context, :string, null: false
      add :expires_at, :utc_datetime, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:user_tokens, [:token_hash])
    create index(:user_tokens, [:user_id])
  end
end

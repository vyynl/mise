defmodule Mise.Repo.Migrations.CreateLlmCache do
  use Ecto.Migration

  def change do
    create table(:llm_cache) do
      add :cache_key, :string, null: false
      add :intent, :string, null: false
      add :model, :string, null: false
      add :prompt_hash, :string, null: false
      add :response_json, :text, null: false
      add :expires_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:llm_cache, [:cache_key])
    create index(:llm_cache, [:expires_at])
  end
end

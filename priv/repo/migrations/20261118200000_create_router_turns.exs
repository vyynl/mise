defmodule Mise.Repo.Migrations.CreateRouterTurns do
  use Ecto.Migration

  def change do
    create table(:router_turns) do
      add :trace_id, :string, null: false
      add :intent, :string, null: false
      add :path, :string, null: false
      add :latency_ms, :integer, null: false, default: 0
      add :token_cost_micro_usd, :integer, null: false, default: 0
      add :cache_hit, :boolean, null: false, default: false
      add :outcome, :string, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:router_turns, [:trace_id])
    create index(:router_turns, [:inserted_at])
  end
end

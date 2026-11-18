defmodule Mise.Repo.Migrations.CreatePlannerWasteAcknowledgements do
  use Ecto.Migration

  def change do
    create table(:planner_waste_acknowledgements) do
      add :week_plan_id, references(:week_plans, on_delete: :delete_all), null: false
      add :fingerprint, :string, null: false
      add :kind, :string, null: false
      add :reason, :string, null: false
      add :acknowledged_by, references(:users, on_delete: :delete_all), null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:planner_waste_acknowledgements, [:week_plan_id, :fingerprint])
  end
end

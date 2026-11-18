defmodule Mise.Repo.Migrations.AddWeekPlanApprovals do
  use Ecto.Migration

  def change do
    alter table(:week_plans) do
      add :approved_at, :utc_datetime
      add :approved_by_id, references(:users, on_delete: :nilify_all)
    end
  end
end

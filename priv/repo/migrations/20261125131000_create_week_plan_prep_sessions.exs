defmodule Mise.Repo.Migrations.CreateWeekPlanPrepSessions do
  use Ecto.Migration

  def change do
    create table(:week_plan_prep_sessions) do
      add :week_plan_id, references(:week_plans, on_delete: :delete_all), null: false
      add :date, :date, null: false
      add :cook_user_id, references(:users, on_delete: :nilify_all)
      add :recipe_id, references(:recipes, on_delete: :nilify_all)
      add :label, :string
      add :batch_size, :integer, null: false, default: 1
      add :active_minutes, :integer
      timestamps(type: :utc_datetime)
    end

    create index(:week_plan_prep_sessions, [:week_plan_id, :date])
    create index(:week_plan_prep_sessions, [:cook_user_id])
    create index(:week_plan_prep_sessions, [:recipe_id])

    alter table(:week_plan_slots) do
      add :prep_session_id,
          references(:week_plan_prep_sessions, on_delete: :nilify_all)
    end

    create index(:week_plan_slots, [:prep_session_id])
  end
end

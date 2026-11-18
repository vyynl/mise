defmodule Mise.Repo.Migrations.CreateWeekPlans do
  use Ecto.Migration

  def change do
    create table(:week_plans) do
      add :week_start_date, :date, null: false
      add :notes, :text
      timestamps(type: :utc_datetime)
    end

    create unique_index(:week_plans, [:week_start_date])

    create table(:week_plan_slots) do
      add :week_plan_id, references(:week_plans, on_delete: :delete_all), null: false
      add :date, :date, null: false
      add :slot_type, :string, null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :cook_user_id, references(:users, on_delete: :nilify_all)
      add :source, :string, null: false, default: "planned"
      add :recipe_id, references(:recipes, on_delete: :nilify_all)
      add :leftover_of_slot_id, references(:week_plan_slots, on_delete: :nilify_all)
      add :batch_size, :integer, null: false, default: 1
      add :override_notes, :text
      timestamps(type: :utc_datetime)
    end

    create index(:week_plan_slots, [:week_plan_id, :date])
    create index(:week_plan_slots, [:user_id])
    create index(:week_plan_slots, [:cook_user_id])

    create unique_index(:week_plan_slots, [:week_plan_id, :date, :slot_type, :user_id])
  end
end

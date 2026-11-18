defmodule Mise.Repo.Migrations.CreatePlanning do
  use Ecto.Migration

  def change do
    create table(:planning_profiles) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :skill_level, :integer, null: false, default: 1
      add :availability, :text
      add :time_budget_minutes, :text
      add :leftover_preference, :string, null: false, default: "eat_leftovers"
      add :goals_opt_in, :boolean, null: false, default: false
      add :goal, :string
      add :sex, :string
      add :age, :integer
      add :height_cm, :decimal
      add :weight_kg, :decimal
      add :target_kcal, :decimal
      add :target_protein_g, :decimal
      add :target_carbs_g, :decimal
      add :target_fat_g, :decimal
      timestamps(type: :utc_datetime)
    end

    create unique_index(:planning_profiles, [:user_id])

    create table(:planning_variety_tunables) do
      add :profile_id, references(:planning_profiles, on_delete: :delete_all), null: false
      add :meal_type, :string, null: false
      add :non_repeat_window_days, :integer, null: false, default: 7
      add :cuisine_max_per_week, :text, null: false, default: "{}"
      add :protein_variety_min, :integer, null: false, default: 2
      add :soup_max_per_month, :integer, null: false, default: 4
      add :batch_ok, :boolean, null: false, default: true
      timestamps(type: :utc_datetime)
    end

    create unique_index(:planning_variety_tunables, [:profile_id, :meal_type])

    create table(:planning_preference_statements) do
      add :profile_id, references(:planning_profiles, on_delete: :delete_all), null: false
      add :body, :text, null: false
      add :source, :string, null: false, default: "manual"
      add :approved_at, :utc_datetime, null: false
      add :superseded_at, :utc_datetime
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:planning_preference_statements, [:profile_id])

    # At most one frozen statement per profile: superseding writes close the old
    # row in the same transaction that inserts the new one.
    create unique_index(:planning_preference_statements, [:profile_id],
             where: "superseded_at IS NULL",
             name: :planning_preference_statements_current_index
           )
  end
end

defmodule Mise.Repo.Migrations.CreatePlanningFallbackMeals do
  use Ecto.Migration

  @doc """
  Assumed / fallback intake: at most one row per profile and meal type.

  There is no day dimension. Breakfast/Lunch/Dinner apply whenever that meal is
  unplanned or skipped for the day; Snacks applies on days with no planned
  snack. Values are decimals like every other nutrition field.
  """
  def change do
    create table(:planning_fallback_meals) do
      add :profile_id, references(:planning_profiles, on_delete: :delete_all), null: false
      add :meal_type, :string, null: false
      add :name, :string, null: false
      add :kcal, :decimal
      add :protein_g, :decimal
      add :carbs_g, :decimal
      add :fat_g, :decimal
      add :enabled, :boolean, null: false, default: true
      timestamps(type: :utc_datetime)
    end

    create unique_index(:planning_fallback_meals, [:profile_id, :meal_type])
  end
end

defmodule Mise.Repo.Migrations.CreateRecipeRatings do
  use Ecto.Migration

  def change do
    create table(:recipe_ratings) do
      add :recipe_id, references(:recipes, on_delete: :delete_all), null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :rating, :decimal, null: false
      add :comment, :text
      add :rating_date, :date, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:recipe_ratings, [:recipe_id, :user_id])
    create index(:recipe_ratings, [:user_id])

    alter table(:recipes) do
      add :last_cooked_on, :date
    end
  end
end

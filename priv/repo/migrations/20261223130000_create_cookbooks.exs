defmodule Mise.Repo.Migrations.CreateCookbooks do
  use Ecto.Migration

  def change do
    create table(:cookbooks) do
      add :title, :string, null: false
      add :slug, :string, null: false
      add :description, :text
      add :public, :boolean, null: false, default: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:cookbooks, [:slug])

    create table(:cookbook_chapters) do
      add :cookbook_id, references(:cookbooks, on_delete: :delete_all), null: false
      add :title, :string, null: false
      add :description, :text
      add :position, :integer, null: false, default: 0
      timestamps(type: :utc_datetime)
    end

    create index(:cookbook_chapters, [:cookbook_id, :position])

    create table(:cookbook_recipes) do
      add :cookbook_id, references(:cookbooks, on_delete: :delete_all), null: false
      add :chapter_id, references(:cookbook_chapters, on_delete: :nilify_all)
      add :recipe_id, references(:recipes, on_delete: :delete_all), null: false
      add :position, :integer, null: false, default: 0
      timestamps(type: :utc_datetime)
    end

    create unique_index(:cookbook_recipes, [:cookbook_id, :recipe_id])
    create index(:cookbook_recipes, [:cookbook_id, :chapter_id, :position])
  end
end

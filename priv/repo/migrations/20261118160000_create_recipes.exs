defmodule Mise.Repo.Migrations.CreateRecipes do
  use Ecto.Migration

  def change do
    create table(:recipes) do
      add :slug, :string, null: false
      add :title, :string, null: false
      add :role, :string, null: false, default: "entree"
      add :source_url, :string
      add :cuisine, :string
      add :chef_or_origin, :string
      add :servings, :integer, null: false, default: 2
      add :prep_minutes, :integer
      add :cook_minutes, :integer
      add :instructions, :text
      add :image_url, :string
      add :notes, :text
      add :parent_recipe_id, references(:recipes, on_delete: :nilify_all)
      add :raw_ingredients, :text, null: false, default: "[]"
      add :yield_multiplier_cooked, :decimal
      add :cooked_weight_per_serving_g, :decimal
      add :raw_weight_per_serving_g, :decimal
      add :public, :boolean, null: false, default: false
      add :created_by, references(:users, on_delete: :nilify_all)
      timestamps(type: :utc_datetime)
    end

    create unique_index(:recipes, [:slug])
    create index(:recipes, [:role])
    create index(:recipes, [:public])
    create index(:recipes, [:parent_recipe_id])

    create table(:recipe_ingredients) do
      add :recipe_id, references(:recipes, on_delete: :delete_all), null: false
      add :ingredient_id, references(:ingredients, on_delete: :nilify_all)
      add :raw_text, :text, null: false
      add :quantity, :decimal
      add :unit, :string
      add :grams, :decimal
      add :display_order, :integer, null: false, default: 0
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:recipe_ingredients, [:recipe_id])
    create index(:recipe_ingredients, [:ingredient_id])

    create table(:recipe_links) do
      add :from_recipe_id, references(:recipes, on_delete: :delete_all), null: false
      add :to_type, :string, null: false
      add :to_id, :integer, null: false
      add :link_type, :string, null: false
      add :display_order, :integer, null: false, default: 0
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:recipe_links, [:from_recipe_id])
    create index(:recipe_links, [:to_type, :to_id])
    create unique_index(:recipe_links, [:from_recipe_id, :to_type, :to_id, :link_type])
  end
end

defmodule Mise.Repo.Migrations.CreateIngredients do
  use Ecto.Migration

  def change do
    create table(:ingredients) do
      add :canonical_name, :string, null: false
      add :name_key, :string, null: false
      add :aliases, :text, null: false, default: "[]"
      add :category, :string, null: false
      add :is_perishable, :boolean, null: false, default: false
      add :kcal, :decimal
      add :protein_g, :decimal
      add :carbs_g, :decimal
      add :fat_g, :decimal
      add :density_g_per_ml, :decimal
      add :source, :string, null: false, default: "manual"
      add :default_unit, :string
      add :default_grams_per_unit, :decimal
      add :barcode, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:ingredients, [:name_key])
    create unique_index(:ingredients, [:barcode])
    create index(:ingredients, [:category])
  end
end

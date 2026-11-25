defmodule Mise.Repo.Migrations.AddStructuredRecipeImport do
  use Ecto.Migration

  def change do
    alter table(:recipes) do
      add :passive_minutes, :integer
      add :passive_note, :text
    end

    alter table(:recipe_ingredients) do
      add :notes, :text
      add :group_name, :string
      add :amount_dimension, :string
      add :measurement_components, :map
      add :measurement_kind, :string
      add :conversion_source, :string
      add :match_confidence, :float
      add :match_reason, :string
    end

    create index(:recipe_ingredients, [:group_name])

    alter table(:ingredients) do
      add :display_unit, :string
      add :grams_per_count_unit, :decimal
      add :count_per_purchase_unit, :decimal
    end

    create table(:ingredient_unit_conversions) do
      add :ingredient_id, references(:ingredients, on_delete: :delete_all), null: false
      add :unit, :string, null: false
      add :grams_per_unit, :decimal, null: false
      add :source, :string, null: false, default: "manual"
      timestamps(type: :utc_datetime)
    end

    create unique_index(:ingredient_unit_conversions, [:ingredient_id, :unit])
  end
end

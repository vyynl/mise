defmodule Mise.Repo.Migrations.AddIngredientLabelNutrients do
  use Ecto.Migration

  def change do
    alter table(:ingredients) do
      add :servings_per_container, :decimal
      add :saturated_fat_g, :decimal
      add :trans_fat_g, :decimal
      add :cholesterol_mg, :decimal
      add :sodium_mg, :decimal
      add :fiber_g, :decimal
      add :sugars_g, :decimal
      add :added_sugars_g, :decimal
    end
  end
end

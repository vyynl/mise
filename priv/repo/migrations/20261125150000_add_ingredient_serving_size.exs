defmodule Mise.Repo.Migrations.AddIngredientServingSize do
  use Ecto.Migration

  def change do
    alter table(:ingredients) do
      add :serving_size_g, :decimal
      add :serving_units, :decimal
    end
  end
end

defmodule Mise.Repo.Migrations.AddIngredientWasteTracking do
  use Ecto.Migration

  def change do
    alter table(:ingredients) do
      add :waste_tracked, :boolean, null: false, default: true
    end
  end
end

defmodule Mise.Repo.Migrations.CreateShoppingMasterItems do
  use Ecto.Migration

  def change do
    create table(:shopping_master_items) do
      add :name, :string, null: false
      add :name_key, :string, null: false
      add :ingredient_id, references(:ingredients, on_delete: :nilify_all)
      add :category, :string, null: false, default: "misc"
      add :default_quantity, :decimal
      add :unit, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:shopping_master_items, [:name_key])
    create index(:shopping_master_items, [:ingredient_id])
  end
end

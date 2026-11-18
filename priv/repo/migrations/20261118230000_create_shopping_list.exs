defmodule Mise.Repo.Migrations.CreateShoppingList do
  use Ecto.Migration

  def change do
    create table(:shopping_lists) do
      add :name, :string, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:shopping_lists, [:name])

    create table(:shopping_items) do
      add :shopping_list_id, references(:shopping_lists, on_delete: :delete_all), null: false
      # Client-generated UUID for the offline outbox wave; idempotent replay
      # uses this key, never the integer id.
      add :uuid, :string, null: false
      # Stable derivation key for plan-generated items ("ingredient:<id>" or
      # "raw:<name>:<unit>"); nil for rolling/manual/chat items.
      add :key, :string
      add :name, :string, null: false
      add :ingredient_id, references(:ingredients, on_delete: :nilify_all)
      add :category, :string, null: false, default: "misc"
      add :quantity, :decimal
      add :unit, :string
      add :checked, :boolean, null: false, default: false
      add :source, :string, null: false, default: "manual"
      add :week_plan_id, references(:week_plans, on_delete: :delete_all)
      add :created_by_id, references(:users, on_delete: :nilify_all)
      add :checked_by_id, references(:users, on_delete: :nilify_all)
      add :checked_at, :utc_datetime
      add :notes, :text
      add :display_order, :integer, null: false, default: 0
      timestamps(type: :utc_datetime)
    end

    create unique_index(:shopping_items, [:uuid])

    create unique_index(:shopping_items, [:week_plan_id, :key],
             where: "key IS NOT NULL",
             name: :shopping_items_plan_key_index
           )

    create index(:shopping_items, [:shopping_list_id, :checked])
    create index(:shopping_items, [:week_plan_id])
    create index(:shopping_items, [:ingredient_id])
  end
end

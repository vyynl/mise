defmodule Mise.Repo.Migrations.FoodFirstOverhaul do
  use Ecto.Migration

  def up do
    alter table(:recipes) do
      add :main_protein, :string
      add :skill_level, :integer
      add :manual_tags, :text, null: false, default: "[]"
      add :meal_tag_default_version, :integer, null: false, default: 1
    end

    alter table(:recipe_ingredients) do
      add :usage, :string, null: false, default: "normal"
    end

    alter table(:ingredients) do
      add :prefill_source, :string
    end

    alter table(:planning_profiles) do
      add :strictness, :string, null: false, default: "balanced"
      add :kcal_min, :decimal
      add :kcal_max, :decimal
      add :protein_min_g, :decimal
      add :protein_max_g, :decimal
      add :carbs_min_g, :decimal
      add :carbs_max_g, :decimal
      add :fat_min_g, :decimal
      add :fat_max_g, :decimal
    end

    alter table(:cookbooks) do
      add :auto_tags, :map
    end

    create table(:freezer_batches) do
      add :recipe_id, references(:recipes, on_delete: :nilify_all)
      add :name, :string
      add :cooked_on, :date, null: false
      add :portions_initial, :integer, null: false
      add :portions_remaining, :integer, null: false
      add :notes, :text
      add :created_by_id, references(:users, on_delete: :nilify_all)
      timestamps(type: :utc_datetime)
    end

    create index(:freezer_batches, [:cooked_on])
    create index(:freezer_batches, [:recipe_id])

    create table(:week_plan_slot_dishes) do
      add :slot_id, references(:week_plan_slots, on_delete: :delete_all), null: false
      add :recipe_id, references(:recipes, on_delete: :nilify_all)
      add :part, :string, null: false, default: "main"
      add :batch_size, :integer, null: false, default: 1
      add :source, :string, null: false, default: "cooked"
      add :freezer_batch_id, references(:freezer_batches, on_delete: :nilify_all)
      add :display_order, :integer, null: false, default: 0
      timestamps(type: :utc_datetime)
    end

    create index(:week_plan_slot_dishes, [:slot_id, :display_order])
    create index(:week_plan_slot_dishes, [:freezer_batch_id])

    create table(:freezer_deductions) do
      add :batch_id, references(:freezer_batches, on_delete: :delete_all), null: false
      add :week_plan_id, references(:week_plans, on_delete: :delete_all), null: false
      add :slot_id, references(:week_plan_slots, on_delete: :delete_all), null: false
      add :dish_id, references(:week_plan_slot_dishes, on_delete: :delete_all), null: false
      add :meal_date, :date, null: false
      add :portions, :integer, null: false
      add :status, :string, null: false, default: "deducted"
      add :deducted_at, :utc_datetime
      add :returned_at, :utc_datetime
      add :consumed_at, :utc_datetime
      timestamps(type: :utc_datetime)
    end

    create unique_index(:freezer_deductions, [:week_plan_id, :slot_id, :dish_id, :batch_id])
    create index(:freezer_deductions, [:batch_id, :status])
    create index(:freezer_deductions, [:week_plan_id])

    backfill_usage()
    decode_existing_entities()
  end

  def down do
    drop table(:freezer_deductions)
    drop table(:week_plan_slot_dishes)
    drop table(:freezer_batches)

    alter table(:cookbooks) do
      remove :auto_tags
    end

    alter table(:planning_profiles) do
      remove :strictness
      remove :kcal_min
      remove :kcal_max
      remove :protein_min_g
      remove :protein_max_g
      remove :carbs_min_g
      remove :carbs_max_g
      remove :fat_min_g
      remove :fat_max_g
    end

    alter table(:ingredients) do
      remove :prefill_source
    end

    alter table(:recipe_ingredients) do
      remove :usage
    end

    alter table(:recipes) do
      remove :main_protein
      remove :skill_level
      remove :manual_tags
      remove :meal_tag_default_version
    end
  end

  defp backfill_usage do
    execute("""
    UPDATE recipe_ingredients
    SET usage = 'frying_oil'
    WHERE lower(raw_text) LIKE '%oil%'
      AND (
        lower(raw_text) LIKE '%for frying%'
        OR lower(raw_text) LIKE '%for deep frying%'
        OR lower(raw_text) LIKE '%for deep-frying%'
        OR lower(raw_text) LIKE '%frying oil%'
      )
    """)
  end

  defp decode_existing_entities do
    for {table, columns} <- [
          {"recipes", ["title", "notes", "instructions", "cuisine", "chef_or_origin"]},
          {"recipe_ingredients", ["raw_text", "notes"]},
          {"ingredients", ["canonical_name", "aliases"]}
        ] do
      Enum.each(columns, &decode_column(table, &1))
    end
  end

  defp decode_column(table, column) do
    for {from, to} <- [
          {"&#39;", "'"},
          {"&#x27;", "'"},
          {"&#X27;", "'"},
          {"&quot;", "\""},
          {"&#34;", "\""},
          {"&lt;", "<"},
          {"&gt;", ">"},
          {"&amp;", "&"}
        ] do
      execute(
        "UPDATE #{table} SET #{column} = REPLACE(#{column}, '#{from}', '#{escape(to)}') WHERE #{column} LIKE '%#{from}%'"
      )
    end
  end

  defp escape("'"), do: "''"
  defp escape(value), do: value
end

defmodule Mise.Repo.Migrations.AddMissingQueryIndexes do
  use Ecto.Migration

  def change do
    # Recipe history lookup (last_cooked_on/1) filters by recipe_id and date.
    create index(:week_plan_slots, [:recipe_id, :date])

    # Public cookbook listing and recipe-to-cookbook lookup filters.
    create index(:cookbooks, [:public])
    create index(:cookbook_recipes, [:recipe_id])

    # Pantry review queue filters pending ingredient stubs by source.
    create index(:ingredients, [:source])
  end
end

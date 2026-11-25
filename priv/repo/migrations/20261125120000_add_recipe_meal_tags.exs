defmodule Mise.Repo.Migrations.AddRecipeMealTags do
  use Ecto.Migration

  @doc """
  Meal tags answer "when can this be planned", independent of the culinary
  `role`. Existing rows are backfilled from the role mapping so a catalog built
  before the tags existed keeps planning.

  The mapping is fixed vocabulary, not a heuristic:

    * breakfast        → breakfast
    * snack            → lunch + snacks
    * entree/side/sauce → lunch + dinner
    * bread/drink      → breakfast + lunch + dinner
    * dessert          → snacks
    * component        → none
  """
  def up do
    alter table(:recipes) do
      add :meal_breakfast, :boolean, null: false, default: false
      add :meal_lunch, :boolean, null: false, default: false
      add :meal_dinner, :boolean, null: false, default: false
      add :meal_snacks, :boolean, null: false, default: false
    end

    create index(:recipes, [:meal_breakfast])
    create index(:recipes, [:meal_lunch])
    create index(:recipes, [:meal_dinner])
    create index(:recipes, [:meal_snacks])

    execute("UPDATE recipes SET meal_breakfast = 1 WHERE role = 'breakfast'")
    execute("UPDATE recipes SET meal_lunch = 1, meal_snacks = 1 WHERE role = 'snack'")

    execute(
      "UPDATE recipes SET meal_lunch = 1, meal_dinner = 1 WHERE role IN ('entree', 'side', 'sauce')"
    )

    execute(
      "UPDATE recipes SET meal_breakfast = 1, meal_lunch = 1, meal_dinner = 1 WHERE role IN ('bread', 'drink')"
    )

    execute("UPDATE recipes SET meal_snacks = 1 WHERE role = 'dessert'")
  end

  def down do
    drop index(:recipes, [:meal_breakfast])
    drop index(:recipes, [:meal_lunch])
    drop index(:recipes, [:meal_dinner])
    drop index(:recipes, [:meal_snacks])

    alter table(:recipes) do
      remove :meal_breakfast
      remove :meal_lunch
      remove :meal_dinner
      remove :meal_snacks
    end
  end
end

defmodule Mise.Repo.Migrations.AddRecipeActiveMinutes do
  use Ecto.Migration

  @moduledoc """
  Adds hands-on cooking time, separate from elapsed prep + cook time.

  Existing rows are backfilled from `prep_minutes` because a schema.org
  `prepTime` is the hands-on phase. A row without prep time keeps `nil`; the
  normalizer falls back to elapsed time then.
  """

  def up do
    alter table(:recipes) do
      add :active_minutes, :integer
    end

    execute("UPDATE recipes SET active_minutes = prep_minutes WHERE prep_minutes IS NOT NULL")
  end

  def down do
    alter table(:recipes) do
      remove :active_minutes
    end
  end
end

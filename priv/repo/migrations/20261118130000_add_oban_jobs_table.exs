defmodule Mise.Repo.Migrations.AddObanJobsTable do
  use Ecto.Migration

  def up do
    Oban.Migration.up(version: 14)
  end

  # Rolling back to version 1 drops every Oban table regardless of the
  # currently migrated version.
  def down do
    Oban.Migration.down(version: 1)
  end
end

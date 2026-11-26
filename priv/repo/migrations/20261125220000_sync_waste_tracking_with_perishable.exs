defmodule Mise.Repo.Migrations.SyncWasteTrackingWithPerishable do
  use Ecto.Migration

  # Waste is perishability policy now: perishables count, shelf-stable items do
  # not. Normalize existing rows so the planner agrees with the catalog table.
  def up do
    execute("UPDATE ingredients SET waste_tracked = is_perishable")
  end

  def down do
    :ok
  end
end

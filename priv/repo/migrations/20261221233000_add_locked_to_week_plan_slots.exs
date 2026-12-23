defmodule Mise.Repo.Migrations.AddLockedToWeekPlanSlots do
  use Ecto.Migration

  def change do
    alter table(:week_plan_slots) do
      add :locked, :boolean, null: false, default: false
    end
  end
end

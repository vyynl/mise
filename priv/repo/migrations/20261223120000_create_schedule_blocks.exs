defmodule Mise.Repo.Migrations.CreateScheduleBlocks do
  use Ecto.Migration

  def change do
    create table(:schedule_blocks) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :title, :string, null: false
      add :date, :date, null: false
      add :all_day, :boolean, null: false, default: false
      add :starts_at, :time
      add :ends_at, :time
      add :repeat_weeks, :integer, null: false, default: 0
      add :ends_on, :date

      timestamps(type: :utc_datetime)
    end

    create index(:schedule_blocks, [:user_id, :date])
  end
end

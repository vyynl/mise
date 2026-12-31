defmodule Mise.Freezer.Deduction do
  @moduledoc "Ledger row reserving freezer portions for one planned dish."

  use Ecto.Schema
  import Ecto.Changeset

  @statuses [:deducted, :returned, :consumed]

  schema "freezer_deductions" do
    field :meal_date, :date
    field :portions, :integer
    field :status, Ecto.Enum, values: @statuses, default: :deducted
    field :deducted_at, :utc_datetime
    field :returned_at, :utc_datetime
    field :consumed_at, :utc_datetime

    belongs_to :batch, Mise.Freezer.Batch
    belongs_to :week_plan, Mise.WeekPlans.WeekPlan
    belongs_to :slot, Mise.WeekPlans.Slot
    belongs_to :dish, Mise.WeekPlans.SlotDish

    timestamps(type: :utc_datetime)
  end

  def changeset(deduction, attrs) do
    deduction
    |> cast(attrs, [
      :batch_id,
      :week_plan_id,
      :slot_id,
      :dish_id,
      :meal_date,
      :portions,
      :status,
      :deducted_at,
      :returned_at,
      :consumed_at
    ])
    |> validate_required([:batch_id, :week_plan_id, :slot_id, :dish_id, :meal_date, :portions])
    |> validate_number(:portions, greater_than: 0)
    |> validate_inclusion(:status, @statuses)
  end

  def statuses, do: @statuses
end

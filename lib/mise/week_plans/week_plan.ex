defmodule Mise.WeekPlans.WeekPlan do
  @moduledoc """
  One planned week for the household.

  `week_start_date` is always a Sunday and unique: the product is a single
  household, so two concurrent plans for the same week would only be a source of
  drift. Slots are the plan's contents. A Sunday start lets Sunday prep feed
  Monday meals without cross-week links.

  `approved_at`/`approved_by_id` are the persisted approval: the plan was
  asserted complete against both the readiness gate and the planner's waste
  audit. Any slot write clears them, because an edit can invalidate the audit
  the approval was based on.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Mise.Week

  schema "week_plans" do
    field :week_start_date, :date
    field :notes, :string
    field :approved_at, :utc_datetime
    field :approved_by_id, :integer

    # Aggregated by `Mise.WeekPlans.list_week_plans/0`; never persisted.
    field :slot_count, :integer, virtual: true, default: 0
    field :unassigned_count, :integer, virtual: true, default: 0

    has_many :slots, Mise.WeekPlans.Slot, foreign_key: :week_plan_id

    timestamps(type: :utc_datetime)
  end

  def changeset(week_plan, attrs) do
    week_plan
    |> cast(attrs, [:week_start_date, :notes])
    |> validate_required([:week_start_date])
    |> validate_week_start()
    |> unique_constraint(:week_start_date)
  end

  defp validate_week_start(changeset) do
    case get_field(changeset, :week_start_date) do
      %Date{} = date ->
        if Week.start?(date) do
          changeset
        else
          add_error(changeset, :week_start_date, "must be a Sunday")
        end

      _ ->
        changeset
    end
  end
end

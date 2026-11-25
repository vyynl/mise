defmodule Mise.WeekPlans.PrepSession do
  @moduledoc """
  One batch-prep cook event that feeds later meals.

  A prep session is a producer without an eater: it cooks `batch_size` batches
  of `recipe` on `date`, and the leftover slots that reference it are its
  consumers. This is the typed form of “Sunday lunch, three portions, Mon/Tue/Wed
  lunch” without pretending those later meals are cooked that day.

  `active_minutes` is an optional override for hands-on time; when it is nil the
  recipe's active minutes per batch times `batch_size` is used. Capacity is
  `batch_size * recipe.servings` portions, and the waste audit treats unclaimed
  capacity as surplus.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Mise.Week
  alias Mise.WeekPlans.Slot

  schema "week_plan_prep_sessions" do
    field :date, :date
    field :cook_user_id, :integer
    field :recipe_id, :integer
    field :label, :string
    field :batch_size, :integer, default: 1
    field :active_minutes, :integer

    belongs_to :week_plan, Mise.WeekPlans.WeekPlan

    timestamps(type: :utc_datetime)
  end

  @doc """
  Changeset for a prep session. Pass the plan's `week_start` to enforce that the
  prep day belongs to the planned Sunday-start week.
  """
  def changeset(prep_session, attrs, week_start \\ nil) do
    prep_session
    |> cast(attrs, [:date, :cook_user_id, :recipe_id, :label, :batch_size, :active_minutes])
    |> validate_required([:date, :batch_size])
    |> validate_number(:batch_size,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: Slot.max_batch_size()
    )
    |> validate_number(:active_minutes, greater_than_or_equal_to: 0)
    |> validate_length(:label, max: 80)
    |> validate_week(week_start)
    |> foreign_key_constraint(:cook_user_id)
    |> foreign_key_constraint(:recipe_id)
  end

  def max_batch_size, do: Slot.max_batch_size()

  defp validate_week(changeset, %Date{} = week_start) do
    case get_field(changeset, :date) do
      %Date{} = date ->
        if Week.within_week?(week_start, date) do
          changeset
        else
          add_error(changeset, :date, "must fall inside the plan's week")
        end

      _ ->
        changeset
    end
  end

  defp validate_week(changeset, _week_start), do: changeset
end

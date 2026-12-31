defmodule Mise.WeekPlans.Slot do
  @moduledoc """
  One eater's meal on one day.

  | Field | Meaning |
  |---|---|
  | `date`, `slot_type` | When the meal happens. Always inside the plan's week. |
  | `user_id` | Who eats it. |
  | `cook_user_id` | Whose skill and time budget filter the recipe. Nullable while drafting. |
  | `source` | `planned` (cook it), `leftover` (reheat an earlier meal), `skip` (nobody eats at home). |
  | `recipe_id` | The meal the planner picked. Filled by the planner wave. |
  | `leftover_of_slot_id` | The slot that produced this leftover. Models the spec's `leftover_of_meal_id`. |
  | `prep_session_id` | The batch-prep session that produced this leftover. Exactly one producer link is set. |
  | `batch_size` | How many batches to cook (`2` feeds the next day's leftover slot). |
  | `override_notes` | This week's deviation from the user's defaults. Never written back to the profile. |

  Source coherence is normalized rather than rejected: choosing `skip` clears
  the recipe, cook and producer links, choosing `leftover` clears the recipe, and
  choosing `planned` clears both producer links. A `leftover` slot must point at
  exactly one producer: a slot or a prep session. `prep_session_ref` is a
  virtual handle the solver uses before prep rows exist; it is resolved to
  `prep_session_id` at the write boundary and is never persisted.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Mise.Week

  @slot_types [:breakfast, :lunch, :dinner, :snack]
  @sources [:planned, :leftover, :skip]
  @max_batch_size 20

  schema "week_plan_slots" do
    field :date, :date
    field :slot_type, Ecto.Enum, values: @slot_types
    field :source, Ecto.Enum, values: @sources, default: :planned
    field :recipe_id, :integer
    field :leftover_of_slot_id, :integer
    field :prep_session_id, :integer
    field :prep_session_ref, :string, virtual: true
    field :batch_size, :integer, default: 1
    field :override_notes, :string
    field :locked, :boolean, default: false

    has_many :dishes, Mise.WeekPlans.SlotDish,
      foreign_key: :slot_id,
      preload_order: [asc: :display_order, asc: :id]

    belongs_to :week_plan, Mise.WeekPlans.WeekPlan
    belongs_to :eater, Mise.Accounts.User, foreign_key: :user_id
    belongs_to :cook, Mise.Accounts.User, foreign_key: :cook_user_id

    timestamps(type: :utc_datetime)
  end

  @doc """
  Changeset for a slot. Pass the plan's `week_start` to enforce that the date
  belongs to the planned week.
  """
  def changeset(slot, attrs, week_start \\ nil) do
    slot
    |> cast(attrs, [
      :date,
      :slot_type,
      :user_id,
      :cook_user_id,
      :source,
      :recipe_id,
      :leftover_of_slot_id,
      :prep_session_id,
      :batch_size,
      :override_notes,
      :locked
    ])
    |> validate_required([:date, :slot_type, :user_id, :source, :batch_size])
    |> validate_inclusion(:slot_type, @slot_types)
    |> validate_inclusion(:source, @sources)
    |> validate_number(:batch_size,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: @max_batch_size
    )
    |> validate_week(week_start)
    |> normalize_source()
    |> validate_leftover_target()
    |> foreign_key_constraint(:user_id)
    |> foreign_key_constraint(:cook_user_id)
    |> foreign_key_constraint(:recipe_id)
    |> foreign_key_constraint(:leftover_of_slot_id)
    |> foreign_key_constraint(:prep_session_id)
    |> unique_constraint([:week_plan_id, :date, :slot_type, :user_id])
  end

  def slot_types, do: @slot_types
  def sources, do: @sources
  def max_batch_size, do: @max_batch_size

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

  defp normalize_source(changeset) do
    case get_field(changeset, :source) do
      :skip ->
        changeset
        |> put_change(:recipe_id, nil)
        |> put_change(:leftover_of_slot_id, nil)
        |> put_change(:prep_session_id, nil)
        |> put_change(:cook_user_id, nil)
        |> put_change(:locked, false)

      :leftover ->
        changeset
        |> put_change(:recipe_id, nil)
        |> put_change(:locked, false)
        |> normalize_prep_link()

      :planned ->
        changeset
        |> put_change(:leftover_of_slot_id, nil)
        |> put_change(:prep_session_id, nil)

      _ ->
        changeset
    end
  end

  # A leftover has one producer. The explicit prep link wins over a stale slot
  # link when both arrive from a form; the write path also rejects mismatches.
  defp normalize_prep_link(changeset) do
    if is_nil(get_field(changeset, :prep_session_id)) do
      changeset
    else
      put_change(changeset, :leftover_of_slot_id, nil)
    end
  end

  defp validate_leftover_target(changeset) do
    if get_field(changeset, :source) == :leftover and
         is_nil(get_field(changeset, :leftover_of_slot_id)) and
         is_nil(get_field(changeset, :prep_session_id)) do
      add_error(changeset, :leftover_of_slot_id, "is required for a leftover slot")
    else
      changeset
    end
  end
end

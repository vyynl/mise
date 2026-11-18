defmodule Mise.Planner.WasteAcknowledgement do
  @moduledoc """
  A household member's explicit acceptance of one waste-panel row.

  The row is keyed by `(week_plan_id, fingerprint)`. The fingerprint includes
  the amount (`ingredient:<id>:<waste_g>` or `batch:<slot_id>:<surplus>`), so an
  edited plan no longer matches its old acknowledgements and the panel reopens.
  A reason is mandatory: "accept anyway" must say why.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "planner_waste_acknowledgements" do
    field :fingerprint, :string
    field :kind, :string
    field :reason, :string
    field :acknowledged_by, :integer
    field :week_plan_id, :integer

    timestamps(type: :utc_datetime)
  end

  def changeset(acknowledgement, attrs) do
    acknowledgement
    |> cast(attrs, [:week_plan_id, :fingerprint, :kind, :reason, :acknowledged_by])
    |> validate_required([:week_plan_id, :fingerprint, :kind, :reason, :acknowledged_by])
    |> validate_length(:reason, min: 1, max: 500)
    |> foreign_key_constraint(:week_plan_id)
    |> foreign_key_constraint(:acknowledged_by)
    |> unique_constraint([:week_plan_id, :fingerprint])
  end
end

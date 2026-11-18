defmodule Mise.Planning.PreferenceStatement do
  @moduledoc """
  A frozen preference statement, approved by the owning user.

  Rows are immutable except for `superseded_at`: approving a new statement
  closes the previous one in the same transaction, so a profile always has at
  most one current statement and the history stays auditable.

  Drafts do not exist in the database. The capture flow keeps the draft in the
  LiveView session until the user explicitly approves it (spec §4: no silent
  writes).
  """

  use Ecto.Schema
  import Ecto.Changeset

  @sources [:manual, :chat]
  @max_length 4000

  schema "planning_preference_statements" do
    field :body, :string
    field :source, Ecto.Enum, values: @sources, default: :manual
    field :approved_at, :utc_datetime
    field :superseded_at, :utc_datetime

    belongs_to :profile, Mise.Planning.Profile

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(statement, attrs) do
    statement
    |> cast(attrs, [:body, :source, :approved_at, :superseded_at])
    |> validate_required([:body, :source, :approved_at])
    |> validate_length(:body, min: 1, max: @max_length)
    |> update_change(:body, &String.trim/1)
  end

  def sources, do: @sources
  def max_length, do: @max_length
end

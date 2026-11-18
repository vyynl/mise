defmodule Mise.Router.TurnLog.Entry do
  @moduledoc """
  One routed turn for debugging and cost tracking.

  No raw user text is stored: only the intent, classification path, latency,
  integer micro-USD cost, cache flag and outcome. The table is bounded by
  `Mise.Router.TurnLog.prune/1`.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @paths [:rule, :llm, :fallback]
  @outcomes [:commit, :clarify, :reject, :reply]

  schema "router_turns" do
    field :trace_id, :string
    field :intent, :string
    field :path, Ecto.Enum, values: @paths
    field :latency_ms, :integer, default: 0
    field :token_cost_micro_usd, :integer, default: 0
    field :cache_hit, :boolean, default: false
    field :outcome, Ecto.Enum, values: @outcomes

    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(entry, attrs) do
    entry
    |> cast(attrs, [
      :trace_id,
      :intent,
      :path,
      :latency_ms,
      :token_cost_micro_usd,
      :cache_hit,
      :outcome
    ])
    |> validate_required([
      :trace_id,
      :intent,
      :path,
      :latency_ms,
      :token_cost_micro_usd,
      :cache_hit,
      :outcome
    ])
    |> validate_number(:latency_ms, greater_than_or_equal_to: 0)
    |> validate_number(:token_cost_micro_usd, greater_than_or_equal_to: 0)
  end
end

defmodule Mise.Llm.Proposal do
  @moduledoc """
  A typed, validated model proposal.

  A proposal is a value, never a write. `intent` and `payload` are schema-checked
  and nutrition-filtered before the struct is built; callers still decide
  whether to commit through a typed action handler.

  `cost_micro_usd` is integer money (millionths of a US dollar), not a float.
  """

  @type t :: %__MODULE__{
          intent: String.t(),
          payload: map(),
          confidence: float(),
          source: :llm,
          audience: :render | :internal,
          trace_id: String.t(),
          model: String.t() | nil,
          prompt_name: atom() | nil,
          prompt_version: String.t() | nil,
          cache_hit: boolean(),
          tokens_in: non_neg_integer(),
          tokens_out: non_neg_integer(),
          cost_micro_usd: non_neg_integer()
        }

  defstruct [
    :intent,
    :payload,
    :confidence,
    :source,
    :trace_id,
    :model,
    :prompt_name,
    :prompt_version,
    audience: :render,
    cache_hit: false,
    tokens_in: 0,
    tokens_out: 0,
    cost_micro_usd: 0
  ]
end

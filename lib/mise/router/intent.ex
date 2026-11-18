defmodule Mise.Router.Intent do
  @moduledoc """
  A classified chat turn.

  `kind` is a stable string ID from `Mise.Router.Taxonomy`; `entities` is the
  deterministic parse or the model's proposed payload. `confidence` is a number
  between 0 and 1, and `source` records whether a rule, the model or the final
  fallback produced it.
  """

  @type source :: :rule | :llm | :fallback

  @type t :: %__MODULE__{
          kind: String.t(),
          entities: map(),
          confidence: float(),
          source: source(),
          trace_id: String.t()
        }

  defstruct [:kind, :trace_id, entities: %{}, confidence: 0.0, source: :rule]
end

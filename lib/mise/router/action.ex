defmodule Mise.Router.Action do
  @moduledoc """
  A validated action ready for a typed handler.

  This is the shape from `mise-spec.md` §6: `intent`, `payload`, `confidence`,
  `source`, `trace_id`. It is built only after the payload passes the
  validator's changeset; a handler receiving an action can trust its shape but
  must still authorize the actor and re-check business state.
  """

  @type t :: %__MODULE__{
          intent: String.t(),
          payload: map(),
          confidence: float(),
          source: :rule | :llm | :fallback,
          trace_id: String.t()
        }

  defstruct [:intent, :payload, :confidence, :source, :trace_id]
end

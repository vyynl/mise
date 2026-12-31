defmodule Mise.Llm.Request do
  @moduledoc """
  A provider-neutral completion request.

  The request is built by `Mise.Llm.build_request/2` and consumed by an
  `Mise.Llm.Adapter`. It carries the rendered prompt, the model settings and any
  adapter options (for example `Req.Test` in the suite).
  """

  @type t :: %__MODULE__{
          intent: String.t(),
          prompt_name: atom(),
          prompt_version: String.t(),
          system: String.t(),
          user: String.t(),
          model: String.t(),
          temperature: float(),
          max_tokens: pos_integer(),
          response_format: :json_object | nil,
          req_options: Keyword.t(),
          connection: :llm | :decider,
          decider: map() | nil
        }

  defstruct [
    :intent,
    :prompt_name,
    :prompt_version,
    :system,
    :user,
    :model,
    :temperature,
    :max_tokens,
    :response_format,
    :req_options,
    connection: :llm,
    decider: nil
  ]
end

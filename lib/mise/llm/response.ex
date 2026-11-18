defmodule Mise.Llm.Response do
  @moduledoc """
  A provider-neutral completion response.

  `content` is the raw JSON text returned by the model. It is decoded and
  schema-validated by `Mise.Llm`; adapters never interpret it.
  """

  @type t :: %__MODULE__{
          content: String.t(),
          tokens_in: non_neg_integer(),
          tokens_out: non_neg_integer(),
          model: String.t() | nil
        }

  defstruct [:content, :model, tokens_in: 0, tokens_out: 0]
end

defmodule Mise.Llm.Adapter do
  @moduledoc """
  Provider adapter contract.

  The adapter is selected by `config :mise, :llm, adapter: ...`. It receives a
  rendered `Mise.Llm.Request` and returns a `Mise.Llm.Response` or an error. It
  must not validate schemas, filter nutrition content, write to the database, or
  cache; those are the boundary's job.
  """

  alias Mise.Llm.{Request, Response}

  @callback complete(Request.t()) :: {:ok, Response.t()} | {:error, term()}
end

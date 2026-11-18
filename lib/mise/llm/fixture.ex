defmodule Mise.Llm.Fixture do
  @moduledoc """
  Offline adapter for tests and local development.

  Responses are configured under `config :mise, :llm_fixture` as a map from
  intent to one of:

    * a map — returned as JSON with fixed token counts;
    * `{:raw, string}` — returned verbatim (for malformed-JSON tests);
    * `{:error, reason}` — returned as an adapter error.

  Calls are counted in the caller's process dictionary so a test can assert that
  a cache hit did not reach the adapter. Nothing here touches the network.
  """

  @behaviour Mise.Llm.Adapter

  alias Mise.Llm.{Request, Response}

  @tokens_in 12
  @tokens_out 24
  @model "fixture"

  @impl true
  def complete(%Request{} = request) do
    increment(request.intent)

    case fixture(request.intent) do
      %{} = payload ->
        {:ok, response(Jason.encode!(payload))}

      {:raw, content} when is_binary(content) ->
        {:ok, response(content)}

      {:error, reason} ->
        {:error, reason}

      nil ->
        {:error, {:no_fixture, request.intent}}
    end
  end

  @doc "How many times this process called the adapter for `intent`."
  def calls(intent), do: Process.get({__MODULE__, intent}, 0)

  @doc "Clears adapter call counters for this process."
  def reset do
    for {key, _value} <- Process.get_keys(), match?({__MODULE__, _}, key) do
      Process.delete(key)
    end

    :ok
  end

  defp increment(intent) do
    Process.put({__MODULE__, intent}, calls(intent) + 1)
  end

  defp fixture(intent) do
    :mise
    |> Application.get_env(:llm_fixture, %{})
    |> Map.get(intent)
  end

  defp response(content) do
    %Response{content: content, tokens_in: @tokens_in, tokens_out: @tokens_out, model: @model}
  end
end

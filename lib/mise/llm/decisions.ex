defmodule Mise.Llm.Decisions do
  @moduledoc """
  Adapter for decision-model endpoints using the OpenRouter Decisions API shape.

  The default endpoint is OpenRouter's Decisions API with Perplexity Decider
  Flash, but `DECISION_MODEL_BASE_URL`, `DECISION_MODEL_MODEL`,
  `DECISION_MODEL_API_KEY` and `DECISION_MODEL_TIMEOUT_MS` allow pointing at any
  compatible decisions endpoint. Sends typed questions to `POST /decisions` and
  never writes to the database; only calibrated choices/scores are returned to
  the schema-validated LLM boundary.
  """

  @behaviour Mise.Llm.Adapter

  alias Mise.Llm.{Decider, Request, Response}

  @default_base_url "https://openrouter.ai/api/v1"
  @default_model "perplexity/pplx-decider-v1.2"
  @default_timeout 30_000

  @impl true
  def complete(%Request{} = request) do
    with {:ok, api_key} <- api_key(),
         {:ok, %{state: state, questions: questions}} <- decider_payload(request.decider) do
      body =
        %{
          model: request.model || config(:model, @default_model),
          state: state,
          questions: questions
        }
        |> maybe_put_provider()

      req_options =
        [
          json: body,
          headers: [{"authorization", "Bearer #{api_key}"}],
          receive_timeout: config(:timeout_ms, @default_timeout),
          retry: false
        ] ++ config(:req_options, [])

      case Req.post(url(), req_options) do
        {:ok, %Req.Response{status: 200, body: response_body}} when is_map(response_body) ->
          parse(request, response_body)

        {:ok, %Req.Response{status: 429}} ->
          {:error, :rate_limited}

        {:ok, %Req.Response{status: status}} ->
          {:error, {:http_status, status}}

        {:error, reason} ->
          {:error, reason}
      end
    else
      error -> error
    end
  end

  defp decider_payload(%{state: _state, questions: _questions} = payload), do: {:ok, payload}
  defp decider_payload(_other), do: {:error, :unsupported_decider_action}

  defp parse(request, body) do
    with {:ok, content} <- Decider.decode_payload(request.intent, body) do
      usage = body["usage"] || %{}

      {:ok,
       %Response{
         content: content,
         tokens_in: token(usage["input_tokens"]),
         tokens_out: token(usage["output_tokens"]),
         model: body["model"] || request.model
       }}
    end
  end

  defp api_key do
    case config(:api_key) do
      key when is_binary(key) and key != "" -> {:ok, key}
      _ -> {:error, :missing_api_key}
    end
  end

  defp url do
    config(:base_url, @default_base_url)
    |> String.trim_trailing("/")
    |> then(fn base ->
      if String.ends_with?(base, "/decisions"), do: base, else: base <> "/decisions"
    end)
  end

  defp maybe_put_provider(body) do
    case config(:provider) do
      nil -> body
      provider when is_map(provider) -> Map.put(body, :provider, provider)
      _ -> body
    end
  end

  defp token(value) when is_integer(value) and value >= 0, do: value
  defp token(_value), do: 0

  defp config(key, default \\ nil) do
    :mise
    |> Application.get_env(:decider, [])
    |> Keyword.get(key, default)
  end
end

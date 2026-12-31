defmodule Mise.Llm.OpenAiCompatible do
  @moduledoc """
  OpenAI-compatible chat-completions adapter.

  DeepSeek is the default endpoint, but the wire shape is the standard OpenAI
  one, so `LLM_BASE_URL` and `LLM_MODEL` can point at any compatible provider.
  JSON output is requested (`response_format: json_object`) and the raw content
  is returned for the boundary to decode and validate. The adapter owns transport
  only: bearer auth, timeouts, no retries (a household turn should fail fast and
  the router can clarify), and token-usage extraction.

  Provider selection is configuration, not code: swap `config :mise, :llm,
  adapter:` or the `LLM_*` environment to change providers. The boundary and
  every caller stay the same.
  """

  @behaviour Mise.Llm.Adapter

  alias Mise.Llm.{Request, Response}

  @default_base_url "https://api.deepseek.com"
  @default_model "deepseek-chat"
  @default_timeout 30_000

  @impl true
  def complete(%Request{} = request) do
    scope = request.connection || :llm

    with {:ok, api_key} <- api_key(scope),
         {:ok, %Req.Response{status: 200, body: body}} <-
           Req.post(url(scope), request_options(request, api_key, scope)) do
      parse(body)
    else
      {:ok, %Req.Response{status: 429}} -> {:error, :rate_limited}
      {:ok, %Req.Response{status: status}} -> {:error, {:http_status, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp request_options(request, api_key, scope) do
    [
      json: request_body(request, scope),
      headers: [{"authorization", "Bearer #{api_key}"}],
      receive_timeout: config(scope, :timeout_ms, @default_timeout),
      retry: false
    ] ++ config(scope, :req_options, [])
  end

  defp request_body(request, scope) do
    %{
      model: request.model || config(scope, :model, @default_model),
      messages: [
        %{role: "system", content: request.system},
        %{role: "user", content: request.user}
      ],
      temperature: request.temperature,
      max_tokens: request.max_tokens
    }
    |> maybe_put_response_format(request.response_format)
  end

  defp maybe_put_response_format(body, :json_object),
    do: Map.put(body, :response_format, %{type: "json_object"})

  defp maybe_put_response_format(body, _format), do: body

  defp parse(%{"choices" => [%{"message" => %{"content" => content}} | _]} = body)
       when is_binary(content) do
    usage = body["usage"] || %{}

    {:ok,
     %Response{
       content: content,
       tokens_in: token(usage["prompt_tokens"]),
       tokens_out: token(usage["completion_tokens"]),
       model: body["model"]
     }}
  end

  defp parse(_body), do: {:error, :invalid_response}

  defp token(value) when is_integer(value) and value >= 0, do: value
  defp token(_value), do: 0

  defp api_key(scope) do
    case config(scope, :api_key) do
      key when is_binary(key) and key != "" -> {:ok, key}
      _ -> {:error, :missing_api_key}
    end
  end

  defp url(scope) do
    config(scope, :base_url, @default_base_url)
    |> String.trim_trailing("/")
    |> Kernel.<>("/chat/completions")
  end

  defp config(scope, key, default \\ nil) do
    :mise
    |> Application.get_env(scope, [])
    |> Keyword.get(key, default)
  end
end

defmodule Mise.Recipes.PhotoImport.OpenAi do
  @moduledoc """
  OpenAI-compatible vision adapter for cookbook-photo import.

  The request is a normal `/chat/completions` call with the image inline as a
  data URL. The endpoint, model and key are configuration, so this works with
  OpenAI or any compatible self-hosted gateway. It returns the decoded JSON map;
  `Mise.Recipes.PhotoImport` owns schema validation and nutrition filtering.
  """

  @default_base_url "https://api.openai.com/v1"
  @default_model "gpt-4o-mini"
  @default_timeout 60_000

  def complete(image, content_type, opts \\ []) when is_binary(image) do
    with {:ok, api_key} <- api_key() do
      request = request_body(image, content_type, opts)

      case Req.post(url(), request_options(api_key, request, opts)) do
        {:ok, %{status: 200, body: body}} -> parse(body)
        {:ok, %{status: status}} -> {:error, {:http_status, status}}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp api_key do
    case config(:api_key) do
      key when is_binary(key) and key != "" -> {:ok, key}
      _other -> {:error, :vision_unavailable}
    end
  end

  defp request_body(image, content_type, opts) do
    model = Keyword.get(opts, :model) || config(:model, @default_model)

    %{
      model: model,
      temperature: 0.1,
      response_format: %{type: "json_object"},
      messages: [
        %{role: "system", content: system_prompt()},
        %{
          role: "user",
          content: [
            %{
              type: "text",
              text: "Read this cookbook page. Transcribe the recipe exactly and return JSON only."
            },
            %{
              type: "image_url",
              image_url: %{url: data_url(image, content_type)}
            }
          ]
        }
      ]
    }
  end

  defp system_prompt do
    """
    You read a cookbook page and return one recipe as JSON.

    Return exactly these keys:
      "title": the recipe name
      "servings": how many servings the page states
      "raw_ingredients": one string per ingredient line, including quantity and unit
      "instructions": the method as plain markdown paragraphs
      "prep_minutes": prep time as an integer, when stated
      "cook_minutes": cook time as an integer, when stated
      "cuisine": the cuisine, when stated
      "confidence": a number between 0 and 1 for the transcription

    Omit optional keys you cannot read. Never invent quantities, times or
    ingredients. Do not include nutrition, calories, macros, diet targets or
    health judgments. Return JSON only and no other keys.
    """
  end

  defp data_url(image, content_type) do
    "data:#{content_type};base64,#{Base.encode64(image)}"
  end

  defp parse(%{"choices" => [%{"message" => %{"content" => content}} | _]})
       when is_binary(content) do
    case Jason.decode(content) do
      {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
      _other -> {:error, :invalid_response}
    end
  end

  defp parse(_body), do: {:error, :invalid_response}

  defp request_options(api_key, request, opts) do
    [
      json: request,
      headers: [{"authorization", "Bearer #{api_key}"}],
      receive_timeout: Keyword.get(opts, :timeout_ms) || config(:timeout_ms, @default_timeout)
    ] ++ (Keyword.get(opts, :req_options) || config(:req_options, []))
  end

  defp url do
    config(:base_url, @default_base_url)
    |> String.trim_trailing("/")
    |> Kernel.<>("/chat/completions")
  end

  defp config(key, default \\ nil) do
    :mise
    |> Application.get_env(:photo_import, [])
    |> Keyword.get(key, default)
  end
end

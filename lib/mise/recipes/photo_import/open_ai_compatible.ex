defmodule Mise.Recipes.PhotoImport.OpenAiCompatible do
  @moduledoc """
  OpenAI-compatible vision adapter for cookbook-photo import.

  DeepSeek's `deepseek-flash` model accepts images through the same
  `/chat/completions` shape and the same API key as the text LLM. This adapter
  therefore reuses the text LLM key and base URL by default, and only falls back
  to a separate photo provider when `LLM_VISION_*` overrides are set.

  The photo model defaults to `deepseek-flash`, which is multimodal. A different
  compatible provider can set `LLM_VISION_BASE_URL` and `LLM_VISION_MODEL`.
  The adapter returns the decoded JSON map; `Mise.Recipes.PhotoImport` owns
  schema validation and nutrition filtering.
  """

  @default_base_url "https://api.deepseek.com"
  @default_model "deepseek-flash"
  @default_timeout 60_000

  def complete(images, opts \\ [])

  def complete(images, opts)
      when is_list(images) and is_list(opts) do
    with {:ok, api_key} <- api_key() do
      request = request_body(images, opts)

      case Req.post(url(), request_options(api_key, request, opts)) do
        {:ok, %{status: 200, body: body}} -> parse(body)
        {:ok, %{status: status}} -> {:error, {:http_status, status}}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  def complete(_images, _opts), do: {:error, :invalid_image}

  # The text LLM key is enough for DeepSeek vision. A photo-specific key still
  # wins so a deployment can point photos at another provider with its own key.
  defp api_key do
    photo_config(:api_key)
    |> first_present(llm_config(:api_key))
    |> case do
      key when is_binary(key) and key != "" -> {:ok, key}
      _other -> {:error, :vision_unavailable}
    end
  end

  defp request_body(images, opts) do
    image_parts =
      Enum.map(images, fn {image, content_type} ->
        %{type: "image_url", image_url: %{url: data_url(image, content_type)}}
      end)

    prompt =
      if length(images) == 1 do
        "Read this cookbook page. Transcribe the recipe exactly and return JSON only."
      else
        "Read these cookbook page photos as pages of one recipe. Combine them in order and transcribe the recipe exactly. Return JSON only."
      end

    %{
      model: model(opts),
      temperature: 0.1,
      response_format: %{type: "json_object"},
      messages: [
        %{role: "system", content: system_prompt()},
        %{
          role: "user",
          content: [%{type: "text", text: prompt} | image_parts]
        }
      ]
    }
  end

  defp model(opts) do
    Keyword.get(opts, :model) ||
      first_present(
        photo_config(:model),
        first_present(llm_config(:vision_model), @default_model)
      )
  end

  defp system_prompt do
    """
    You read one or more cookbook page photos that belong to one recipe and
    return that single recipe as JSON.

    Return exactly these keys:
      "title": the recipe name
      "servings": how many servings the recipe states
      "raw_ingredients": one string per ingredient line, including quantity and unit
      "instructions": the method as plain text, preserving section headings and numbered steps when present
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
      receive_timeout:
        Keyword.get(opts, :timeout_ms) || photo_config(:timeout_ms, @default_timeout)
    ] ++ (Keyword.get(opts, :req_options) || photo_config(:req_options, []))
  end

  defp url do
    base_url =
      first_present(
        photo_config(:base_url),
        first_present(llm_config(:base_url), @default_base_url)
      )

    base_url
    |> String.trim_trailing("/")
    |> Kernel.<>("/chat/completions")
  end

  defp first_present(value, fallback) when value in [nil, ""], do: fallback
  defp first_present(value, _fallback), do: value

  defp photo_config(key, default \\ nil) do
    :mise
    |> Application.get_env(:photo_import, [])
    |> Keyword.get(key, default)
  end

  defp llm_config(key) do
    :mise
    |> Application.get_env(:llm, [])
    |> Keyword.get(key)
  end
end

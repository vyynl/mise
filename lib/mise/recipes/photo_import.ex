defmodule Mise.Recipes.PhotoImport do
  @moduledoc """
  Cookbook-photo import behind a pluggable vision adapter.

  One recipe may span several photos (facing pages, ingredients on one page and
  method on the next). The import page accepts a camera photo, camera-roll
  selection on mobile, or files on a computer, up to five images per recipe.
  The adapter receives all images in one request and returns one recipe.

  Photos are untrusted input and the adapter's JSON is model output, so every
  field passes the same allowlisted schema and nutrition filter as other model
  calls. This module writes nothing: it returns text attributes that
  `Mise.Recipes.Importer.from_text/1` turns into the normal import proposal, and
  the user still reviews and confirms on `/recipes/import`.

  The default adapter is `OpenAiCompatible`, which speaks the OpenAI-compatible
  chat-completions shape used by both DeepSeek and OpenAI. It reuses the text
  LLM key and base URL unless `LLM_VISION_*` overrides are set, so one key
  covers text and photos.

  Without a configured key the adapter returns `{:error, :vision_unavailable}`.
  The import page reports that clearly and manual entry remains available.
  """

  alias Mise.Llm.Schema
  alias Mise.Nutrition

  @content_types ~w(image/jpeg image/png image/webp)
  @max_images 5

  @fields [
    title: [type: :string, required: true],
    servings: [type: :integer],
    raw_ingredients: [type: {:list, :string}, required: true],
    instructions: [type: :string],
    prep_minutes: [type: :integer],
    cook_minutes: [type: :integer],
    cuisine: [type: :string],
    confidence: [type: {:custom, Schema, :confidence, []}, required: true]
  ]

  @attrs [
    :title,
    :servings,
    :raw_ingredients,
    :instructions,
    :prep_minutes,
    :cook_minutes,
    :cuisine
  ]

  @doc "Maximum photos accepted for one recipe import."
  def max_images, do: @max_images

  @doc """
  Reads one photo into import attributes.

  `opts` accepts `:show_nutrition` (defaults to `false`, fail closed). Returns
  `{:ok, attrs}` or a bounded error.

  Kept for single-image callers; `propose_many/2` accepts several pages.
  """
  def propose(image, content_type, opts \\ [])

  def propose(image, content_type, opts)
      when is_binary(image) and is_binary(content_type) and is_list(opts) do
    propose_many([{image, content_type}], opts)
  end

  def propose(_image, _content_type, _opts), do: {:error, :invalid_image}

  @doc """
  Reads one or more photos belonging to the same recipe.

  `images` is a list of `{image_binary, content_type}` tuples. Returns
  `{:ok, attrs}` or a bounded error.
  """
  def propose_many(images, opts \\ [])

  def propose_many(images, opts) when is_list(images) and is_list(opts) do
    show_nutrition = Keyword.get(opts, :show_nutrition, false)

    with :ok <- validate_images(images),
         {:ok, payload} <- adapter().complete(images, opts),
         {:ok, attrs} <- validate(payload) do
      filter_nutrition(attrs, show_nutrition)
    end
  end

  def propose_many(_images, _opts), do: {:error, :invalid_image}

  defp validate_images([]), do: {:error, :no_images}

  defp validate_images(images) when length(images) > @max_images,
    do: {:error, :too_many_images}

  defp validate_images(images) do
    cond do
      not Enum.all?(images, &valid_image?/1) ->
        {:error, :invalid_image}

      not Enum.all?(images, fn {_image, content_type} -> content_type in @content_types end) ->
        {:error, :unsupported_image_type}

      true ->
        :ok
    end
  end

  defp valid_image?({image, content_type}) when is_binary(image) and is_binary(content_type),
    do: byte_size(image) > 0

  defp valid_image?(_other), do: false

  defp validate(payload) do
    case Schema.validate(@fields, payload) do
      {:ok, attrs} -> {:ok, Map.take(attrs, @attrs)}
      {:error, _reason} -> {:error, :invalid_output}
    end
  end

  defp filter_nutrition(attrs, true), do: {:ok, attrs}

  defp filter_nutrition(attrs, _show_nutrition) do
    case Nutrition.filter(attrs, show_nutrition: false) do
      {:ok, filtered} -> {:ok, filtered}
      {:blocked, reason} -> {:error, {:nutrition_blocked, reason}}
    end
  end

  defp adapter do
    :mise
    |> Application.get_env(:photo_import, [])
    |> Keyword.get(:adapter, Mise.Recipes.PhotoImport.OpenAiCompatible)
  end
end

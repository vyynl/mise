defmodule Mise.Recipes.Text do
  @moduledoc """
  Text cleanup shared by imports, recipe writes and ingredient catalog rows.

  JSON-LD strings arrive inside a `<script>` element and are not tokenized as
  HTML by the parser, so numeric and named character references such as
  `&#39;` survive JSON decoding. Recipe titles, ingredient lines and steps all
  pass through `decode_entities/1` before they are stored or rendered.
  """

  @entity ~r/&(?:#\d+|#x[0-9a-fA-F]+|[A-Za-z][A-Za-z0-9]+);/u

  @doc "Decodes HTML character references in a string. Non-strings pass through."
  def decode_entities(text) when is_binary(text) do
    if String.contains?(text, "&") do
      Regex.replace(@entity, text, &decode_match/1)
    else
      text
    end
  end

  def decode_entities(other), do: other

  defp decode_match(entity) do
    case Floki.Entities.decode(entity) do
      {:ok, decoded} -> decoded
      {:error, _reason} -> entity
    end
  end

  defp decode_string(nil), do: nil
  defp decode_string(text) when is_binary(text), do: decode_entities(text)
  defp decode_string(other), do: other

  @doc "Recursively decodes string values in maps, keyword lists and lists."
  def decode_value(value) when is_binary(value), do: decode_entities(value)

  def decode_value(value) when is_list(value) do
    if Keyword.keyword?(value) do
      Keyword.new(value, fn {key, item} -> {key, decode_value(item)} end)
    else
      Enum.map(value, &decode_value/1)
    end
  end

  def decode_value(%_{} = value), do: value

  def decode_value(%{} = value) do
    Map.new(value, fn {key, item} -> {key, decode_value(item)} end)
  end

  def decode_value(value), do: value

  def decode_optional(text), do: decode_string(text)
end

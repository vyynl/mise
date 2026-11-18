defmodule Mise.Llm.Schema do
  @moduledoc """
  Allowlisted schema validation for model output.

  Model JSON is untrusted input. Field names are mapped to atoms through the
  schema's own allowlist — never `String.to_atom/1` — then validated with
  `NimbleOptions`. Unknown fields are rejected rather than dropped, so a model
  cannot smuggle extra data past the boundary.

  `to_json_schema/1` renders the same schema as a JSON-schema-shaped map for the
  prompt. It describes the contract; `validate/2` enforces it.
  """

  @doc """
  Validates a decoded JSON map against a NimbleOptions schema.

  Returns `{:ok, map}` with atom keys (defaults applied), or a bounded
  `{:error, reason}`. The reason never embeds the model's raw value or key:
  `NimbleOptions` messages are diagnostic and would otherwise carry unfiltered
  model text across the boundary.
  """
  def validate(fields, payload) when is_map(payload) do
    with {:ok, options} <- to_options(fields, payload) do
      case NimbleOptions.validate(options, fields) do
        {:ok, validated} -> {:ok, validated |> Map.new() |> finalize()}
        {:error, %NimbleOptions.ValidationError{}} -> {:error, :invalid_schema}
      end
    end
  end

  def validate(_fields, _payload), do: {:error, :expected_object}

  @doc "A JSON-schema-shaped description used in the system prompt."
  def to_json_schema(fields), do: object_schema(fields)

  @doc "Custom NimbleOptions type accepting a 0..1 confidence number."
  def confidence(value) when is_number(value) and value >= 0 and value <= 1,
    do: {:ok, value * 1.0}

  def confidence(_value), do: {:error, "expected a number between 0 and 1"}

  @doc "Custom NimbleOptions type accepting any JSON object, string keys included."
  def json_map(value) when is_map(value), do: {:ok, value}
  def json_map(_value), do: {:error, "expected an object"}

  # NimbleOptions validates nested objects as keyword lists. Convert them back
  # to maps so a validated payload round-trips through JSON for the cache and
  # reads like the rest of the proposal payloads.
  defp finalize(value) when is_map(value) do
    Map.new(value, fn {key, nested} -> {key, finalize(nested)} end)
  end

  defp finalize(value) when is_list(value) do
    if value != [] and Enum.all?(value, &match?({key, _nested} when is_atom(key), &1)) do
      Map.new(value, fn {key, nested} -> {key, finalize(nested)} end)
    else
      Enum.map(value, &finalize/1)
    end
  end

  defp finalize(value), do: value

  defp to_options(fields, payload) do
    allowed = allowed_fields(fields)

    payload
    |> Enum.reduce_while({:ok, []}, fn {key, value}, {:ok, acc} ->
      case normalize_pair(allowed, key, value) do
        {:ok, pair} -> {:cont, {:ok, [pair | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> reverse_result()
  end

  # Nested model objects arrive with string keys. Convert only the keys the
  # nested schema allows, so a model cannot exhaust atoms or smuggle fields.
  defp normalize_value({:list, {:keyword_list, nested}}, value) when is_list(value) do
    value
    |> Enum.reduce_while({:ok, []}, fn element, {:ok, acc} ->
      case normalize_keyword_list(nested, element) do
        {:ok, normalized} -> {:cont, {:ok, [normalized | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> reverse_result()
  end

  defp normalize_value({:keyword_list, nested}, value) when is_map(value),
    do: normalize_keyword_list(nested, value)

  defp normalize_value(_type, value), do: {:ok, value}

  defp normalize_keyword_list(nested, element) do
    allowed = allowed_fields(nested)

    with {:ok, pairs} <- pairs(element) do
      normalize_pairs(allowed, pairs)
    end
  end

  defp normalize_pairs(allowed, pairs) do
    pairs
    |> Enum.reduce_while({:ok, []}, fn {key, value}, {:ok, acc} ->
      case normalize_pair(allowed, key, value) do
        {:ok, pair} -> {:cont, {:ok, [pair | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> reverse_result()
  end

  defp allowed_fields(fields) do
    Map.new(fields, fn {key, options} -> {Atom.to_string(key), {key, options[:type]}} end)
  end

  defp normalize_pair(allowed, key, value) do
    case Map.fetch(allowed, key_name(key)) do
      {:ok, {field, type}} ->
        case normalize_value(type, value) do
          {:ok, normalized} -> {:ok, {field, normalized}}
          {:error, reason} -> {:error, reason}
        end

      :error ->
        {:error, :unexpected_field}
    end
  end

  defp pairs(%{} = map), do: {:ok, Enum.to_list(map)}

  defp pairs(list) when is_list(list) do
    if Enum.all?(list, &match?({_key, _value}, &1)) do
      {:ok, list}
    else
      {:error, :invalid_schema}
    end
  end

  defp pairs(_other), do: {:error, :invalid_schema}

  defp reverse_result({:ok, reversed}), do: {:ok, Enum.reverse(reversed)}
  defp reverse_result(error), do: error

  defp key_name(key) when is_binary(key), do: key
  defp key_name(key) when is_atom(key), do: Atom.to_string(key)
  defp key_name(_key), do: nil

  defp object_schema(fields) do
    %{
      "type" => "object",
      "properties" =>
        Map.new(fields, fn {key, options} ->
          {Atom.to_string(key), json_type(options[:type])}
        end),
      "required" =>
        fields
        |> Enum.filter(fn {_key, options} -> options[:required] end)
        |> Enum.map(fn {key, _options} -> Atom.to_string(key) end),
      "additionalProperties" => false
    }
  end

  defp json_type({:list, {:keyword_list, nested}}),
    do: %{"type" => "array", "items" => object_schema(nested)}

  defp json_type({:keyword_list, nested}), do: object_schema(nested)

  defp json_type({:list, {:map, _key_type, _value_type}}),
    do: %{"type" => "array", "items" => %{"type" => "object"}}

  defp json_type(:string), do: %{"type" => "string"}
  defp json_type(:float), do: %{"type" => "number"}
  defp json_type(:integer), do: %{"type" => "integer"}
  defp json_type(:non_neg_integer), do: %{"type" => "integer"}
  defp json_type(:pos_integer), do: %{"type" => "integer"}
  defp json_type(:boolean), do: %{"type" => "boolean"}
  defp json_type(:map), do: %{"type" => "object"}
  defp json_type({:list, type}), do: %{"type" => "array", "items" => json_type(type)}

  defp json_type({:in, values}) when is_list(values) do
    if Enum.all?(values, &is_integer/1) do
      %{"type" => "integer", "enum" => values}
    else
      %{"type" => "string", "enum" => Enum.map(values, &to_string/1)}
    end
  end

  defp json_type({:custom, Mise.Llm.Schema, :confidence, []}), do: %{"type" => "number"}

  defp json_type({:custom, Mise.Llm.Schema, :json_map, []}), do: %{"type" => "object"}
  defp json_type(_type), do: %{}
end

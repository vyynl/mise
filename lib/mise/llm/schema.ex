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
        {:ok, validated} -> {:ok, Map.new(validated)}
        {:error, %NimbleOptions.ValidationError{}} -> {:error, :invalid_schema}
      end
    end
  end

  def validate(_fields, _payload), do: {:error, :expected_object}

  @doc "A JSON-schema-shaped description used in the system prompt."
  def to_json_schema(fields) do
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

  @doc "Custom NimbleOptions type accepting a 0..1 confidence number."
  def confidence(value) when is_number(value) and value >= 0 and value <= 1,
    do: {:ok, value * 1.0}

  def confidence(_value), do: {:error, "expected a number between 0 and 1"}

  @doc "Custom NimbleOptions type accepting any JSON object, string keys included."
  def json_map(value) when is_map(value), do: {:ok, value}
  def json_map(_value), do: {:error, "expected an object"}

  defp to_options(fields, payload) do
    allowed = Map.new(fields, fn {key, _options} -> {Atom.to_string(key), key} end)

    payload
    |> Enum.reduce_while({:ok, []}, fn {key, value}, {:ok, acc} ->
      case Map.fetch(allowed, key_name(key)) do
        {:ok, field} -> {:cont, {:ok, [{field, value} | acc]}}
        :error -> {:halt, {:error, :unexpected_field}}
      end
    end)
    |> case do
      {:ok, options} -> {:ok, Enum.reverse(options)}
      error -> error
    end
  end

  defp key_name(key) when is_binary(key), do: key
  defp key_name(key) when is_atom(key), do: Atom.to_string(key)
  defp key_name(_key), do: nil

  defp json_type(:string), do: %{"type" => "string"}
  defp json_type(:float), do: %{"type" => "number"}
  defp json_type(:integer), do: %{"type" => "integer"}
  defp json_type(:boolean), do: %{"type" => "boolean"}
  defp json_type(:map), do: %{"type" => "object"}
  defp json_type({:list, type}), do: %{"type" => "array", "items" => json_type(type)}

  defp json_type({:in, values}),
    do: %{"type" => "string", "enum" => Enum.map(values, &to_string/1)}

  defp json_type({:custom, Mise.Llm.Schema, :confidence, []}), do: %{"type" => "number"}

  defp json_type({:custom, Mise.Llm.Schema, :json_map, []}), do: %{"type" => "object"}
  defp json_type(_type), do: %{}
end

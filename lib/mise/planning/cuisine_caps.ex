defmodule Mise.Planning.CuisineCaps do
  @moduledoc """
  Maximum meals of a cuisine per week, stored as a JSON object in a text column.

  Shape: `%{"Thai" => 2, "Indian" => 1}`. An absent cuisine has no cap; a cap of
  `0` means "not this week". Cuisine names are display strings (the recipe
  catalog stores `cuisine` verbatim), so matching is case-insensitive in
  `cap_for/2`.

  Forms edit the map as `"Thai: 2, Indian: 1"` via `parse/1` / `format/1`.
  """

  use Ecto.Type

  @max_cap 99
  @max_name_length 60

  @impl true
  def type, do: :string

  @impl true
  def cast(nil), do: {:ok, %{}}
  def cast(map) when is_map(map), do: normalize(map)
  def cast(value) when is_binary(value), do: parse(value)
  def cast(_), do: :error

  @impl true
  def load(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, map} when is_map(map) ->
        case normalize(map) do
          {:ok, normalized} -> {:ok, normalized}
          :error -> {:ok, %{}}
        end

      _ ->
        {:ok, %{}}
    end
  end

  def load(_), do: {:ok, %{}}

  @impl true
  def dump(nil), do: {:ok, "{}"}

  def dump(map) when is_map(map) do
    case normalize(map) do
      {:ok, normalized} -> {:ok, Jason.encode!(normalized)}
      :error -> :error
    end
  end

  def dump(_), do: :error

  @doc "Parses `\"Thai: 2, Indian: 1\"` into a cap map."
  def parse(text) when is_binary(text) do
    entries =
      text
      |> String.split([",", "\n"], trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    Enum.reduce_while(entries, {:ok, %{}}, &parse_entry/2)
  end

  def parse(_), do: :error

  defp parse_entry(entry, {:ok, acc}) do
    case String.split(entry, ":", parts: 2) do
      [name, cap] ->
        name = String.trim(name)

        case normalize_cap(String.trim(cap)) do
          {:ok, value} when name != "" -> {:cont, {:ok, Map.put(acc, name, value)}}
          _ -> {:halt, :error}
        end

      _ ->
        {:halt, :error}
    end
  end

  @doc "Renders a cap map as `\"Thai: 2, Indian: 1\"` for a form field."
  def format(nil), do: ""

  def format(map) when is_map(map) do
    map
    |> Enum.sort_by(fn {name, _cap} -> String.downcase(name) end)
    |> Enum.map_join(", ", fn {name, cap} -> "#{name}: #{cap}" end)
  end

  def format(_), do: ""

  @doc "The cap for a cuisine (case-insensitive), or nil when uncapped."
  def cap_for(%{} = caps, cuisine) when is_binary(cuisine) do
    key = String.downcase(String.trim(cuisine))

    Enum.find_value(caps, fn {name, cap} ->
      if String.downcase(name) == key, do: cap
    end)
  end

  def cap_for(_caps, _cuisine), do: nil

  defp normalize(map) do
    Enum.reduce_while(map, {:ok, %{}}, fn entry, {:ok, acc} ->
      case normalize_entry(entry) do
        {:ok, name, cap} -> {:cont, {:ok, Map.put(acc, name, cap)}}
        :error -> {:halt, :error}
      end
    end)
  end

  defp normalize_entry({name, cap}) when is_atom(name) do
    normalize_entry({Atom.to_string(name), cap})
  end

  defp normalize_entry({name, cap}) when is_binary(name) do
    name = String.trim(name)

    if name == "" or String.length(name) > @max_name_length do
      :error
    else
      case normalize_cap(cap) do
        {:ok, value} -> {:ok, name, value}
        :error -> :error
      end
    end
  end

  defp normalize_entry(_), do: :error

  defp normalize_cap(cap) when is_integer(cap) and cap >= 0 and cap <= @max_cap,
    do: {:ok, cap}

  defp normalize_cap(cap) when is_binary(cap) do
    case Integer.parse(String.trim(cap)) do
      {value, ""} -> normalize_cap(value)
      _ -> :error
    end
  end

  defp normalize_cap(_), do: :error
end

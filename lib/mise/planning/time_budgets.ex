defmodule Mise.Planning.TimeBudgets do
  @moduledoc """
  Per-weekday **active** (hands-on) dinner cooking time budget in minutes,
  stored as a JSON object in a text column.

  Shape: `%{"mon" => 45, ..., "sun" => 90}`, all seven weekday keys present,
  each an integer between 0 and 600. The planner sums the active minutes of the
  dinner cook event assigned to a cook on that weekday, including batch size
  once per producer, and rejects a day that exceeds the budget. Breakfast,
  lunch, snacks and prep sessions do not consume this dinner budget. Elapsed
  oven/simmer time is not capacity. The budget itself is never copied onto the
  slot.
  """

  use Ecto.Type

  alias Mise.Week

  @max_minutes 600
  @default_minutes 45

  @impl true
  def type, do: :string

  @impl true
  def cast(nil), do: {:ok, nil}
  def cast(map) when is_map(map), do: normalize(map)
  def cast(_), do: :error

  @impl true
  def load(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, map} when is_map(map) ->
        case normalize(map) do
          {:ok, normalized} -> {:ok, normalized}
          :error -> {:ok, default()}
        end

      _ ->
        {:ok, default()}
    end
  end

  def load(_), do: {:ok, default()}

  @impl true
  def dump(nil), do: {:ok, Jason.encode!(default())}

  def dump(map) when is_map(map) do
    case normalize(map) do
      {:ok, normalized} -> {:ok, Jason.encode!(normalized)}
      :error -> :error
    end
  end

  def dump(_), do: :error

  def default_minutes, do: @default_minutes

  def default do
    Map.new(Week.days(), fn day -> {day, @default_minutes} end)
  end

  @doc "The budget for a weekday key, falling back to the default."
  def minutes_for(%{} = budgets, day), do: Map.get(budgets, day, @default_minutes)

  defp normalize(map) do
    map = stringify_keys(map)

    if Enum.sort(Map.keys(map)) == Enum.sort(Week.days()) do
      normalize_days(map)
    else
      :error
    end
  end

  defp normalize_days(map) do
    Enum.reduce_while(map, {:ok, %{}}, fn {day, value}, {:ok, acc} ->
      case normalize_minutes(value) do
        {:ok, minutes} -> {:cont, {:ok, Map.put(acc, day, minutes)}}
        :error -> {:halt, :error}
      end
    end)
  end

  defp normalize_minutes(value) when is_integer(value) and value >= 0 and value <= @max_minutes,
    do: {:ok, value}

  defp normalize_minutes(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {minutes, ""} -> normalize_minutes(minutes)
      _ -> :error
    end
  end

  defp normalize_minutes(_), do: :error

  defp stringify_keys(map) do
    Map.new(map, fn
      {key, value} when is_atom(key) -> {Atom.to_string(key), value}
      {key, value} when is_binary(key) -> {key, value}
      {key, value} -> {inspect(key), value}
    end)
  end
end

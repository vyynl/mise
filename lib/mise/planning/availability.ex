defmodule Mise.Planning.Availability do
  @moduledoc """
  Per-weekday meal availability, stored as a JSON object in a text column.

  Shape: `%{"sun" => ["breakfast", "lunch", "dinner"], ...}` with all seven
  weekday keys present in Sunday-first order. Meal values are validated against
  `Mise.Week.slot_type_strings/0` and re-ordered canonically.

  The default is breakfast/lunch/dinner only. Snack planning is opt-in per
  weekday: `snacks` only appears once the user checks that column.

  Unknown weekdays and unknown meals are rejected rather than dropped: a typo
  must fail loudly instead of silently removing a meal from the plan. `nil`
  casts to `nil` (not to the default) so `validate_required/2` can fire.
  """

  use Ecto.Type

  alias Mise.Week

  @default_meals ~w(breakfast lunch dinner)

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

  @doc """
  The default: breakfast, lunch and dinner on every weekday.

  Snacks are deliberately absent so enabling snack planning is an explicit,
  per-weekday choice.
  """
  def default do
    Map.new(Week.days(), fn day -> {day, @default_meals} end)
  end

  @doc "Meals a user eats on the given weekday key."
  def meals_for(%{} = availability, day), do: Map.get(availability, day, [])

  defp normalize(map) do
    map = stringify_keys(map)

    if Enum.sort(Map.keys(map)) == Enum.sort(Week.days()) do
      normalize_days(map)
    else
      :error
    end
  end

  defp normalize_days(map) do
    Enum.reduce_while(Week.days(), {:ok, %{}}, fn day, {:ok, acc} ->
      case normalize_meals(Map.fetch!(map, day)) do
        {:ok, meals} -> {:cont, {:ok, Map.put(acc, day, meals)}}
        :error -> {:halt, :error}
      end
    end)
  end

  defp normalize_meals(meals) when is_list(meals) do
    known = Week.slot_type_strings()
    given = Enum.map(meals, &meal_value/1)

    if Enum.all?(given, &(&1 in known)) do
      {:ok, Enum.filter(known, &(&1 in given))}
    else
      :error
    end
  end

  defp normalize_meals(_), do: :error

  defp meal_value(value) when is_binary(value), do: value
  defp meal_value(value) when is_atom(value), do: Atom.to_string(value)
  defp meal_value(_value), do: nil

  defp stringify_keys(map) do
    Map.new(map, fn
      {key, value} when is_atom(key) -> {Atom.to_string(key), value}
      {key, value} when is_binary(key) -> {key, value}
      {key, value} -> {inspect(key), value}
    end)
  end
end

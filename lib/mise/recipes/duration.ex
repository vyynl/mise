defmodule Mise.Recipes.Duration do
  @moduledoc """
  Parses the duration strings recipe sites actually publish.

  Schema.org asks for ISO 8601 (`PT1H5M`), but real sites also emit
  `20 min + brine`, `1 hr 5 min`, `1½ hours`, `8-12 hr`, and `overnight`. The
  parser returns minutes for the active part and keeps the inactive suffix as a
  note. A range uses its upper bound so capacity is never undercounted.
  """

  alias Mise.Recipes.Measurement

  @doc """
  Parses a duration into `%{minutes: integer | nil, note: String.t() | nil,
  warning: String.t() | nil}`.
  """
  def parse(nil), do: %{minutes: nil, note: nil, warning: nil}

  def parse(value) when is_integer(value) and value >= 0,
    do: %{minutes: value, note: nil, warning: nil}

  def parse(value) when is_binary(value) do
    text = value |> String.trim() |> String.replace(~r/\s+/, " ")

    {duration, note} = split_suffix(text)

    cond do
      duration == "" ->
        %{minutes: nil, note: note, warning: "unresolved time: #{text}"}

      iso_minutes = iso_minutes(duration) ->
        %{minutes: iso_minutes, note: note, warning: nil}

      true ->
        case human_minutes(duration) do
          {:ok, minutes} ->
            %{minutes: minutes, note: note, warning: nil}

          :error ->
            %{minutes: nil, note: note, warning: "unresolved time: #{text}"}
        end
    end
  end

  def parse(_value), do: %{minutes: nil, note: nil, warning: nil}

  # "1 hr 5 min + 8-12 hr brine" → {"1 hr 5 min", "8-12 hr brine"}
  defp split_suffix(text) do
    case String.split(text, "+", parts: 2) do
      [duration, note] ->
        note = note |> String.trim() |> String.trim_leading(",") |> String.trim()
        {String.trim(duration), if(note == "", do: nil, else: note)}

      [duration] ->
        {String.trim(duration), nil}
    end
  end

  defp iso_minutes(text) do
    regex =
      ~r/^P(?:(?<days>\d+)D)?(?:T(?:(?<hours>\d+(?:[.,]\d+)?)H)?(?:(?<minutes>\d+(?:[.,]\d+)?)M)?(?:(?<seconds>\d+(?:[.,]\d+)?)S)?)?$/i

    case Regex.named_captures(regex, text) do
      nil ->
        nil

      captures ->
        days = int(captures["days"])
        hours = number(captures["hours"])
        minutes = number(captures["minutes"])
        seconds = number(captures["seconds"])

        total =
          days * 1440 +
            hours * 60 +
            minutes +
            seconds / 60

        round(total)
    end
  end

  defp human_minutes(text), do: accumulate_minutes(text, 0, false)

  defp accumulate_minutes(text, total, seen?) do
    text = String.trim(text)

    case parse_duration_token(text) do
      {:ok, increment, rest} -> accumulate_minutes(rest, total + increment, true)
      :error -> if seen?, do: {:ok, round(total)}, else: :error
    end
  end

  defp parse_duration_token(""), do: :error

  defp parse_duration_token(text) do
    {quantity, rest, _meta} = Measurement.take_quantity(text)

    with %Decimal{} = quantity <- quantity,
         {factor, rest} <- take_duration_unit(rest) do
      {:ok, quantity |> Decimal.mult(Decimal.new(factor)) |> Decimal.to_float(), rest}
    else
      _ -> :error
    end
  end

  defp take_duration_unit(text) do
    case Regex.run(~r/^([a-zA-Z]+)\.?\s*(.*)$/u, String.trim_leading(text)) do
      [_, unit, rest] ->
        case factor(unit) do
          nil -> :error
          factor -> {factor, rest}
        end

      _ ->
        :error
    end
  end

  defp factor(unit) do
    case String.downcase(unit) do
      unit when unit in ~w(min mins minute minutes m) -> 1
      unit when unit in ~w(h hr hrs hour hours) -> 60
      unit when unit in ~w(d day days) -> 1440
      _ -> nil
    end
  end

  defp number(nil), do: 0
  defp number(""), do: 0

  defp number(text) do
    case Measurement.number(text) do
      {:ok, value} -> Decimal.to_float(value)
      :error -> 0.0
    end
  end

  defp int(nil), do: 0

  defp int(text) do
    case Integer.parse(text) do
      {value, _} -> value
      :error -> 0
    end
  end
end

defmodule Mise.Recipes.StringList do
  @moduledoc "Stores a list of strings as a JSON array in a text column."

  use Ecto.Type

  alias Mise.Recipes.Text

  @impl true
  def type, do: :string

  @impl true
  def cast(list) when is_list(list) do
    {:ok,
     list
     |> Enum.map(&to_string/1)
     |> Enum.map(&Text.decode_entities/1)
     |> Enum.map(&String.trim/1)
     |> Enum.reject(&(&1 == ""))}
  end

  def cast(nil), do: {:ok, []}

  def cast(text) when is_binary(text),
    do: {:ok, String.split(Text.decode_entities(text), "\n", trim: true)}

  def cast(_), do: :error

  @impl true
  def load(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, list} when is_list(list) -> {:ok, Enum.map(list, &to_string/1)}
      _ -> {:ok, []}
    end
  end

  def load(_), do: {:ok, []}

  @impl true
  def dump(list) when is_list(list), do: {:ok, Jason.encode!(list)}
  def dump(nil), do: {:ok, "[]"}
  def dump(_), do: :error
end

defmodule Mise.Recipes.MeasurementComponents do
  @moduledoc """
  Stores the original additive/equivalent/range measurement expression as a JSON
  list in SQLite's text column.

  Each component is a map such as `%{"value" => "4", "unit" => "cup",
  "role" => "additive"}`. Values are strings because the list is an audit
  trail, not arithmetic input; canonical grams live in `grams`.
  """

  use Ecto.Type

  @impl true
  def type, do: :string

  @impl true
  def cast(nil), do: {:ok, []}
  def cast(list) when is_list(list), do: {:ok, list}
  def cast(_), do: :error

  @impl true
  def load(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, list} when is_list(list) -> {:ok, list}
      _ -> {:ok, []}
    end
  end

  def load(nil), do: {:ok, []}

  @impl true
  def dump(nil), do: {:ok, "[]"}
  def dump(list) when is_list(list), do: {:ok, Jason.encode!(list)}
  def dump(_), do: :error
end

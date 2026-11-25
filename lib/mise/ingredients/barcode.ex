defmodule Mise.Ingredients.Barcode do
  @moduledoc """
  Barcode lookup chain: Open Food Facts → USDA FoodData Central → manual entry.

  Returns a normalized candidate for the confirmation screen; it never writes.
  The user confirms (and may edit) before `Mise.Ingredients.save_scanned/2`
  persists anything.
  """

  alias Mise.Ingredients.{OpenFoodFacts, Usda}

  @type candidate :: %{
          name: String.t() | nil,
          brand: String.t() | nil,
          quantity: String.t() | nil,
          serving_size_g: Decimal.t() | nil,
          per_100g: map(),
          source: :off | :usda
        }

  @spec lookup(String.t(), keyword()) :: {:ok, candidate()} | {:error, term()}
  def lookup(barcode, opts \\ []) when is_binary(barcode) do
    barcode = String.trim(barcode)

    if valid_barcode?(barcode) do
      lookup_providers(barcode, opts)
    else
      {:error, :invalid_barcode}
    end
  end

  def valid_barcode?(barcode), do: Regex.match?(~r/^\d{8,14}$/, barcode)

  defp lookup_providers(barcode, opts) do
    case OpenFoodFacts.lookup(barcode, opts) do
      {:ok, candidate} -> {:ok, candidate}
      {:error, _off_reason} -> usda_or_not_found(barcode, opts)
    end
  end

  defp usda_or_not_found(barcode, opts) do
    case Usda.lookup(barcode, opts) do
      {:ok, candidate} -> {:ok, candidate}
      {:error, _usda_reason} -> {:error, :not_found}
    end
  end
end

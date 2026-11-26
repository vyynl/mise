defmodule Mise.Ingredients.Barcode do
  @moduledoc """
  Barcode lookup chain: Open Food Facts → USDA FoodData Central → manual entry.

  Returns a normalized candidate for the confirmation screen; it never writes.
  The user confirms (and may edit) before `Mise.Ingredients.save_scanned/2`
  persists anything.
  """

  alias Mise.Ingredients.{NutritionLabel, OpenFoodFacts, Usda}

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

  @doc """
  Provenance for a confirmed scan.

  A provider (`:off` or `:usda`) stays as the source when the user keeps the
  provider name and every label nutrient. Any name or nutrient edit records a
  manual confirmation.
  """
  def source_for(nil, _params, _show_nutrition), do: :manual

  def source_for(%{source: :off} = candidate, params, show_nutrition) do
    if edited?(candidate, params, show_nutrition), do: :manual_over_off, else: :off
  end

  def source_for(%{source: :usda} = candidate, params, show_nutrition) do
    if edited?(candidate, params, show_nutrition), do: :manual, else: :usda
  end

  defp edited?(candidate, params, show_nutrition) do
    name_changed = blank_to_nil(params["canonical_name"]) != candidate.name

    nutrients_changed =
      show_nutrition and NutritionLabel.params?(params) and
        Enum.any?(NutritionLabel.fields(), fn {field, _param} ->
          not same_decimal?(NutritionLabel.attrs(params)[field], candidate.per_100g[field])
        end)

    name_changed or nutrients_changed
  end

  defp same_decimal?(nil, nil), do: true
  defp same_decimal?(nil, _), do: false
  defp same_decimal?(_, nil), do: false
  defp same_decimal?(left, right), do: Decimal.equal?(left, right)

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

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

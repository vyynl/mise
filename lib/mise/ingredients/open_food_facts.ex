defmodule Mise.Ingredients.OpenFoodFacts do
  @moduledoc """
  Open Food Facts barcode lookup.

  Reads the product's per-100g nutriments and name. Any network or parse
  failure is returned as `{:error, reason}` and the caller falls through to
  USDA. No retries: a household scan should feel fast, and the fallback chain
  already exists.
  """

  @fields "product_name,brands,quantity,serving_size,serving_quantity,nutriments,categories_tags"

  def lookup(barcode, opts \\ []) when is_binary(barcode) do
    base =
      Keyword.get(opts, :base_url) || config(:off_base_url) || "https://world.openfoodfacts.org"

    url = String.trim_trailing(base, "/") <> "/api/v2/product/#{barcode}.json"

    case request(url, opts) do
      {:ok, %{status: 200, body: %{"status" => 1, "product" => product}}} when is_map(product) ->
        {:ok, normalize(product)}

      {:ok, %{status: 200}} ->
        {:error, :not_found}

      {:ok, %{status: status}} when status in [404, 400] ->
        {:error, :not_found}

      {:ok, %{status: _status}} ->
        {:error, :upstream_error}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def normalize(product) do
    nutriments = product["nutriments"] || %{}

    %{
      name: product["product_name"] |> blank_to_nil(),
      brand: product["brands"] |> blank_to_nil(),
      quantity: product["quantity"] |> blank_to_nil(),
      serving_size_g: serving_size_g(product),
      per_100g: %{
        kcal: kcal(nutriments),
        protein_g: number(nutriments["proteins_100g"]),
        carbs_g: number(nutriments["carbohydrates_100g"]),
        fat_g: number(nutriments["fat_100g"]),
        saturated_fat_g: number(nutriments["saturated-fat_100g"]),
        trans_fat_g: number(nutriments["trans-fat_100g"]),
        cholesterol_mg: milligrams(number(nutriments["cholesterol_100g"])),
        sodium_mg: sodium_mg(nutriments),
        fiber_g: number(nutriments["fiber_100g"]),
        sugars_g: number(nutriments["sugars_100g"]),
        added_sugars_g: number(nutriments["added-sugars_100g"])
      },
      source: :off
    }
  end

  defp request(url, opts) do
    req_options =
      [params: [fields: @fields], receive_timeout: 5_000, retry: false] ++
        Keyword.get(opts, :req_options, [])

    Req.get(url, req_options)
  end

  defp kcal(nutriments) do
    case number(nutriments["energy-kcal_100g"]) do
      nil ->
        case number(nutriments["energy_100g"]) do
          nil -> nil
          kilojoules -> Decimal.div(kilojoules, Decimal.new("4.184")) |> Decimal.round(1)
        end

      value ->
        value
    end
  end

  # Open Food Facts normalizes `_100g` nutrient values to grams except energy,
  # which is kJ. Stored cholesterol and sodium are milligrams.
  defp milligrams(nil), do: nil
  defp milligrams(grams), do: grams |> Decimal.mult(Decimal.new(1000)) |> Decimal.round(3)

  # Salt is 2.5 times sodium by mass, so sodium grams are salt grams / 2.5.
  defp sodium_mg(nutriments) do
    case number(nutriments["sodium_100g"]) do
      nil ->
        case number(nutriments["salt_100g"]) do
          nil -> nil
          salt -> salt |> Decimal.mult(Decimal.new(400)) |> Decimal.round(3)
        end

      sodium ->
        milligrams(sodium)
    end
  end

  defp serving_size_g(product) do
    case number(product["serving_quantity"]) do
      nil -> parse_serving_size(product["serving_size"])
      value -> value
    end
  end

  defp parse_serving_size(text) when is_binary(text) do
    case Regex.run(~r/(\d+(?:[.,]\d+)?)\s*g\b/i, text) do
      [_, value] -> number(value)
      _ -> nil
    end
  end

  defp parse_serving_size(_text), do: nil

  defp number(nil), do: nil
  defp number(""), do: nil
  defp number(value) when is_number(value), do: Decimal.from_float(value * 1.0)

  defp number(value) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, _rest} -> decimal
      :error -> nil
    end
  end

  defp number(_), do: nil

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value) when is_binary(value), do: String.trim(value)
  defp blank_to_nil(_), do: nil

  defp config(key), do: :mise |> Application.get_env(:barcode, []) |> Keyword.get(key)
end

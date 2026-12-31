defmodule Mise.Ingredients.Usda do
  @moduledoc """
  USDA FoodData Central fallback lookup.

  Requires `USDA_FDC_API_KEY`. Searches branded foods by GTIN and normalizes the
  nutrient list to per-100g values. When the key is absent the lookup is a
  no-op (`{:error, :not_configured}`), so the chain ends at manual entry.
  """

  def lookup(barcode, opts \\ []) when is_binary(barcode) do
    case Keyword.get(opts, :api_key) || config(:usda_api_key) do
      key when key not in [nil, ""] -> do_lookup(barcode, key, opts)
      _ -> {:error, :not_configured}
    end
  end

  @doc """
  Searches FoodData Central by ingredient name (generic foods first, branded as
  fallback) and normalizes the best match to per-100g values.
  """
  def lookup_name(name, opts \\ []) when is_binary(name) do
    case Keyword.get(opts, :api_key) || config(:usda_api_key) do
      key when key not in [nil, ""] -> do_lookup_name(name, key, opts)
      _ -> {:error, :not_configured}
    end
  end

  defp do_lookup_name(name, key, opts) do
    base =
      Keyword.get(opts, :base_url) || config(:usda_base_url) || "https://api.nal.usda.gov"

    url = String.trim_trailing(base, "/") <> "/fdc/v1/foods/search"

    params = [
      query: name,
      dataType: Keyword.get(opts, :data_type) || "Foundation,SR Legacy,Survey (FNDDS),Branded",
      pageSize: 1,
      api_key: key
    ]

    case request(url, params, opts) do
      {:ok, %{status: 200, body: %{"foods" => [food | _]}}} when is_map(food) ->
        {:ok, normalize(food)}

      {:ok, %{status: 200, body: %{"foods" => []}}} ->
        {:error, :not_found}

      {:ok, %{status: 200}} ->
        {:error, :not_found}

      {:ok, %{status: _status}} ->
        {:error, :upstream_error}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp do_lookup(barcode, key, opts) do
    base =
      Keyword.get(opts, :base_url) || config(:usda_base_url) || "https://api.nal.usda.gov"

    url = String.trim_trailing(base, "/") <> "/fdc/v1/foods/search"

    params = [
      query: barcode,
      dataType: "Branded",
      pageSize: 1,
      api_key: key
    ]

    case request(url, params, opts) do
      {:ok, %{status: 200, body: %{"foods" => [food | _]}}} when is_map(food) ->
        {:ok, normalize(food)}

      {:ok, %{status: 200, body: %{"foods" => []}}} ->
        {:error, :not_found}

      {:ok, %{status: 200}} ->
        {:error, :not_found}

      {:ok, %{status: _status}} ->
        {:error, :upstream_error}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def normalize(food) do
    nutrients = food["foodNutrients"] || []

    %{
      name: food["description"] |> blank_to_nil(),
      brand: food["brandOwner"] |> blank_to_nil(),
      quantity: nil,
      serving_size_g: serving_size_g(food),
      per_100g: %{
        kcal: nutrient(nutrients, ["energy"], "KCAL"),
        protein_g: nutrient(nutrients, ["protein"], nil),
        carbs_g: nutrient(nutrients, ["carbohydrate, by difference"], nil),
        fat_g: nutrient(nutrients, ["total lipid (fat)"], nil),
        saturated_fat_g: nutrient(nutrients, ["fatty acids, total saturated"], "G"),
        trans_fat_g: nutrient(nutrients, ["fatty acids, total trans"], "G"),
        cholesterol_mg: nutrient(nutrients, ["cholesterol"], "MG"),
        sodium_mg: nutrient(nutrients, ["sodium, na", "sodium"], "MG"),
        fiber_g: nutrient(nutrients, ["fiber, total dietary", "dietary fiber"], "G"),
        sugars_g:
          nutrient(
            nutrients,
            ["total sugars", "sugars, total including nlea", "sugars, total"],
            "G"
          ),
        added_sugars_g: nutrient(nutrients, ["sugars, added", "added sugars"], "G")
      },
      source: :usda,
      fdc_id: food["fdcId"]
    }
  end

  defp serving_size_g(food) do
    unit =
      food["servingSizeUnit"]
      |> to_string()
      |> String.downcase()

    if unit in ["g", "grm", "gram", "grams"] do
      to_decimal(food["servingSize"])
    end
  end

  defp request(url, params, opts) do
    req_options =
      [params: params, receive_timeout: 5_000, retry: false] ++
        Keyword.get(opts, :req_options, [])

    Req.get(url, req_options)
  end

  defp nutrient(nutrients, names, unit) do
    target = unit && String.downcase(unit)

    case find_nutrient(nutrients, names) do
      nil -> nil
      {value, actual_unit} -> convert_unit(value, actual_unit, target)
    end
  end

  defp find_nutrient(nutrients, names) do
    nutrients
    |> Enum.find(fn nutrient ->
      name = nutrient["nutrientName"] |> to_string() |> String.downcase()
      name in names
    end)
    |> case do
      nil ->
        nil

      nutrient ->
        unit = nutrient["unitName"] |> to_string() |> String.downcase()
        {to_decimal(nutrient["value"]), unit}
    end
  end

  defp convert_unit(value, _actual_unit, nil), do: value
  defp convert_unit(value, unit, unit), do: value
  defp convert_unit(value, "g", "mg"), do: Decimal.mult(value, Decimal.new(1000))

  defp convert_unit(value, "mg", "g"),
    do: value |> Decimal.div(Decimal.new(1000)) |> Decimal.round(3)

  defp convert_unit(value, unit, "mg") when unit in ["µg", "μg", "ug", "mcg"],
    do: value |> Decimal.div(Decimal.new(1000)) |> Decimal.round(3)

  defp convert_unit(_value, _actual_unit, _target), do: nil

  defp to_decimal(value) when is_number(value), do: Decimal.from_float(value * 1.0)

  defp to_decimal(value) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, _rest} -> decimal
      :error -> nil
    end
  end

  defp to_decimal(_), do: nil

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value) when is_binary(value), do: String.trim(value)
  defp blank_to_nil(_), do: nil

  defp config(key), do: :mise |> Application.get_env(:barcode, []) |> Keyword.get(key)
end

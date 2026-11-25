defmodule Mise.Ingredients.BarcodeTest do
  use ExUnit.Case, async: false

  alias Mise.Ingredients.{Barcode, OpenFoodFacts, Usda}

  @barcode "3017620422003"

  describe "eligible barcodes" do
    test "accepts 8–14 digits and rejects anything else" do
      assert Barcode.valid_barcode?("12345678")
      assert Barcode.valid_barcode?(@barcode)
      refute Barcode.valid_barcode?("1234")
      refute Barcode.valid_barcode?("12345678901234x")
      assert {:error, :invalid_barcode} = Barcode.lookup("abc")
    end
  end

  describe "open food facts" do
    test "normalizes product name and per-100g values" do
      Req.Test.stub(:barcode, fn conn ->
        assert conn.request_path == "/api/v2/product/#{@barcode}.json"

        Req.Test.json(conn, %{
          "status" => 1,
          "product" => %{
            "product_name" => "Nutella",
            "brands" => "Ferrero",
            "serving_size" => "15 g",
            "nutriments" => %{
              "energy-kcal_100g" => 539,
              "proteins_100g" => "6.3",
              "carbohydrates_100g" => "57.5",
              "fat_100g" => "30.9"
            }
          }
        })
      end)

      assert {:ok, result} =
               OpenFoodFacts.lookup(@barcode, req_options: [plug: {Req.Test, :barcode}])

      assert result.name == "Nutella"
      assert result.brand == "Ferrero"
      assert Decimal.equal?(result.serving_size_g, Decimal.new(15))
      assert Decimal.equal?(result.per_100g.kcal, Decimal.new(539))
      assert Decimal.equal?(result.per_100g.protein_g, Decimal.new("6.3"))
      assert result.source == :off
    end

    test "converts kilojoules when kcal is absent" do
      Req.Test.stub(:barcode, fn conn ->
        Req.Test.json(conn, %{
          "status" => 1,
          "product" => %{
            "product_name" => "Olive Oil",
            "nutriments" => %{"energy_100g" => 3700, "fat_100g" => 100}
          }
        })
      end)

      assert {:ok, result} =
               OpenFoodFacts.lookup(@barcode, req_options: [plug: {Req.Test, :barcode}])

      assert Decimal.equal?(Decimal.round(result.per_100g.kcal, 0), Decimal.new(884))
    end

    test "missing products are not errors" do
      Req.Test.stub(:barcode, fn conn ->
        conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{"status" => 0})
      end)

      assert {:error, :not_found} =
               OpenFoodFacts.lookup(@barcode, req_options: [plug: {Req.Test, :barcode}])
    end
  end

  describe "USDA" do
    test "normalizes branded food nutrients" do
      Req.Test.stub(:barcode, fn conn ->
        assert conn.query_string =~ "dataType=Branded"

        Req.Test.json(conn, %{
          "foods" => [
            %{
              "description" => "OAT MILK",
              "brandOwner" => "Acme",
              "servingSize" => 240,
              "servingSizeUnit" => "g",
              "foodNutrients" => [
                %{"nutrientName" => "Energy", "unitName" => "KCAL", "value" => 45},
                %{"nutrientName" => "Protein", "unitName" => "G", "value" => 1.2},
                %{
                  "nutrientName" => "Carbohydrate, by difference",
                  "unitName" => "G",
                  "value" => 7.0
                },
                %{"nutrientName" => "Total lipid (fat)", "unitName" => "G", "value" => 1.5}
              ]
            }
          ]
        })
      end)

      assert {:ok, result} =
               Usda.lookup(@barcode,
                 api_key: "test-key",
                 req_options: [plug: {Req.Test, :barcode}]
               )

      assert result.name == "OAT MILK"
      assert result.source == :usda
      assert Decimal.equal?(result.serving_size_g, Decimal.new(240))
      assert Decimal.equal?(result.per_100g.kcal, Decimal.new(45))
      assert Decimal.equal?(result.per_100g.protein_g, Decimal.new("1.2"))
    end

    test "without an API key it is a no-op" do
      assert {:error, :not_configured} = Usda.lookup(@barcode, api_key: nil)
    end
  end

  describe "fallback chain" do
    test "falls through from OFF to USDA" do
      Req.Test.stub(:barcode, fn conn ->
        case conn.request_path do
          "/api/v2/product/" <> _ ->
            conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{"status" => 0})

          "/fdc/v1/foods/search" ->
            Req.Test.json(conn, %{
              "foods" => [
                %{
                  "description" => "FALLBACK PRODUCT",
                  "foodNutrients" => [
                    %{"nutrientName" => "Energy", "unitName" => "KCAL", "value" => 120}
                  ]
                }
              ]
            })
        end
      end)

      assert {:ok, result} =
               Barcode.lookup(@barcode,
                 api_key: "test-key",
                 req_options: [plug: {Req.Test, :barcode}]
               )

      assert result.name == "FALLBACK PRODUCT"
      assert result.source == :usda
    end

    test "ends at not_found when both providers miss" do
      Req.Test.stub(:barcode, fn conn ->
        conn |> Plug.Conn.put_status(404) |> Req.Test.json(%{"status" => 0})
      end)

      assert {:error, :not_found} =
               Barcode.lookup(@barcode,
                 api_key: "test-key",
                 req_options: [plug: {Req.Test, :barcode}]
               )
    end
  end
end

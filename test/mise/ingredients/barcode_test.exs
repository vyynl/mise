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

    test "normalizes label sub-nutrients and converts sodium and cholesterol to mg" do
      Req.Test.stub(:barcode, fn conn ->
        Req.Test.json(conn, %{
          "status" => 1,
          "product" => %{
            "product_name" => "Butter",
            "nutriments" => %{
              "energy-kcal_100g" => 717,
              "saturated-fat_100g" => "51.4",
              "trans-fat_100g" => 3.3,
              "cholesterol_100g" => 0.215,
              "sodium_100g" => 0.011,
              "fiber_100g" => 0,
              "sugars_100g" => "0.06",
              "added-sugars_100g" => 0
            }
          }
        })
      end)

      assert {:ok, result} =
               OpenFoodFacts.lookup(@barcode, req_options: [plug: {Req.Test, :barcode}])

      assert Decimal.equal?(result.per_100g.saturated_fat_g, Decimal.new("51.4"))
      assert Decimal.equal?(result.per_100g.trans_fat_g, Decimal.new("3.3"))
      assert Decimal.equal?(result.per_100g.cholesterol_mg, Decimal.new("215"))
      assert Decimal.equal?(result.per_100g.sodium_mg, Decimal.new("11"))
      assert Decimal.equal?(result.per_100g.fiber_g, Decimal.new(0))
      assert Decimal.equal?(result.per_100g.sugars_g, Decimal.new("0.06"))
      assert Decimal.equal?(result.per_100g.added_sugars_g, Decimal.new(0))
    end

    test "derives sodium from salt when sodium is absent" do
      Req.Test.stub(:barcode, fn conn ->
        Req.Test.json(conn, %{
          "status" => 1,
          "product" => %{
            "product_name" => "Salted Crackers",
            "nutriments" => %{"energy-kcal_100g" => 450, "salt_100g" => 0.107}
          }
        })
      end)

      assert {:ok, result} =
               OpenFoodFacts.lookup(@barcode, req_options: [plug: {Req.Test, :barcode}])

      assert Decimal.equal?(result.per_100g.sodium_mg, Decimal.new("42.8"))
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
                %{"nutrientName" => "Total lipid (fat)", "unitName" => "G", "value" => 1.5},
                %{
                  "nutrientName" => "Fatty acids, total saturated",
                  "unitName" => "G",
                  "value" => 0.2
                },
                %{"nutrientName" => "Fatty acids, total trans", "unitName" => "G", "value" => 0},
                %{"nutrientName" => "Cholesterol", "unitName" => "MG", "value" => 5},
                %{"nutrientName" => "Sodium, Na", "unitName" => "G", "value" => 0.05},
                %{"nutrientName" => "Fiber, total dietary", "unitName" => "G", "value" => 1.0},
                %{"nutrientName" => "Total Sugars", "unitName" => "G", "value" => 6.0},
                %{"nutrientName" => "Sugars, added", "unitName" => "G", "value" => 3.0}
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
      assert Decimal.equal?(result.per_100g.saturated_fat_g, Decimal.new("0.2"))
      assert Decimal.equal?(result.per_100g.trans_fat_g, Decimal.new(0))
      assert Decimal.equal?(result.per_100g.cholesterol_mg, Decimal.new(5))
      assert Decimal.equal?(result.per_100g.sodium_mg, Decimal.new(50))
      assert Decimal.equal?(result.per_100g.fiber_g, Decimal.new(1))
      assert Decimal.equal?(result.per_100g.sugars_g, Decimal.new(6))
      assert Decimal.equal?(result.per_100g.added_sugars_g, Decimal.new(3))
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

  describe "confirmed source" do
    @candidate %{
      name: "Milk",
      source: :off,
      per_100g: %{saturated_fat_g: Decimal.new(2)}
    }

    test "keeps the provider when the name and nutrients are unchanged" do
      assert Barcode.source_for(@candidate, %{"canonical_name" => "Milk"}, true) == :off

      assert Barcode.source_for(
               %{@candidate | source: :usda},
               %{"canonical_name" => "Milk"},
               true
             ) == :usda
    end

    test "a sub-nutrient edit marks Open Food Facts as manual" do
      params = %{
        "canonical_name" => "Milk",
        "serving_size_g" => "100",
        "saturated_fat_g_per_serving" => "3"
      }

      assert Barcode.source_for(@candidate, params, true) == :manual_over_off
    end

    test "a name edit marks USDA as manual" do
      candidate = %{@candidate | source: :usda}

      assert Barcode.source_for(candidate, %{"canonical_name" => "Oat Milk"}, true) == :manual
    end

    test "nutrition edits are ignored when nutrition display is off" do
      params = %{
        "canonical_name" => "Milk",
        "serving_size_g" => "100",
        "saturated_fat_g_per_serving" => "3"
      }

      assert Barcode.source_for(@candidate, params, false) == :off
    end

    test "manual entry has manual provenance" do
      assert Barcode.source_for(nil, %{"canonical_name" => "Milk"}, true) == :manual
    end
  end
end

defmodule Mise.Recipes.PhotoImportTest do
  use Mise.DataCase, async: false

  alias Mise.Recipes.PhotoImport
  alias Mise.Recipes.PhotoImport.OpenAiCompatible

  setup do
    previous = Application.get_env(:mise, :photo_import_fixture)

    on_exit(fn ->
      if previous do
        Application.put_env(:mise, :photo_import_fixture, previous)
      else
        Application.delete_env(:mise, :photo_import_fixture)
      end
    end)

    :ok
  end

  test "returns validated attributes from the fixture adapter" do
    Application.put_env(:mise, :photo_import_fixture, %{
      "title" => "Photo Soup",
      "servings" => 4,
      "raw_ingredients" => ["200 g onion", "1 each garlic"],
      "instructions" => "Cook the onions, then add the garlic.",
      "prep_minutes" => 10,
      "confidence" => 0.9
    })

    assert {:ok, attrs} = PhotoImport.propose(<<0xFF, 0xD8>>, "image/jpeg")

    assert attrs.title == "Photo Soup"
    assert attrs.servings == 4
    assert attrs.raw_ingredients == ["200 g onion", "1 each garlic"]
    assert attrs.prep_minutes == 10
  end

  test "rejects unknown output keys and missing ingredients" do
    Application.put_env(:mise, :photo_import_fixture, %{
      "title" => "Photo Soup",
      "raw_ingredients" => [],
      "confidence" => 0.9,
      "calories" => 500
    })

    assert {:error, :invalid_output} = PhotoImport.propose(<<0xFF>>, "image/png")
  end

  test "filters model text for a nutrition-off viewer" do
    Application.put_env(:mise, :photo_import_fixture, %{
      "title" => "Photo Soup",
      "raw_ingredients" => ["200 g onion"],
      "instructions" => "Cook the onions. It has 500 calories.",
      "confidence" => 0.9
    })

    assert {:ok, attrs} =
             PhotoImport.propose(<<0xFF>>, "image/webp", show_nutrition: false)

    refute attrs.instructions =~ "calories"
  end

  test "propose_many validates the photo count and supports several pages" do
    Application.put_env(:mise, :photo_import_fixture, %{
      "title" => "Photo Soup",
      "raw_ingredients" => ["200 g onion"],
      "confidence" => 0.9
    })

    assert {:ok, %{title: "Photo Soup"}} =
             PhotoImport.propose_many(
               [{<<0xFF>>, "image/jpeg"}, {<<0xFE>>, "image/png"}],
               show_nutrition: false
             )

    assert {:error, :no_images} = PhotoImport.propose_many([])
    assert {:error, :invalid_image} = PhotoImport.propose_many([{"", "image/jpeg"}])

    too_many = for _ <- 1..6, do: {<<0xFF>>, "image/jpeg"}
    assert {:error, :too_many_images} = PhotoImport.propose_many(too_many)
  end

  test "rejects unsupported image types" do
    Application.put_env(:mise, :photo_import_fixture, %{
      "title" => "Photo Soup",
      "raw_ingredients" => ["200 g onion"],
      "confidence" => 0.9
    })

    assert {:error, :unsupported_image_type} = PhotoImport.propose(<<0xFF>>, "image/gif")
  end

  test "reports a missing vision configuration" do
    Application.put_env(:mise, :photo_import_fixture, {:error, :vision_unavailable})

    assert {:error, :vision_unavailable} = PhotoImport.propose(<<0xFF>>, "image/jpeg")
  end

  test "uses one DeepSeek key and base URL when photo settings are empty" do
    previous_photo = Application.get_env(:mise, :photo_import)
    previous_llm = Application.get_env(:mise, :llm)

    on_exit(fn ->
      Application.put_env(:mise, :photo_import, previous_photo)
      Application.put_env(:mise, :llm, previous_llm)
    end)

    Application.put_env(:mise, :photo_import,
      adapter: OpenAiCompatible,
      api_key: nil,
      base_url: nil,
      model: nil,
      req_options: [plug: {Req.Test, :photo_import}]
    )

    Application.put_env(
      :mise,
      :llm,
      Keyword.merge(previous_llm || [],
        api_key: "deepseek-key",
        base_url: "https://api.deepseek.com",
        model: "deepseek-chat"
      )
    )

    Req.Test.stub(:photo_import, fn conn ->
      assert Plug.Conn.get_req_header(conn, "authorization") == ["Bearer deepseek-key"]
      assert conn.host == "api.deepseek.com"

      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(self(), {:vision_request, Jason.decode!(body)})

      Req.Test.json(conn, %{
        "choices" => [
          %{
            "message" => %{
              "content" =>
                Jason.encode!(%{
                  "title" => "Soup",
                  "raw_ingredients" => ["1 onion"],
                  "confidence" => 0.9
                })
            }
          }
        ]
      })
    end)

    assert {:ok, %{title: "Soup"}} = PhotoImport.propose(<<1>>, "image/jpeg")
    assert_received {:vision_request, %{"model" => "deepseek-flash"}}
  end

  test "the OpenAI-compatible adapter sends photo overrides and parses JSON" do
    previous = Application.get_env(:mise, :photo_import)

    on_exit(fn -> Application.put_env(:mise, :photo_import, previous) end)

    Application.put_env(:mise, :photo_import,
      adapter: OpenAiCompatible,
      api_key: "test-key",
      base_url: "http://vision.test/v1",
      model: "vision-model",
      timeout_ms: 1_000,
      req_options: [plug: {Req.Test, :photo_import}]
    )

    Req.Test.stub(:photo_import, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(self(), {:vision_request, Jason.decode!(body)})

      Req.Test.json(conn, %{
        "choices" => [
          %{
            "message" => %{
              "content" =>
                Jason.encode!(%{
                  "title" => "Vision Soup",
                  "raw_ingredients" => ["1 onion"],
                  "confidence" => 0.8
                })
            }
          }
        ]
      })
    end)

    assert {:ok, attrs} = PhotoImport.propose(<<1, 2, 3>>, "image/jpeg")
    assert attrs.title == "Vision Soup"

    assert_received {:vision_request, request}
    assert request["model"] == "vision-model"

    assert [
             %{"content" => [%{"type" => "text"}, %{"image_url" => %{"url" => url}}]}
           ] = request["messages"] |> Enum.drop(1)

    assert String.starts_with?(url, "data:image/jpeg;base64,")
  end

  test "the OpenAI-compatible adapter sends multiple photos in one request" do
    previous = Application.get_env(:mise, :photo_import)

    on_exit(fn -> Application.put_env(:mise, :photo_import, previous) end)

    Application.put_env(:mise, :photo_import,
      adapter: OpenAiCompatible,
      api_key: "test-key",
      base_url: "http://vision.test/v1",
      model: "vision-model",
      timeout_ms: 1_000,
      req_options: [plug: {Req.Test, :photo_import}]
    )

    Req.Test.stub(:photo_import, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(self(), {:vision_request, Jason.decode!(body)})

      Req.Test.json(conn, %{
        "choices" => [
          %{
            "message" => %{
              "content" =>
                Jason.encode!(%{
                  "title" => "Multi-page Soup",
                  "raw_ingredients" => ["1 onion"],
                  "confidence" => 0.8
                })
            }
          }
        ]
      })
    end)

    assert {:ok, %{title: "Multi-page Soup"}} =
             PhotoImport.propose_many([{<<1>>, "image/jpeg"}, {<<2>>, "image/png"}])

    assert_received {:vision_request, request}

    assert [%{"content" => [%{"type" => "text"} | images]}] =
             request["messages"] |> Enum.drop(1)

    assert length(images) == 2
    assert Enum.all?(images, &(&1["type"] == "image_url"))

    assert Enum.map(images, & &1["image_url"]["url"]) == [
             "data:image/jpeg;base64,#{Base.encode64(<<1>>)}",
             "data:image/png;base64,#{Base.encode64(<<2>>)}"
           ]
  end
end

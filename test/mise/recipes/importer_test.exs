defmodule Mise.Recipes.ImporterTest do
  use ExUnit.Case, async: false

  alias Mise.Recipes.{Importer, IngredientParser, JsonLd, UrlGuard}

  @json_ld_recipe """
  {
    "@context": "https://schema.org",
    "@type": "Recipe",
    "name": "Chicken Tikka Masala",
    "recipeCuisine": "Indian",
    "recipeCategory": "Entree",
    "recipeYield": "4 servings",
    "prepTime": "PT15M",
    "cookTime": "PT30M",
    "image": "https://example.com/tikka.jpg",
    "author": {"@type": "Person", "name": "Chef Ada"},
    "recipeIngredient": ["500 g chicken breast", "1 cup yogurt", "2 each onion"],
    "recipeInstructions": [
      {"@type": "HowToStep", "text": "Marinate the chicken."},
      {"@type": "HowToStep", "text": "Cook until tender."}
    ]
  }
  """

  defp html_with_json_ld(json) do
    """
    <html>
      <head><title>Fallback title</title></head>
      <body>
        <h1>Tikka</h1>
        <script type="application/ld+json">#{json}</script>
      </body>
    </html>
    """
  end

  describe "JSON-LD import" do
    test "extracts the recipe fields" do
      assert {:ok, proposal} =
               Importer.parse(html_with_json_ld(@json_ld_recipe), "https://example.com/r")

      assert proposal.title == "Chicken Tikka Masala"
      assert proposal.cuisine == "Indian"
      assert proposal.role == :entree
      assert proposal.servings == 4
      assert proposal.prep_minutes == 15
      assert proposal.cook_minutes == 30
      assert proposal.active_minutes == 15
      assert proposal.image_url == "https://example.com/tikka.jpg"
      assert proposal.chef_or_origin == "Chef Ada"
      assert proposal.source_url == "https://example.com/r"
      assert proposal.raw_ingredients == ["500 g chicken breast", "1 cup yogurt", "2 each onion"]
      assert proposal.instructions =~ "Marinate the chicken."
      assert proposal.components == []
      assert proposal.warnings == []
    end

    test "finds recipes inside @graph" do
      json = """
      {
        "@context": "https://schema.org",
        "@graph": [
          {"@type": "WebPage", "name": "Page"},
          {"@type": "Recipe", "name": "Graph Recipe", "recipeIngredient": ["1 onion"]}
        ]
      }
      """

      assert {:ok, proposal} = Importer.parse(html_with_json_ld(json))
      assert proposal.title == "Graph Recipe"
    end

    test "proposes a component split from named HowToSections" do
      json = """
      {
        "@type": "Recipe",
        "name": "Koftas with Slaw",
        "recipeIngredient": ["500 g lamb mince", "1 head cabbage"],
        "recipeInstructions": [
          {
            "@type": "HowToSection",
            "name": "Koftas",
            "itemListElement": [{"@type": "HowToStep", "text": "Roll and grill."}]
          },
          {
            "@type": "HowToSection",
            "name": "Slaw",
            "itemListElement": [{"@type": "HowToStep", "text": "Shred and dress."}]
          }
        ]
      }
      """

      assert {:ok, proposal} = Importer.parse(html_with_json_ld(json))
      assert length(proposal.components) == 2
      assert Enum.map(proposal.components, & &1.title) == ["Koftas", "Slaw"]
      assert proposal.instructions =~ "Koftas"
    end
  end

  describe "fallback import" do
    test "parses without JSON-LD and flags the heuristic" do
      html = """
      <html><head><title>Heuristic Soup</title></head>
      <body>
        <h1>Heuristic Soup</h1>
        <ul class="recipe-ingredients">
          <li>2 carrots</li>
          <li>1 onion</li>
        </ul>
        <div class="instructions">Chop everything. Simmer.</div>
      </body></html>
      """

      assert {:ok, proposal} = Importer.parse(html)
      assert proposal.title == "Heuristic Soup"
      assert proposal.raw_ingredients == ["2 carrots", "1 onion"]
      assert proposal.instructions =~ "Simmer"
      assert proposal.warnings != []
    end
  end

  describe "fetch" do
    test "fetches and parses through Req" do
      Req.Test.stub(:recipe_import, fn conn ->
        Req.Test.html(conn, html_with_json_ld(@json_ld_recipe))
      end)

      assert {:ok, proposal} =
               Importer.fetch("https://example.com/recipe",
                 req_options: [plug: {Req.Test, :recipe_import}]
               )

      assert proposal.title == "Chicken Tikka Masala"
    end

    test "maps HTTP failures to an error" do
      Req.Test.stub(:recipe_import, fn conn ->
        conn |> Plug.Conn.put_status(404) |> Req.Test.text("nope")
      end)

      assert {:error, {:http_status, 404}} =
               Importer.fetch("https://example.com/missing",
                 req_options: [plug: {Req.Test, :recipe_import}]
               )
    end

    test "rejects redirects into private hosts" do
      Req.Test.stub(:recipe_import, fn conn ->
        conn
        |> Plug.Conn.put_status(302)
        |> Plug.Conn.put_resp_header("location", "http://127.0.0.1:4000/secret")
        |> Req.Test.text("")
      end)

      assert {:error, :private_host} =
               Importer.fetch("https://example.com/redirect",
                 req_options: [plug: {Req.Test, :recipe_import}]
               )
    end

    test "follows safe redirects" do
      Req.Test.stub(:recipe_import, fn conn ->
        case conn.request_path do
          "/start" ->
            conn
            |> Plug.Conn.put_status(302)
            |> Plug.Conn.put_resp_header("location", "https://example.com/final")
            |> Req.Test.text("")

          "/final" ->
            Req.Test.html(conn, html_with_json_ld(@json_ld_recipe))
        end
      end)

      assert {:ok, proposal} =
               Importer.fetch("https://example.com/start",
                 req_options: [plug: {Req.Test, :recipe_import}]
               )

      assert proposal.title == "Chicken Tikka Masala"
    end
  end

  describe "URL guard" do
    test "accepts public http(s) URLs" do
      assert {:ok, %URI{host: "example.com"}} = UrlGuard.validate("https://example.com/recipe")
      assert {:ok, %URI{host: "example.com"}} = UrlGuard.validate("http://example.com/r")
    end

    test "rejects private, loopback and non-http URLs" do
      assert {:error, :private_host} = UrlGuard.validate("http://localhost:4000/r")
      assert {:error, :private_host} = UrlGuard.validate("http://127.0.0.1/r")
      assert {:error, :private_host} = UrlGuard.validate("http://192.168.1.10/r")
      assert {:error, :private_host} = UrlGuard.validate("http://10.0.0.5/r")
      assert {:error, :invalid_scheme} = UrlGuard.validate("file:///etc/passwd")
      assert {:error, :invalid_scheme} = UrlGuard.validate("ftp://example.com/r")
      assert {:error, :invalid_url} = UrlGuard.validate("not a url")
    end
  end

  describe "ingredient line parser" do
    test "mixed numbers, fractions and attached units" do
      assert %{quantity: quantity, unit: "cup", name: "flour"} =
               IngredientParser.parse("1 1/2 cups flour")

      assert Decimal.equal?(quantity, Decimal.new("1.5"))

      assert %{quantity: half, unit: "tsp", name: "salt"} = IngredientParser.parse("½ tsp salt")
      assert Decimal.equal?(half, Decimal.new("0.5"))

      assert %{quantity: grams, unit: "g", name: "butter"} = IngredientParser.parse("250g butter")
      assert Decimal.equal?(grams, Decimal.new(250))

      assert %{quantity: kg, unit: "kg", name: "potatoes"} =
               IngredientParser.parse("1,5 kg potatoes")

      assert Decimal.equal?(kg, Decimal.new("1.5"))
    end

    test "handles adjective-led lines and articles" do
      assert %{quantity: two, unit: nil, name: "large eggs"} =
               IngredientParser.parse("2 large eggs")

      assert Decimal.equal?(two, Decimal.new(2))

      assert %{quantity: one, unit: "pinch", name: "salt"} =
               IngredientParser.parse("a pinch of salt")

      assert Decimal.equal?(one, Decimal.new(1))
    end

    test "never raises on unparseable lines" do
      assert %{quantity: nil, name: "salt to taste"} = IngredientParser.parse("salt to taste")
    end
  end

  describe "JSON-LD script safety" do
    test "escapes closing script tags" do
      script = JsonLd.script(%{"name" => "evil</script><script>alert(1)</script>"})
      refute script =~ "</script>"
      assert script =~ "<\\/script>"
    end
  end
end

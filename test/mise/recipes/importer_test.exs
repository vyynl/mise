defmodule Mise.Recipes.ImporterTest do
  use Mise.DataCase, async: false

  alias Mise.Recipes.{Duration, Importer, IngredientParser, JsonLd, UrlGuard}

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

    test "captures the description and normalizes line endings" do
      json = """
      {
        "@type": "Recipe",
        "name": "Ramen",
        "description": "A creamy bowl.\\r\\nSecond line.",
        "recipeIngredient": ["8 oz ramen noodles"],
        "recipeInstructions": [{"@type": "HowToStep", "text": "Boil noodles.\\r\\nServe."}]
      }
      """

      assert {:ok, proposal} = Importer.parse(html_with_json_ld(json))
      assert proposal.notes == "A creamy bowl.\nSecond line."
      refute proposal.notes =~ "\r"
      assert proposal.instructions == "Boil noodles.\nServe."
      refute proposal.instructions =~ "\r"
    end

    test "keeps generic phase sections inline instead of splitting" do
      json = """
      {
        "@type": "Recipe",
        "name": "Koftas with Slaw",
        "recipeIngredient": ["500 g lamb mince", "1 head cabbage"],
        "recipeInstructions": [
          {
            "@type": "HowToSection",
            "name": "Cooking:",
            "itemListElement": [{"@type": "HowToStep", "text": "Roll and grill."}]
          },
          {
            "@type": "HowToSection",
            "name": "Serving:",
            "itemListElement": [{"@type": "HowToStep", "text": "Serve with slaw."}]
          }
        ]
      }
      """

      assert {:ok, proposal} = Importer.parse(html_with_json_ld(json))
      assert proposal.components == []
      assert proposal.instructions =~ "Cooking:"
      assert proposal.instructions =~ "Serving:"
      assert "section headings kept inline; no component split detected" in proposal.warnings
    end

    test "proposes a component only when a section owns ingredient data" do
      json = """
      {
        "@type": "Recipe",
        "name": "Koftas with Slaw",
        "recipeIngredient": ["500 g lamb mince"],
        "recipeInstructions": [
          {
            "@type": "HowToSection",
            "name": "Koftas",
            "recipeIngredient": ["500 g lamb mince"],
            "itemListElement": [{"@type": "HowToStep", "text": "Roll and grill."}]
          },
          {
            "@type": "HowToSection",
            "name": "Serving:",
            "itemListElement": [{"@type": "HowToStep", "text": "Serve."}]
          }
        ]
      }
      """

      assert {:ok, proposal} = Importer.parse(html_with_json_ld(json))
      assert Enum.map(proposal.components, & &1.title) == ["Koftas"]
    end
  end

  describe "multi-recipe import" do
    test "collects every Recipe node from a JSON-LD array" do
      json = """
      [
        {
          "@type": "Recipe",
          "name": "First Soup",
          "recipeIngredient": ["1 onion"],
          "recipeInstructions": [{"@type": "HowToStep", "text": "Simmer."}]
        },
        {
          "@type": "Recipe",
          "name": "Second Soup",
          "recipeIngredient": ["2 carrots"],
          "recipeInstructions": [{"@type": "HowToStep", "text": "Roast."}]
        }
      ]
      """

      assert {:ok, [first, second]} = Importer.parse_many(html_with_json_ld(json))
      assert first.title == "First Soup"
      assert first.raw_ingredients == ["1 onion"]
      assert second.title == "Second Soup"
      assert second.raw_ingredients == ["2 carrots"]
      assert {:ok, %{title: "First Soup"}} = Importer.parse(html_with_json_ld(json))
    end

    test "collects every Recipe node from a JSON-LD @graph" do
      json = """
      {
        "@context": "https://schema.org",
        "@graph": [
          {"@type": "WebPage", "name": "Page"},
          {"@type": "Recipe", "name": "Graph One", "recipeIngredient": ["1 onion"]},
          {"@type": "Recipe", "name": "Graph Two", "recipeIngredient": ["2 lemons"]}
        ]
      }
      """

      assert {:ok, [one, two]} = Importer.parse_many(html_with_json_ld(json))
      assert one.title == "Graph One"
      assert two.title == "Graph Two"
      assert two.raw_ingredients == ["2 lemons"]
    end

    test "recovers raw control characters in JSON-LD strings" do
      json = """
      {
        "@type": "Recipe",
        "name": "Line Break Soup",
        "description": "first line
      second line",
        "recipeIngredient": ["1 onion"],
        "recipeInstructions": [{"@type": "HowToStep", "text": "Simmer."}]
      }
      """

      html = """
      <html><head><title>Wrong HTML Title</title></head>
      <body>
        <h1>Wrong HTML Title</h1>
        <script type="application/ld+json">#{json}</script>
      </body></html>
      """

      assert {:ok, proposal} = Importer.parse(html)
      assert proposal.title == "Line Break Soup"
      assert proposal.field_sources.title == :json_ld
      assert proposal.raw_ingredients == ["1 onion"]
      assert proposal.instructions =~ "Simmer."
    end

    test "does not reuse one recipe's HTML fallback for another JSON-LD recipe" do
      json = """
      [
        {
          "@type": "Recipe",
          "name": "Has Fallback",
          "recipeInstructions": [{"@type": "HowToStep", "text": "Cook."}]
        },
        {
          "@type": "Recipe",
          "name": "No Fallback",
          "recipeInstructions": [{"@type": "HowToStep", "text": "Bake."}]
        }
      ]
      """

      html = """
      <html><head><title>Has Fallback</title></head>
      <body>
        <h1>Has Fallback</h1>
        <ul class="recipe-ingredients"><li>1 onion</li></ul>
        <script type="application/ld+json">#{json}</script>
      </body></html>
      """

      assert {:ok, [first, second]} = Importer.parse_many(html)
      assert first.title == "Has Fallback"
      assert first.raw_ingredients == ["1 onion"]
      assert second.title == "No Fallback"
      assert second.raw_ingredients == []
      assert "ingredients missing" in second.warnings
    end

    test "returns no proposals for an empty page" do
      assert {:ok, []} = Importer.parse_many("<html><body></body></html>")
      assert {:error, :no_recipe} = Importer.parse("<html><body></body></html>")
    end

    test "splits the saved multi-recipe HTML fixture into three separate recipes" do
      html = File.read!("test/fixtures/imports/weeknight-sample.html")
      url = "https://www.joshuaweissman.com/recipes/easy-and-healthy-weeknight-meals-recipes"

      assert {:ok, [steak, tikka, alfredo] = proposals} = Importer.parse_many(html, url)

      assert Enum.map(proposals, & &1.title) == [
               "Steak Gyro Wrap",
               "Chicken Tikka Masala",
               "Chicken Alfredo"
             ]

      assert Enum.map(proposals, &length(&1.ingredients)) == [24, 23, 11]
      assert {steak.prep_minutes, steak.cook_minutes} == {20, 8}
      assert {tikka.prep_minutes, tikka.cook_minutes} == {5, 25}
      assert {alfredo.prep_minutes, alfredo.cook_minutes} == {10, 30}

      assert steak.instructions =~ "Feta Garlic Sauce"
      refute steak.instructions =~ "Chicken Alfredo"
      refute Enum.any?(steak.raw_ingredients, &(&1 =~ "tagliatelle"))
      assert Enum.any?(alfredo.raw_ingredients, &(&1 =~ "tagliatelle"))
      refute Enum.any?(alfredo.raw_ingredients, &(&1 =~ "feta cheese"))

      assert Enum.all?(proposals, &(&1.components == []))
      assert Enum.all?(proposals, &(&1.field_sources.ingredients == :html))
      assert Enum.all?(proposals, &("ingredients read from the HTML fallback" in &1.warnings))

      assert {:ok, %{title: "Steak Gyro Wrap"}} = Importer.parse(html, url)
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

    test "fetches and annotates multiple proposals" do
      json = """
      [
        {"@type": "Recipe", "name": "Fetch One", "recipeIngredient": ["1 onion"]},
        {"@type": "Recipe", "name": "Fetch Two", "recipeIngredient": ["2 carrots"]}
      ]
      """

      Req.Test.stub(:recipe_import, fn conn ->
        Req.Test.html(conn, html_with_json_ld(json))
      end)

      assert {:ok, [one, two]} =
               Importer.fetch_many("https://example.com/multi",
                 req_options: [plug: {Req.Test, :recipe_import}]
               )

      assert one.title == "Fetch One"
      assert hd(one.ingredients).match
      assert two.title == "Fetch Two"

      assert {:ok, %{title: "Fetch One"}} =
               Importer.fetch("https://example.com/multi",
                 req_options: [plug: {Req.Test, :recipe_import}]
               )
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

      assert %{quantity: grams, unit: "g", name: "potatoes", grams: grams} =
               IngredientParser.parse("1,5 kg potatoes")

      assert Decimal.equal?(grams, Decimal.new("1500"))
    end

    test "handles adjective-led lines and articles" do
      assert %{quantity: two, unit: "each", name: "eggs", notes: "large"} =
               IngredientParser.parse("2 large eggs")

      assert Decimal.equal?(two, Decimal.new(2))

      assert %{quantity: one, unit: "pinch", name: "salt"} =
               IngredientParser.parse("a pinch of salt")

      assert Decimal.equal?(one, Decimal.new(1))
    end

    test "never raises on unparseable lines" do
      assert %{quantity: nil, name: "salt to taste"} = IngredientParser.parse("salt to taste")
    end

    test "keeps count amounts in count units and moves size into notes" do
      assert %{quantity: half, unit: "each", name: "onion", notes: "large"} =
               IngredientParser.parse("1/2 large onion")

      assert Decimal.equal?(half, Decimal.new("0.5"))

      assert %{quantity: two, unit: "clove", name: "garlic", amount_dimension: :count} =
               IngredientParser.parse("2 cloves garlic")

      assert Decimal.equal?(two, Decimal.new(2))

      assert %{quantity: one, unit: "breast", name: "chicken breast"} =
               IngredientParser.parse("1 chicken breast")

      assert Decimal.equal?(one, Decimal.new(1))
    end

    test "uses explicit grams for equivalents and never sums alternatives" do
      assert %{
               quantity: grams,
               unit: "g",
               name: "lamb mince",
               notes: "ground lamb",
               amount_dimension: :mass,
               measurement_kind: :equivalent,
               measurement_components: components
             } = IngredientParser.parse("1 lb / 500 g   lamb mince ((ground lamb))")

      assert Decimal.equal?(grams, Decimal.new(500))
      assert length(components) == 2

      assert %{grams: cup_grams, measurement_kind: :equivalent} =
               IngredientParser.parse("1½ cups (225g) all-purpose flour")

      assert Decimal.equal?(cup_grams, Decimal.new(225))
    end

    test "keeps additive components and the explicit total" do
      assert %{
               grams: grams,
               name: "water",
               measurement_kind: :additive,
               measurement_components: components
             } = IngredientParser.parse("4 cups + 2½ Tbsp (1000g) water")

      assert Decimal.equal?(grams, Decimal.new(1000))
      assert Enum.map(components, & &1["role"]) == ["additive", "additive", "total"]
    end

    test "parses human and ISO durations, ranges and inactive suffixes" do
      assert %{minutes: 20, note: "brine"} = Duration.parse("20 min + brine")
      assert %{minutes: 45} = Duration.parse("45 min")
      assert %{minutes: 65} = Duration.parse("1 hr 5 min")
      assert %{minutes: 90} = Duration.parse("1½ hours")
      assert %{minutes: 720} = Duration.parse("8-12 hr")
      assert %{minutes: 15} = Duration.parse("PT15M")
      assert %{minutes: 65} = Duration.parse("PT1H5M")
    end
  end

  describe "fixture regressions" do
    test "tonkatsu fills missing JSON-LD fields from the static HTML" do
      html = File.read!("test/fixtures/imports/tonkatsu.html")
      url = "https://www.joshuaweissman.com/recipes/tonkatsu"

      assert {:ok, proposal} = Importer.parse(html, url)

      assert length(proposal.ingredients) == 19
      assert proposal.prep_minutes == 20
      assert proposal.cook_minutes == 45
      assert proposal.field_sources.ingredients == :html
      assert proposal.field_sources.instructions == :html
      assert proposal.instructions =~ "Pork:"
      assert proposal.instructions =~ "Breading and Frying:"
      assert Enum.any?(proposal.ingredients, &(&1.group_name == "Nama Panko"))
    end

    test "lamb phase headings stay inline and do not become components" do
      html = File.read!("test/fixtures/imports/lamb-koftas.html")
      url = "https://www.recipetineats.com/lamb-koftas-yoghurt-dressing-2/"

      assert {:ok, proposal} = Importer.parse(html, url)

      assert proposal.components == []
      assert proposal.instructions =~ "Cooking:"
      assert proposal.instructions =~ "Serving:"
      refute Enum.any?(proposal.ingredients, &(&1.name in ["Cooking:", "Serving:"]))
      assert Enum.any?(proposal.ingredients, &(&1.name == "lamb mince"))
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

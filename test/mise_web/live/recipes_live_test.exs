defmodule MiseWeb.RecipesLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Mise.Recipes

  setup do
    on_exit(fn -> Application.delete_env(:mise, :photo_import_fixture) end)
    :ok
  end

  @import_html """
  <html><body>
    <script type="application/ld+json">
    {
      "@type": "Recipe",
      "name": "Imported Curry",
      "recipeIngredient": ["500 g chicken", "1 cup yogurt"],
      "recipeInstructions": [
        {"@type": "HowToSection", "name": "Cooking:", "itemListElement": [{"@type": "HowToStep", "text": "Simmer."}]},
        {"@type": "HowToSection", "name": "Serving:", "itemListElement": [{"@type": "HowToStep", "text": "Serve."}]}
      ],
      "recipeYield": "2 servings"
    }
    </script>
  </body></html>
  """

  @structured_import_html """
  <html>
    <head><title>Onion Soup</title></head>
    <body>
      <script type="application/ld+json">
      {
        "@type": "Recipe",
        "name": "Onion Soup",
        "recipeInstructions": [
          {"@type": "HowToStep", "text": "Simmer."}
        ],
        "recipeYield": "2 servings"
      }
      </script>
      <ul class="recipe-ingredients">
        <li>1/2 large onion</li>
      </ul>
    </body>
  </html>
  """

  @two_ingredient_import_html """
  <html>
    <head><title>Garlic Onion Soup</title></head>
    <body>
      <script type="application/ld+json">
      {
        "@type": "Recipe",
        "name": "Garlic Onion Soup",
        "recipeInstructions": [
          {"@type": "HowToStep", "text": "Simmer."}
        ],
        "recipeYield": "2 servings"
      }
      </script>
      <ul class="recipe-ingredients">
        <li>1 onion</li>
        <li>2 cloves garlic</li>
      </ul>
    </body>
  </html>
  """

  test "requires authentication", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/recipes")
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/recipes/import")
  end

  test "creates a recipe on its dedicated page", %{conn: conn} do
    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/recipes/new")

    view
    |> form(
      "#recipe-form",
      %{
        "recipe[title]" => "Weeknight Dal",
        "recipe[role]" => "entree",
        "recipe[cuisine]" => "Indian",
        "recipe[servings]" => "4",
        "recipe[raw_ingredients]" => "1 cup red lentils\n1 tsp turmeric",
        "recipe[instructions]" => "Simmer until soft."
      }
    )
    |> render_submit()

    recipe = Recipes.get_recipe_by_slug("weeknight-dal")
    assert recipe.cuisine == "Indian"
    assert length(Recipes.core_ingredients(recipe)) == 2
    assert_redirect(view, ~p"/recipes/#{recipe.id}")
  end

  test "edits an existing recipe from its detail page", %{conn: conn} do
    user = user_fixture()
    {:ok, recipe} = Recipes.create_recipe(%{title: "Old Name"}, user)
    conn = log_in(conn, user)

    {:ok, view, html} = live(conn, ~p"/recipes/#{recipe.id}")
    assert html =~ "Old Name"
    assert html =~ "0 lines"
    refute html =~ "length(@ingredients)"

    view
    |> form(
      "#recipe-form",
      %{"recipe[title]" => "New Name", "recipe[role]" => "side", "recipe[servings]" => "2"}
    )
    |> render_submit()

    assert Recipes.get_recipe(recipe.id).title == "New Name"
  end

  test "saves explicit meal tags and warns when none are selected", %{conn: conn} do
    user = user_fixture()
    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/recipes/new")

    view
    |> form("#recipe-form", %{
      "recipe[title]" => "No-tag plate",
      "recipe[role]" => "entree",
      "recipe[servings]" => "2",
      "recipe[meal_breakfast]" => "false",
      "recipe[meal_lunch]" => "false",
      "recipe[meal_dinner]" => "false",
      "recipe[meal_snacks]" => "false"
    })
    |> render_submit()

    recipe = Recipes.get_recipe_by_slug("no-tag-plate")
    refute recipe.meal_breakfast
    refute recipe.meal_lunch
    refute recipe.meal_dinner
    refute recipe.meal_snacks

    {:ok, detail, html} = live(conn, ~p"/recipes/#{recipe.id}")
    assert html =~ "not eligible for planning"
    assert html =~ "No-tag plate"
    assert detail
  end

  test "deletes a recipe from its detail page after confirmation", %{conn: conn} do
    user = user_fixture()
    {:ok, recipe} = Recipes.create_recipe(%{title: "Delete me"}, user)
    conn = log_in(conn, user)

    {:ok, view, _html} = live(conn, ~p"/recipes/#{recipe.id}")
    assert {:error, {:live_redirect, %{to: "/recipes"}}} = render_click(view, "delete")
    assert Recipes.get_recipe(recipe.id) == nil
  end

  test "previews and commits an imported recipe with its split", %{conn: conn} do
    Req.Test.stub(:recipe_import, fn conn -> Req.Test.html(conn, @import_html) end)

    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/recipes/import")
    Req.Test.allow(:recipe_import, self(), view.pid)

    html =
      view
      |> form("form[phx-submit=preview]", %{"url" => "https://example.com/curry"})
      |> render_submit()

    assert html =~ "Imported Curry"
    assert html =~ "2 ingredients"
    refute html =~ "component(s) proposed"
    assert Recipes.list_recipes() == []

    assert {:error, {:live_redirect, %{to: "/recipes"}}} =
             view
             |> form(
               "form[phx-submit=commit]",
               %{
                 "import[title]" => "Imported Curry",
                 "import[role]" => "entree",
                 "import[servings]" => "2",
                 "import[instructions]" => "Simmer."
               }
             )
             |> render_submit()

    recipe = Recipes.get_recipe_by_slug("imported-curry")
    assert recipe
    assert Recipes.components(recipe) == []
    assert length(Recipes.core_ingredients(recipe)) == 2
  end

  test "reports unsafe import URLs", %{conn: conn} do
    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/recipes/import")

    html =
      view
      |> form("form[phx-submit=preview]", %{"url" => "http://127.0.0.1:4000/secret"})
      |> render_submit()

    assert html =~ "Private and loopback hosts are not importable"
  end

  test "shows provenance and commits a corrected structured ingredient", %{conn: conn} do
    Req.Test.stub(:recipe_import, fn conn -> Req.Test.html(conn, @structured_import_html) end)

    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/recipes/import")
    Req.Test.allow(:recipe_import, self(), view.pid)

    html =
      view
      |> form("form[phx-submit=preview]", %{"url" => "https://example.com/onion-soup"})
      |> render_submit()

    assert html =~ "ingredients: HTML fallback"
    assert html =~ "ingredients read from the HTML fallback"
    assert html =~ "raw:"
    assert html =~ "1/2 large onion"
    assert html =~ "Create new ingredient"

    assert {:error, {:live_redirect, %{to: "/recipes"}}} =
             view
             |> form(
               "form[phx-submit=commit]",
               %{
                 "import[title]" => "Onion Soup",
                 "import[role]" => "entree",
                 "import[servings]" => "2",
                 "import[instructions]" => "Simmer.",
                 "import[ingredients][0][raw]" => "1/2 large onion",
                 "import[ingredients][0][name]" => "onion",
                 "import[ingredients][0][quantity]" => "0.5",
                 "import[ingredients][0][unit]" => "each",
                 "import[ingredients][0][notes]" => "large",
                 "import[ingredients][0][match_id]" => "new"
               }
             )
             |> render_submit()

    recipe = Recipes.get_recipe_by_slug("onion-soup")
    assert recipe
    assert [line] = Recipes.core_ingredients(recipe)
    assert Decimal.equal?(line.quantity, Decimal.new("0.5"))
    assert line.unit == "each"
    assert line.amount_dimension == :count
    assert line.notes == "large"
  end

  test "reads a cookbook photo into the review", %{conn: conn} do
    Application.put_env(:mise, :photo_import_fixture, %{
      "title" => "Photo Soup",
      "servings" => 4,
      "raw_ingredients" => ["200 g onion", "1 each garlic"],
      "instructions" => "Cook the onions, then add the garlic.",
      "confidence" => 0.9
    })

    conn = log_in(conn, user_fixture())
    {:ok, view, html} = live(conn, ~p"/recipes/import")

    assert html =~ "Cookbook photo"
    assert has_element?(view, "#photo-import")
    assert has_element?(view, "#photo")

    photo =
      file_input(view, "#photo-import", :photo, [
        %{name: "page.jpg", content: <<0xFF, 0xD8, 0xFF, 0xE0>>, type: "image/jpeg"}
      ])

    render_upload(photo, "page.jpg")
    html = view |> form("#photo-import", %{}) |> render_submit()

    assert html =~ "Photo Soup"
    assert html =~ "Review before saving"
    assert html =~ "200 g onion"
    assert html =~ "title: photo"

    assert Mise.Recipes.list_recipes() == []
  end

  test "reports when photo reading is not configured", %{conn: conn} do
    Application.put_env(:mise, :photo_import_fixture, {:error, :vision_unavailable})

    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/recipes/import")

    photo =
      file_input(view, "#photo-import", :photo, [
        %{name: "page.jpg", content: <<0xFF, 0xD8, 0xFF, 0xE0>>, type: "image/jpeg"}
      ])

    render_upload(photo, "page.jpg")
    html = view |> form("#photo-import", %{}) |> render_submit()

    assert html =~ "Photo reading needs a vision model"
    assert Mise.Recipes.list_recipes() == []
  end

  test "a chat-supplied URL previews on the import page", %{conn: conn} do
    conn = log_in(conn, user_fixture())

    {:ok, view, _html} =
      live(conn, ~p"/recipes/import?#{[url: "http://127.0.0.1/recipe"]}")

    html = render(view)
    assert html =~ "Private and loopback hosts are not importable"
    assert has_element?(view, ~s(input[name="url"][value="http://127.0.0.1/recipe"]))
  end

  test "reorders and removes ingredients in the import review", %{conn: conn} do
    Req.Test.stub(:recipe_import, fn conn -> Req.Test.html(conn, @two_ingredient_import_html) end)

    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/recipes/import")
    Req.Test.allow(:recipe_import, self(), view.pid)

    view
    |> form("form[phx-submit=preview]", %{"url" => "https://example.com/garlic-onion-soup"})
    |> render_submit()

    assert has_element?(view, ~s(input[name="import[ingredients][0][name]"][value="onion"]))
    assert has_element?(view, ~s(input[name="import[ingredients][1][name]"][value="garlic"]))

    # The same handle drives native drag on desktop and pointer drag on touch.
    assert has_element?(view, "#ingredient-rows[phx-hook='IngredientReorder']")
    assert has_element?(view, "button[data-drag-handle][draggable='true']")

    view
    |> render_hook("reorder_ingredient", %{"from" => 0, "to" => 1})

    assert has_element?(view, ~s(input[name="import[ingredients][0][name]"][value="garlic"]))
    assert has_element?(view, ~s(input[name="import[ingredients][1][name]"][value="onion"]))

    view
    |> element(~s(button[phx-click="remove_ingredient"][phx-value-index="1"]))
    |> render_click()

    assert has_element?(view, ~s(input[name="import[ingredients][0][name]"][value="garlic"]))
    refute has_element?(view, ~s(input[name="import[ingredients][1][name]"]))

    assert {:error, {:live_redirect, %{to: "/recipes"}}} =
             view
             |> form("form[phx-submit=commit]", %{})
             |> render_submit()

    recipe = Recipes.get_recipe_by_slug("garlic-onion-soup")
    assert recipe
    assert [line] = Recipes.core_ingredients(recipe)
    assert line.ingredient.canonical_name == "garlic"
  end
end

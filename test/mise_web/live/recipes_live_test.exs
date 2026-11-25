defmodule MiseWeb.RecipesLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Mise.Recipes

  @import_html """
  <html><body>
    <script type="application/ld+json">
    {
      "@type": "Recipe",
      "name": "Imported Curry",
      "recipeIngredient": ["500 g chicken", "1 cup yogurt"],
      "recipeInstructions": [
        {"@type": "HowToSection", "name": "Curry", "itemListElement": [{"@type": "HowToStep", "text": "Simmer."}]},
        {"@type": "HowToSection", "name": "Rice", "itemListElement": [{"@type": "HowToStep", "text": "Steam."}]}
      ],
      "recipeYield": "2 servings"
    }
    </script>
  </body></html>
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
    assert html =~ "Imported Curry"
    assert html =~ "component(s) proposed"
    assert Recipes.list_recipes() == []

    assert {:error, {:live_redirect, %{to: "/recipes"}}} =
             view
             |> form(
               "form[phx-submit=commit]",
               %{
                 "import[title]" => "Imported Curry",
                 "import[role]" => "entree",
                 "import[servings]" => "2",
                 "import[raw_ingredients]" => "500 g chicken\n1 cup yogurt",
                 "import[instructions]" => "Simmer.",
                 "import[include_components]" => "true"
               }
             )
             |> render_submit()

    recipe = Recipes.get_recipe_by_slug("imported-curry")
    assert recipe
    assert length(Recipes.components(recipe)) == 2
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
end

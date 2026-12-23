defmodule MiseWeb.PublicRecipesTest do
  use MiseWeb.ConnCase, async: false

  import Mise.AccountsFixtures
  import Phoenix.LiveViewTest

  alias Mise.Recipes

  setup %{conn: conn} do
    user = user_fixture()

    {:ok, public} =
      Recipes.create_recipe(
        %{
          title: "Masala Dosa",
          cuisine: "Indian",
          role: "entree",
          servings: 4,
          raw_ingredients: "2 cups rice\n1 tsp salt",
          instructions: "Soak the rice.\n\nFerment overnight.",
          public: true
        },
        user
      )

    {:ok, private} =
      Recipes.create_recipe(%{title: "Secret Dinner", raw_ingredients: "1 onion"}, user)

    %{conn: conn, user: user, public: public, private: private}
  end

  test "serves a public recipe page with schema.org JSON-LD", %{
    conn: conn,
    public: recipe
  } do
    conn = get(conn, ~p"/r/#{recipe.slug}")

    html = html_response(conn, 200)
    assert html =~ "Masala Dosa"
    assert html =~ "application/ld+json"
    assert html =~ "https://schema.org"
    assert html =~ "2 cups rice"
    assert html =~ "Soak the rice."
    assert html =~ "Browse recipes"
    assert html =~ "a household kitchen notebook"
    refute html =~ "Shopping list"
  end

  test "every recipe has a public URL, even when unlisted", %{
    conn: conn,
    private: recipe
  } do
    conn = get(conn, ~p"/r/#{recipe.slug}")
    assert html_response(conn, 200) =~ "Secret Dinner"
  end

  test "public recipe page is the cook interface with session-only controls", %{
    conn: conn,
    public: recipe,
    user: user
  } do
    {:ok, view, html} = live(conn, ~p"/r/#{recipe.slug}")

    refute html =~ "Cook mode"
    assert html =~ "Browse recipes"
    assert html =~ "application/ld+json"
    refute html =~ "Edit recipe"
    refute html =~ "Open in app"

    assert has_element?(
             view,
             ~s(button[phx-hook="CopyLink"][data-copy-url="#{MiseWeb.Endpoint.url()}/r/#{recipe.slug}"])
           )

    {:ok, signed_in_view, _html} = live(log_in(conn, user), ~p"/r/#{recipe.slug}")

    assert has_element?(
             signed_in_view,
             ~s(a[href="/recipes/#{recipe.id}"])
           )

    refute has_element?(
             signed_in_view,
             ~s(a[href="/recipes/#{recipe.id}/cook"])
           )

    refute has_element?(view, "#cook-rating")
    refute has_element?(signed_in_view, "#cook-rating")

    assert render_click(signed_in_view, "save_rating", %{"rating" => %{"rating" => "5"}}) =~
             "Sign in to rate recipes."

    assert Recipes.get_recipe_rating(recipe.id, user.id) == nil

    assert has_element?(
             view,
             ~s(button[phx-click="toggle_step"][phx-value-section="0"][phx-value-step="0"]),
             "Soak the rice."
           )

    checked = render_click(view, "toggle_step", %{"section" => "0", "step" => "0"})
    assert checked =~ "1 of 2 steps done"
    assert checked =~ "line-through"

    timer_html = render_click(view, "toggle_timer")
    assert timer_html =~ ~s(id="custom-timer-form")
  end

  test "unknown slugs are 404", %{conn: conn} do
    conn = get(conn, "/r/does-not-exist")
    assert response(conn, 404)
  end

  test "browse lists only public recipes and filters by query", %{
    conn: conn
  } do
    conn = get(conn, ~p"/browse")
    html = html_response(conn, 200)

    assert html =~ "Masala Dosa"
    refute html =~ "Secret Dinner"

    conn = get(conn, ~p"/browse" <> "?q=dosa")
    assert html_response(conn, 200) =~ "Masala Dosa"

    conn = get(conn, ~p"/browse" <> "?role=dessert")
    refute html_response(conn, 200) =~ "Masala Dosa"
  end

  test "the public surface is read-only", %{conn: conn, public: recipe} do
    conn = post(conn, ~p"/r/#{recipe.slug}", %{title: "Hacked"})
    assert response(conn, 404)
    assert Recipes.get_recipe_by_slug(recipe.slug).title == "Masala Dosa"
  end

  test "pairings stay out of the public JSON-LD", %{conn: conn, user: user, public: parent} do
    {:ok, rice} = Recipes.create_recipe(%{title: "Steamed Basmati", role: "side"}, user)

    Recipes.add_link(parent, %{to_type: :recipe, to_id: rice.id, link_type: :pairing})

    html =
      conn
      |> get(~p"/r/#{parent.slug}")
      |> html_response(200)

    assert html =~ "Serve with"
    assert html =~ "Steamed Basmati"
    assert html =~ ~s(href="/r/steamed-basmati")

    json_ld = json_ld_from_html(html)

    assert "Steamed Basmati" not in json_ld["recipeIngredient"]
    assert json_ld["@type"] == "Recipe"
    assert json_ld["name"] == "Masala Dosa"
  end

  defp json_ld_from_html(html) do
    [_, json] = Regex.run(~r/<script type="application\/ld\+json">(.*?)<\/script>/s, html)
    Jason.decode!(json)
  end
end

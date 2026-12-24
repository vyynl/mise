defmodule MiseWeb.MobileLayoutTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  describe "mobile viewport and app chrome" do
    test "root layout opts into safe areas and resizing with the keyboard", %{conn: conn} do
      html = conn |> get(~p"/login") |> html_response(200)

      assert html =~ ~s(name="viewport")
      assert html =~ "viewport-fit=cover"
      refute html =~ "interactive-widget=resizes-content"
    end

    test "standalone 404 keeps the mobile viewport settings", %{conn: conn} do
      html = conn |> get(~p"/r/missing-recipe") |> html_response(404)

      assert html =~ "viewport-fit=cover"
    end

    test "app shell reserves bottom-nav space and keeps the theme toggle compact", %{conn: conn} do
      conn = log_in(conn, user_fixture())
      html = conn |> get(~p"/recipes") |> html_response(200)
      doc = Floki.parse_document!(html)

      main = doc |> Floki.find("main#main-content") |> Floki.attribute("class") |> List.first()
      assert main =~ "app-main"
      refute main =~ "py-6"

      nav = doc |> Floki.find("nav.bottom-nav")
      assert length(nav) == 1
      bottom_links = doc |> Floki.find("nav.bottom-nav a")
      assert length(bottom_links) == 4
      assert Enum.all?(bottom_links, fn link -> Floki.attribute(link, "phx-click") == [] end)

      theme_toggle =
        doc
        |> Floki.find("details.dropdown .theme-toggle")
        |> Floki.attribute("class")
        |> List.first()

      refute theme_toggle =~ "w-full"

      panel_class =
        doc
        |> Floki.find("#more-drawer-panel")
        |> Floki.attribute("class")
        |> List.first()

      assert panel_class =~ "pointer-events-none"
      assert panel_class =~ "peer-checked:pointer-events-auto"
    end
  end

  describe "recipe catalog mobile filters" do
    test "filters stack cleanly instead of squeezing the search field", %{conn: conn} do
      conn = log_in(conn, user_fixture())
      html = conn |> get(~p"/recipes") |> html_response(200)
      doc = Floki.parse_document!(html)

      form = doc |> Floki.find("form#recipe-filters")
      assert length(form) == 1
      form_class = form |> Floki.attribute("class") |> List.first()
      assert form_class =~ "flex"
      assert form_class =~ "flex-wrap"

      assert html =~ "grow basis-48"
      assert html =~ "grow basis-32 sm:grow-0 sm:basis-auto"

      role_class =
        doc
        |> Floki.find("#recipe-role-filter")
        |> Floki.attribute("class")
        |> List.first()

      assert role_class =~ "w-full"
      assert role_class =~ "sm:w-auto"

      meal_class =
        doc
        |> Floki.find("#recipe-meal-filter")
        |> Floki.attribute("class")
        |> List.first()

      assert meal_class =~ "w-full"
      assert meal_class =~ "sm:w-auto"

      assert doc |> Floki.find("#recipe-query") |> length() == 1
      assert doc |> Floki.find("#recipe-view-toggle") |> length() == 1
    end
  end

  describe "recipe editor mobile ingredient rows" do
    test "ingredient rows use the responsive grid and keep controls inside the card", %{
      conn: conn
    } do
      conn = log_in(conn, user_fixture())
      {:ok, view, _html} = live(conn, ~p"/recipes/new")

      view
      |> element(~s(#recipe-section-0 button[phx-click="add_ingredient"]))
      |> render_click()

      html = render(view)
      doc = Floki.parse_document!(html)

      row_class =
        doc
        |> Floki.find("#recipe-section-0 [data-ingredient-row]")
        |> Floki.attribute("class")
        |> List.first()

      assert row_class =~ "grid"
      assert row_class =~ "sm:grid-cols-[auto_4rem_6rem_minmax(0,1fr)_minmax(0,1fr)_auto]"

      name_field =
        doc
        |> Floki.find(~s(#recipe-section-0-ingredient-0-name))

      assert length(name_field) == 1
      assert html =~ ~s(id="recipe-section-0-ingredient-0-match")
    end
  end
end

defmodule MiseWeb.IngredientsLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Mise.Ingredients
  alias Mise.Ingredients.Ingredient
  alias Mise.Recipes

  test "requires authentication", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/ingredients")
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/ingredients/scan")
  end

  test "renders the pantry route with the Pantry nav label and icon", %{conn: conn} do
    conn = log_in(conn, user_fixture())
    {:ok, view, html} = live(conn, ~p"/pantry")

    assert html =~ "Pantry"
    assert has_element?(view, ~s(a[href="/pantry"]))
    assert has_element?(view, ~s(a[href="/pantry"] .hero-archive-box))
  end

  test "creates an ingredient with a purchase unit", %{conn: conn} do
    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/ingredients")

    html =
      view
      |> form(
        "form[phx-submit=create]",
        %{
          "ingredient[canonical_name]" => "Red Onion",
          "ingredient[category]" => "produce",
          "ingredient[default_unit]" => "each",
          "ingredient[is_perishable]" => "true"
        }
      )
      |> render_submit()

    assert html =~ "Red Onion"
    assert html =~ "flash-progress"
    assert html =~ ~s(data-flash-auto-hide="true")

    ingredient = Ingredients.get_by_name("red onion")
    assert ingredient.default_unit == "each"
    assert ingredient.default_grams_per_unit == nil
    assert ingredient.is_perishable
    assert ingredient.waste_tracked
    assert ingredient.source == :manual
  end

  test "shows count packaging for countable units and persists it", %{conn: conn} do
    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/ingredients")

    refute render(view) =~ "Count units per package"

    html =
      view
      |> element("input[name='ingredient[default_unit]']")
      |> render_change(%{"ingredient" => %{"default_unit" => "carton"}})

    assert html =~ "Count units per package"

    html =
      view
      |> element("input[name='ingredient[default_unit]']")
      |> render_change(%{"ingredient" => %{"default_unit" => "g"}})

    refute html =~ "Count units per package"

    view
    |> element("input[name='ingredient[default_unit]']")
    |> render_change(%{"ingredient" => %{"default_unit" => "carton"}})

    view
    |> form("form[phx-submit=create]", %{
      "ingredient[canonical_name]" => "Carton Eggs",
      "ingredient[category]" => "cold",
      "ingredient[default_unit]" => "carton",
      "ingredient[count_per_purchase_unit]" => "12",
      "ingredient[is_perishable]" => "true"
    })
    |> render_submit()

    ingredient = Ingredients.get_by_name("Carton Eggs")
    assert Decimal.equal?(ingredient.count_per_purchase_unit, Decimal.new(12))
  end

  test "editing a count ingredient shows and can clear the package count", %{conn: conn} do
    conn = log_in(conn, user_fixture())

    {:ok, ingredient} =
      Ingredients.create_ingredient(%{
        canonical_name: "Dozen Eggs",
        category: :cold,
        default_unit: "carton",
        count_per_purchase_unit: Decimal.new(12)
      })

    {:ok, view, _html} = live(conn, ~p"/ingredients")
    view |> render_click("edit", %{"id" => ingredient.id})

    html = render(view)
    assert html =~ "Count units per package"
    assert html =~ ~s(name="ingredient[count_per_purchase_unit]" value="12")

    render_submit(view, "update", %{
      "ingredient" => %{
        "canonical_name" => "Dozen Eggs",
        "category" => "cold",
        "default_unit" => "carton",
        "count_per_purchase_unit" => ""
      }
    })

    assert Ingredients.get_ingredient!(ingredient.id).count_per_purchase_unit == nil
  end

  test "perishable controls whether leftovers count as waste", %{conn: conn} do
    conn = log_in(conn, user_fixture())

    {:ok, ingredient} =
      Ingredients.create_ingredient(%{
        canonical_name: "Garlic",
        category: :produce,
        default_unit: "clove"
      })

    {:ok, view, _html} = live(conn, ~p"/ingredients")

    view |> render_click("edit", %{"id" => ingredient.id})

    render_submit(view, "update", %{
      "ingredient" => %{
        "canonical_name" => "Garlic",
        "category" => "produce",
        "default_unit" => "clove",
        "is_perishable" => "false"
      }
    })

    updated = Ingredients.get_ingredient(ingredient.id)
    refute updated.is_perishable
    refute updated.waste_tracked
  end

  test "toggles perishable from the table and syncs waste tracking", %{conn: conn} do
    conn = log_in(conn, user_fixture())

    {:ok, ingredient} =
      Ingredients.create_ingredient(%{canonical_name: "Table Toggle", category: :produce})

    {:ok, view, _html} = live(conn, ~p"/ingredients")

    table = view |> element("table") |> render()
    assert table =~ "Servings / container"
    assert table =~ "Purchase weight"
    assert table =~ "Perishable"
    refute table =~ "Pantry"
    assert table =~ "Preview"

    assert ingredient.is_perishable
    assert ingredient.waste_tracked

    view |> render_click("toggle_perishable", %{"id" => ingredient.id})
    updated = Ingredients.get_ingredient!(ingredient.id)
    refute updated.is_perishable
    refute updated.waste_tracked

    view |> render_click("toggle_perishable", %{"id" => ingredient.id})
    updated = Ingredients.get_ingredient!(ingredient.id)
    assert updated.is_perishable
    assert updated.waste_tracked
  end

  test "filters by category from the table header", %{conn: conn} do
    conn = log_in(conn, user_fixture())

    {:ok, _onion} =
      Ingredients.create_ingredient(%{canonical_name: "Table Onion", category: :produce})

    {:ok, _rice} =
      Ingredients.create_ingredient(%{canonical_name: "Table Rice", category: :dry_goods})

    {:ok, view, _html} = live(conn, ~p"/ingredients")

    html =
      view
      |> element("select[name='filter[category]']")
      |> render_change(%{"filter" => %{"category" => "dry_goods"}})

    assert html =~ "Table Rice"
    refute html =~ "Table Onion"
    assert html =~ "category: dry goods"

    html = view |> render_click("clear_filters", %{})
    assert html =~ "Table Onion"
    assert html =~ "Table Rice"
  end

  test "reads per-serving nutrition and stores it per 100 g", %{conn: conn} do
    conn = log_in(conn, user_fixture(%{show_nutrition: true}))

    {:ok, ingredient} =
      Ingredients.create_ingredient(%{
        canonical_name: "Serving Crackers",
        category: :snacks,
        kcal: 200,
        protein_g: 10,
        saturated_fat_g: 4,
        serving_size_g: 50,
        servings_per_container: 8
      })

    {:ok, view, _html} = live(conn, ~p"/ingredients")
    view |> render_click("edit", %{"id" => ingredient.id})

    html = render(view)
    assert html =~ "Serving Crackers Nutrition Facts"
    assert html =~ "Nutrition Facts"
    assert :binary.match(html, "Ingredient details") < :binary.match(html, "Amount per serving")
    assert html =~ ~s(name="ingredient[serving_size_g]" value="50")
    assert html =~ ~s(name="ingredient[kcal_per_serving]" value="100")
    assert html =~ ~s(name="ingredient[saturated_fat_g_per_serving]" value="2")
    assert html =~ ~s(name="ingredient[servings_per_container]" value="8")

    render_submit(view, "update", %{
      "ingredient" => %{
        "canonical_name" => "Serving Crackers",
        "category" => "snacks",
        "is_perishable" => "true",
        "serving_size_g" => "50",
        "serving_units" => "2",
        "servings_per_container" => "8",
        "kcal_per_serving" => "100",
        "protein_g_per_serving" => "5",
        "saturated_fat_g_per_serving" => "3"
      }
    })

    updated = Ingredients.get_ingredient!(ingredient.id)
    assert Decimal.equal?(updated.serving_size_g, Decimal.new(50))
    assert Decimal.equal?(updated.serving_units, Decimal.new(2))
    assert Decimal.equal?(updated.servings_per_container, Decimal.new(8))
    assert Decimal.equal?(updated.kcal, Decimal.new(200))
    assert Decimal.equal?(updated.protein_g, Decimal.new(10))
    assert Decimal.equal?(updated.saturated_fat_g, Decimal.new(6))
    assert updated.default_unit == "container"
    assert Decimal.equal?(updated.default_grams_per_unit, Decimal.new(400))
  end

  test "derives container weight from servings per container", %{conn: conn} do
    conn = log_in(conn, user_fixture(%{show_nutrition: true}))

    {:ok, view, _html} = live(conn, ~p"/ingredients")

    render_submit(view, "create", %{
      "ingredient" => %{
        "canonical_name" => "Yogurt Tub",
        "category" => "cold",
        "default_unit" => "container",
        "serving_size_g" => "55",
        "servings_per_container" => "8",
        "kcal_per_serving" => "60"
      }
    })

    ingredient = Ingredients.get_by_name("Yogurt Tub")
    assert ingredient.default_unit == "container"
    assert Decimal.equal?(ingredient.default_grams_per_unit, Decimal.new(440))
  end

  test "leaves a count-style serving without grams", %{conn: conn} do
    conn = log_in(conn, user_fixture(%{show_nutrition: true}))

    {:ok, view, _html} = live(conn, ~p"/ingredients")

    render_submit(view, "create", %{
      "ingredient" => %{
        "canonical_name" => "Count Style",
        "category" => "produce",
        "default_unit" => "each",
        "serving_units" => "2",
        "serving_size_g" => ""
      }
    })

    ingredient = Ingredients.get_by_name("Count Style")
    assert ingredient.serving_size_g == nil
    assert Decimal.equal?(ingredient.serving_units, Decimal.new(2))
    assert Ingredient.planner_macros(ingredient) == :unknown
  end

  test "details come before the label and spice labels are hidden by default", %{conn: conn} do
    conn = log_in(conn, user_fixture(%{show_nutrition: true}))

    {:ok, spice} =
      Ingredients.create_ingredient(%{canonical_name: "Cumin", category: :spices})

    {:ok, view, _html} = live(conn, ~p"/ingredients")
    view |> render_click("edit", %{"id" => spice.id})

    html = render(view)
    assert html =~ "Edit Cumin"
    assert html =~ "Ingredient details"
    assert html =~ "Herbs and spices are zeroed for planner math"
    assert html =~ "Show nutrition fields"
    refute html =~ "Amount per serving"

    # Toggle the label open for a spice.
    html = view |> render_click("toggle_spice_nutrition", %{})
    assert html =~ "Cumin Nutrition Facts"
    assert html =~ "Nutrition Facts"
    assert html =~ "Hide nutrition fields"

    # Changing away from spices shows the label without a toggle.
    html =
      view
      |> element("select[name='ingredient[category]']")
      |> render_change(%{"ingredient" => %{"category" => "produce"}})

    assert html =~ "Cumin Nutrition Facts"
    refute html =~ "Herbs and spices are zeroed for planner math"

    # Changing back hides it again.
    html =
      view
      |> element("select[name='ingredient[category]']")
      |> render_change(%{"ingredient" => %{"category" => "spices"}})

    assert html =~ "Herbs and spices are zeroed for planner math"
    refute html =~ "Cumin Nutrition Facts"
    refute html =~ "Amount per serving"
  end

  test "shows validation errors without crashing", %{conn: conn} do
    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/ingredients")

    html =
      view
      |> form(
        "form[phx-submit=create]",
        %{"ingredient[canonical_name]" => "", "ingredient[category]" => "misc"}
      )
      |> render_submit()

    assert html =~ "canonical_name"
    assert Ingredients.list_ingredients() == []
  end

  test "filters by search and category", %{conn: conn} do
    conn = log_in(conn, user_fixture())

    {:ok, _onion} = Ingredients.create_ingredient(%{canonical_name: "Onion", category: :produce})

    {:ok, _rice} =
      Ingredients.create_ingredient(%{canonical_name: "Basmati Rice", category: :dry_goods})

    {:ok, view, html} = live(conn, ~p"/ingredients")
    assert html =~ "Onion"
    assert html =~ "Basmati Rice"

    html =
      view
      |> form("form[phx-change=search]", %{"query" => "onion"})
      |> render_change()

    assert html =~ "Onion"
    refute html =~ "Basmati Rice"
  end

  test "filters the table by purchase unit and clears the filter", %{conn: conn} do
    conn = log_in(conn, user_fixture())

    {:ok, _unit} =
      Ingredients.create_ingredient(%{
        canonical_name: "Unit Onion",
        category: :produce,
        default_unit: "each",
        default_grams_per_unit: 150
      })

    {:ok, _missing} =
      Ingredients.create_ingredient(%{canonical_name: "Missing Unit", category: :misc})

    {:ok, view, _html} = live(conn, ~p"/ingredients")

    html =
      view
      |> element("select[name='filter[unit]']")
      |> render_change(%{"filter" => %{"unit" => "missing"}})

    assert html =~ "Missing Unit"
    refute html =~ "Unit Onion"
    assert html =~ "unit: missing"

    html = view |> render_click("clear_filters", %{})

    assert html =~ "Unit Onion"
    assert html =~ "Missing Unit"
  end

  test "review pending filters to stubs and opens the first editor", %{conn: conn} do
    conn = log_in(conn, user_fixture())
    {:ok, stub} = Ingredients.find_or_create_stub("Review Cabbage")

    {:ok, _manual} =
      Ingredients.create_ingredient(%{canonical_name: "Manual Rice", category: :dry_goods})

    {:ok, view, html} = live(conn, ~p"/ingredients")
    assert html =~ "needs review"

    view |> render_click("review_pending", %{})
    html = render(view)

    assert html =~ "Review Cabbage"
    refute html =~ "Manual Rice"
    assert html =~ "Scan barcode"
    assert html =~ "ingredient-editor-open"
    assert html =~ "source: needs review"
    assert Ingredients.get_ingredient!(stub.id).source == :generic_pending_review
  end

  test "reviews a generic stub and promotes it", %{conn: conn} do
    conn = log_in(conn, user_fixture())
    {:ok, stub} = Ingredients.find_or_create_stub("Cabbage")

    {:ok, view, html} = live(conn, ~p"/ingredients")
    assert html =~ "needs review"

    view |> render_click("edit", %{"id" => stub.id})

    html =
      view
      |> form(
        "form[phx-submit=update]",
        %{
          "ingredient[canonical_name]" => "Cabbage",
          "ingredient[category]" => "produce",
          "ingredient[default_unit]" => "head"
        }
      )
      |> render_submit()

    assert html =~ "Updated Cabbage"
    assert Ingredients.get_ingredient!(stub.id).source == :manual
  end

  test "does not render nutrition values in the catalog table", %{conn: conn} do
    conn = log_in(conn, user_fixture(%{show_nutrition: true}))
    {:ok, _spice} = Ingredients.create_ingredient(%{canonical_name: "Cumin", category: :spices})

    {:ok, view, _html} = live(conn, ~p"/ingredients")

    table = view |> element("table") |> render()
    refute table =~ "Nutrition"
    refute table =~ "kcal"
  end

  test "does not render nutrition values for users who have not opted in", %{conn: conn} do
    conn = log_in(conn, user_fixture())

    {:ok, _rice} =
      Ingredients.create_ingredient(%{canonical_name: "Rice", category: :dry_goods, kcal: 130})

    {:ok, view, _html} = live(conn, ~p"/ingredients")

    table = view |> element("table") |> render()
    refute table =~ "130 kcal"
    refute table =~ "nutrition hidden"
  end

  test "merges an ingredient from the actions menu", %{conn: conn} do
    user = user_fixture()
    conn = log_in(conn, user)

    {:ok, source} =
      Ingredients.create_ingredient(%{canonical_name: "Merge Source", category: :produce})

    {:ok, target} =
      Ingredients.create_ingredient(%{canonical_name: "Merge Target", category: :produce})

    {:ok, recipe} =
      Recipes.create_recipe(%{title: "Merge Soup", raw_ingredients: "1 Merge Source"}, user)

    {:ok, view, _html} = live(conn, ~p"/ingredients")
    view |> render_click("open_merge", %{"id" => source.id})

    html =
      view
      |> form("form[phx-submit=merge]", %{
        "merge[source_id]" => source.id,
        "merge[target_id]" => target.id
      })
      |> render_submit()

    assert html =~ "Merged into Merge Target"
    assert Ingredients.get_ingredient(source.id) == nil
    assert "Merge Source" in Ingredients.get_ingredient!(target.id).aliases
    assert [line] = Recipes.core_ingredients(recipe)
    assert line.ingredient_id == target.id
  end

  test "deletes an ingredient from the actions menu", %{conn: conn} do
    conn = log_in(conn, user_fixture())

    {:ok, ingredient} =
      Ingredients.create_ingredient(%{canonical_name: "Delete Me", category: :misc})

    {:ok, view, _html} = live(conn, ~p"/ingredients")

    html = view |> render_click("delete", %{"id" => ingredient.id})

    assert html =~ "Deleted Delete Me"
    assert Ingredients.get_ingredient(ingredient.id) == nil
  end

  test "multiselects ingredients and deletes them together", %{conn: conn} do
    conn = log_in(conn, user_fixture())

    {:ok, first} =
      Ingredients.create_ingredient(%{canonical_name: "Bulk Delete One", category: :misc})

    {:ok, second} =
      Ingredients.create_ingredient(%{canonical_name: "Bulk Delete Two", category: :misc})

    {:ok, kept} =
      Ingredients.create_ingredient(%{canonical_name: "Keep Me", category: :misc})

    {:ok, view, html} = live(conn, ~p"/ingredients")
    assert html =~ ~s(aria-label="Select Bulk Delete One")
    assert html =~ ~s(aria-label="Select all shown ingredients")
    refute has_element?(view, "#pantry-selection-bar")

    view |> render_click("toggle_select", %{"id" => first.id})
    html = view |> render_click("toggle_select", %{"id" => second.id})
    assert html =~ "2 selected"
    assert has_element?(view, "#pantry-selection-bar")

    html = view |> render_click("delete_selected", %{})
    assert html =~ "Deleted 2 ingredients."
    refute html =~ "Bulk Delete One"
    refute html =~ "Bulk Delete Two"
    assert html =~ "Keep Me"
    refute has_element?(view, "#pantry-selection-bar")
    assert Ingredients.get_ingredient(first.id) == nil
    assert Ingredients.get_ingredient(second.id) == nil
    assert Ingredients.get_ingredient(kept.id) != nil
  end

  test "select all toggles the shown rows only", %{conn: conn} do
    conn = log_in(conn, user_fixture())

    {:ok, _produce} =
      Ingredients.create_ingredient(%{canonical_name: "Select Onion", category: :produce})

    {:ok, _dry} =
      Ingredients.create_ingredient(%{canonical_name: "Select Rice", category: :dry_goods})

    {:ok, view, _html} = live(conn, ~p"/ingredients")

    view
    |> element("select[name='filter[category]']")
    |> render_change(%{"filter" => %{"category" => "dry_goods"}})

    html = view |> render_click("toggle_select_all", %{})
    assert html =~ "1 selected"

    view |> render_click("toggle_select_all", %{})
    refute has_element?(view, "#pantry-selection-bar")
  end

  test "queues selected ingredients through the review editor", %{conn: conn} do
    conn = log_in(conn, user_fixture())

    {:ok, first} =
      Ingredients.create_ingredient(%{
        canonical_name: "Queue One",
        category: :produce,
        default_unit: "each"
      })

    {:ok, second} =
      Ingredients.create_ingredient(%{
        canonical_name: "Queue Two",
        category: :misc,
        default_unit: "each"
      })

    {:ok, view, _html} = live(conn, ~p"/ingredients")

    view |> render_click("toggle_select", %{"id" => first.id})
    view |> render_click("toggle_select", %{"id" => second.id})
    html = view |> render_click("review_selected", %{})

    assert html =~ "Review queue"
    assert html =~ "1 of 2"
    assert html =~ "Save changes"
    refute has_element?(view, "button[phx-click=skip_queue]")
    assert html =~ "Queue One"
    assert has_element?(view, ~s(input[name="ingredient[canonical_name]"][value="Queue One"]))

    html =
      view
      |> form(
        "form[phx-submit=update]",
        %{
          "ingredient[canonical_name]" => "Queue One Updated",
          "ingredient[category]" => "produce",
          "ingredient[default_unit]" => "head"
        }
      )
      |> render_submit()

    assert html =~ "2 of 2"
    assert html =~ "Save changes"
    assert has_element?(view, ~s(input[name="ingredient[canonical_name]"][value="Queue Two"]))
    assert Ingredients.get_ingredient!(first.id).canonical_name == "Queue One Updated"

    html =
      view
      |> form(
        "form[phx-submit=update]",
        %{
          "ingredient[canonical_name]" => "Queue Two Updated",
          "ingredient[category]" => "misc",
          "ingredient[default_unit]" => "each"
        }
      )
      |> render_submit()

    assert html =~ "Review queue complete."
    refute has_element?(view, "#ingredient-review-queue-progress")
    assert Ingredients.get_ingredient!(second.id).canonical_name == "Queue Two Updated"

    # Closing the dialog leaves the queue (simulated server close event).
    {:ok, _stub} = Ingredients.find_or_create_stub("Close Queue Pending")
    view |> render_click("review_pending", %{})
    assert has_element?(view, "#ingredient-review-queue-progress")
    _html = view |> render_click("review_queue_closed", %{"id" => "ingredient-editor"})
    refute has_element?(view, "#ingredient-review-queue-progress")
  end

  test "offers camera scanning with manual entry as the fallback", %{conn: conn} do
    conn = log_in(conn, user_fixture())
    {:ok, view, html} = live(conn, ~p"/ingredients/scan")

    assert html =~ "BarcodeDetector"
    assert has_element?(view, "#barcode-entry[phx-hook='BarcodeScanner']")
    assert has_element?(view, "button[data-barcode-scan]")
    assert has_element?(view, "video[data-barcode-video][hidden]")

    html = view |> render_hook("barcode_scanned", %{"barcode" => "1234567890123"})
    assert html =~ "No match found"
    assert has_element?(view, ~s(input[name="barcode"][value="1234567890123"]))
  end

  test "barcode fallback leads to manual entry and saves the confirmed record", %{conn: conn} do
    # Entering per-100g values requires nutrition display to be on.
    conn = log_in(conn, user_fixture(%{show_nutrition: true}))
    {:ok, view, _html} = live(conn, ~p"/ingredients/scan")

    html =
      view
      |> form("form[phx-submit=lookup]", %{"barcode" => "1234567890123"})
      |> render_submit()

    assert html =~ "No match found"
    assert html =~ "Manual entry"

    assert {:error, {:live_redirect, %{to: "/ingredients"}}} =
             view
             |> form(
               "form[phx-submit=save]",
               %{
                 "ingredient[canonical_name]" => "Mystery Oat Milk",
                 "ingredient[category]" => "drinks",
                 "ingredient[default_unit]" => "carton",
                 "ingredient[serving_size_g]" => "100",
                 "ingredient[kcal_per_serving]" => "45"
               }
             )
             |> render_submit()

    ingredient = Ingredients.get_by_barcode("1234567890123")
    assert ingredient.canonical_name == "Mystery Oat Milk"
    assert ingredient.source == :manual
    assert ingredient.barcode == "1234567890123"
  end

  test "rejects malformed barcodes before lookup", %{conn: conn} do
    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/ingredients/scan")

    html =
      view
      |> form("form[phx-submit=lookup]", %{"barcode" => "123"})
      |> render_submit()

    assert html =~ "Barcodes are 8-14 digits"
  end
end

defmodule MiseWeb.RecipesLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Mise.{Recipes, ShoppingList, Week, WeekPlans}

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

  @multi_import_html """
  <html><body>
    <script type="application/ld+json">
    [
      {
        "@type": "Recipe",
        "name": "First Soup",
        "recipeIngredient": ["1 onion"],
        "recipeInstructions": [{"@type": "HowToStep", "text": "Simmer."}],
        "recipeYield": "2 servings"
      },
      {
        "@type": "Recipe",
        "name": "Second Soup",
        "recipeIngredient": ["2 carrots", "1 tsp salt"],
        "recipeInstructions": [{"@type": "HowToStep", "text": "Roast."}],
        "recipeYield": "2 servings"
      }
    ]
    </script>
  </body></html>
  """

  test "public recipes lists only published recipes; import still requires authentication", %{
    conn: conn
  } do
    user = user_fixture()

    {:ok, public} =
      Recipes.create_recipe(
        %{title: "Public Dosa", public: true, meal_lunch: true, raw_ingredients: "2 cups rice"},
        user
      )

    {:ok, _private} = Recipes.create_recipe(%{title: "Private Dinner"}, user)

    {:ok, view, _html} = live(conn, ~p"/recipes")
    html = render_async(view)

    assert html =~ "Published recipes"
    assert html =~ public.title
    refute html =~ "Private Dinner"
    refute html =~ "New recipe"
    assert has_element?(view, ~s(a[aria-label="Open #{public.title}"]))
    assert has_element?(view, ~s(button[phx-click="filter_meal"][phx-value-meal="lunch"]))

    view
    |> element(~s(button[phx-click="filter_meal"][phx-value-meal="lunch"]))
    |> render_click()

    assert render_async(view) =~ public.title

    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/recipes/import")
  end

  test "recipe list has whole-row links, clickable tag filters, and a layout toggle", %{
    conn: conn
  } do
    user = user_fixture()

    {:ok, lunch} =
      Recipes.create_recipe(
        %{
          title: "Indian Lunch",
          role: :entree,
          cuisine: "Indian",
          public: true,
          meal_lunch: true,
          raw_ingredients: "1 onion"
        },
        user
      )

    {:ok, dessert} =
      Recipes.create_recipe(
        %{title: "Chocolate Cake", role: :dessert, cuisine: "French", meal_snacks: true},
        user
      )

    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/recipes")
    html = render_async(view)

    assert html =~ lunch.title
    assert html =~ dessert.title
    assert html =~ "Indian"
    assert has_element?(view, ~s(a[aria-label="Open #{lunch.title}"]))
    refute has_element?(view, ~s(a.btn[href="/recipes/#{lunch.id}"]))
    assert has_element?(view, ~s(a[href="/r/#{lunch.slug}"][target="_blank"]))
    assert has_element?(view, ~s(a[href="/r/#{dessert.slug}"][target="_blank"]))

    view
    |> element(~s(button[phx-click="filter_meal"][phx-value-meal="lunch"]))
    |> render_click()

    filtered = render_async(view)
    assert filtered =~ lunch.title
    refute filtered =~ dessert.title

    view
    |> element(~s(button[phx-click="clear_filters"]))
    |> render_click()

    render_async(view)

    view
    |> element(~s(button[phx-click="filter_cuisine"][phx-value-cuisine="Indian"]))
    |> render_click()

    filtered = render_async(view)
    assert filtered =~ lunch.title
    refute filtered =~ dessert.title

    view
    |> element(~s(button[phx-click="clear_filters"]))
    |> render_click()

    render_async(view)

    view
    |> element(~s(button[phx-click="filter_role"][phx-value-role="dessert"]))
    |> render_click()

    filtered = render_async(view)
    assert filtered =~ dessert.title
    refute filtered =~ lunch.title

    assert has_element?(
             view,
             "#recipe-view-toggle[phx-hook='ViewPreference'][data-view-key='recipes']"
           )

    view
    |> element(~s(button[phx-click="set_view"][phx-value-view="grid"]))
    |> render_click()

    assert has_element?(view, "#recipe-results[data-view='grid']")

    view
    |> element(~s(button[phx-click="set_view"][phx-value-view="list"]))
    |> render_click()

    assert has_element?(view, "#recipe-results[data-view='list']")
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

  test "opens a recipe preview with Cook and Edit links, without the edit form", %{conn: conn} do
    user = user_fixture()
    {:ok, recipe} = Recipes.create_recipe(%{title: "Preview Me"}, user)
    conn = log_in(conn, user)

    {:ok, view, html} = live(conn, ~p"/recipes/#{recipe.id}")

    assert html =~ "Preview Me"
    assert html =~ "Cook"
    assert html =~ "Edit"
    refute html =~ ~s(id="recipe-form")
    assert has_element?(view, ~s(a[href="/recipes/#{recipe.id}/cook"]))
    assert has_element?(view, ~s(a[href="/recipes/#{recipe.id}/edit"]))

    assert has_element?(
             view,
             ~s(button[phx-hook="CopyLink"][data-copy-url="#{MiseWeb.Endpoint.url()}/r/#{recipe.slug}"])
           )
  end

  test "edits an existing recipe from its edit page", %{conn: conn} do
    user = user_fixture()
    {:ok, recipe} = Recipes.create_recipe(%{title: "Old Name"}, user)
    conn = log_in(conn, user)

    {:ok, view, html} = live(conn, ~p"/recipes/#{recipe.id}/edit")
    assert html =~ "Old Name"
    assert html =~ "0 lines"
    refute html =~ "length(@ingredients)"
    assert has_element?(view, ~s(button[form="recipe-form"][type="submit"]))

    view
    |> form(
      "#recipe-form",
      %{"recipe[title]" => "New Name", "recipe[role]" => "side", "recipe[servings]" => "2"}
    )
    |> render_submit()

    assert Recipes.get_recipe(recipe.id).title == "New Name"
  end

  test "adds, removes, and saves recipe sections from the editor", %{conn: conn} do
    user = user_fixture()

    {:ok, recipe} =
      Recipes.create_recipe(
        %{title: "Section Editor", raw_ingredients: "1 onion", instructions: "1. Cook."},
        user
      )

    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/recipes/#{recipe.id}/edit")

    assert has_element?(view, "#recipe-section-0")

    html = render_click(view, "add_section")
    assert html =~ ~s(id="recipe-section-1")

    html = render_click(view, "remove_section", %{"index" => "1"})
    refute html =~ ~s(id="recipe-section-1")

    view |> render_click("add_section")
    assert has_element?(view, "#recipe-section-1")

    view
    |> element(~s(#recipe-section-0 button[phx-click="add_ingredient"]))
    |> render_click()

    expected_path = "/recipes/#{recipe.id}"

    assert {:error, {:live_redirect, %{to: ^expected_path}}} =
             view
             |> form("#recipe-form", %{
               "recipe[title]" => "Section Editor",
               "recipe[role]" => "entree",
               "recipe[servings]" => "2",
               "recipe[sections][0][title]" => "Broth",
               "recipe[sections][0][ingredients][0][quantity]" => "1",
               "recipe[sections][0][ingredients][0][unit]" => "each",
               "recipe[sections][0][ingredients][0][name]" => "onion",
               "recipe[sections][0][ingredients][0][match_id]" => "new",
               "recipe[sections][0][ingredients][1][quantity]" => "2",
               "recipe[sections][0][ingredients][1][unit]" => "cup",
               "recipe[sections][0][ingredients][1][name]" => "water",
               "recipe[sections][0][ingredients][1][match_id]" => "new",
               "recipe[sections][0][instructions]" => "Boil.",
               "recipe[sections][1][title]" => "Finish",
               "recipe[sections][1][ingredients][0][quantity]" => "1",
               "recipe[sections][1][ingredients][0][unit]" => "each",
               "recipe[sections][1][ingredients][0][name]" => "lemon",
               "recipe[sections][1][ingredients][0][match_id]" => "new",
               "recipe[sections][1][instructions]" => "Squeeze."
             })
             |> render_submit()

    saved = Recipes.get_recipe(recipe.id)
    assert saved.instructions =~ "Broth:"
    assert saved.instructions =~ "Finish:"
    assert saved.raw_ingredients == ["Broth:", "1 onion", "2 cups water", "Finish:", "1 lemon"]

    groups = Recipes.core_ingredients(saved) |> Enum.map(& &1.group_name)
    assert "Broth" in groups
    assert "Finish" in groups
  end

  test "opens the rating popup from Rate this and saves a rating with a comment", %{
    conn: conn
  } do
    user = user_fixture()
    {:ok, recipe} = Recipes.create_recipe(%{title: "Rateable Soup"}, user)
    conn = log_in(conn, user)
    {:ok, view, html} = live(conn, ~p"/recipes/#{recipe.id}")

    assert html =~ "Rating"
    assert html =~ "Not cooked yet"
    assert html =~ "Rate this"
    refute html =~ "I cooked this"

    assert has_element?(
             view,
             ~s(button[aria-label="Rate this recipe"][phx-click*="phx:open-dialog"])
           )

    assert has_element?(view, ~s(button[aria-label="Open ratings and comments"]))
    assert has_element?(view, "#recipe-ratings")
    assert html =~ "All ratings"
    refute html =~ "All comments"
    assert has_element?(view, ~s(#recipe-rating-eaten-on[value="#{Date.utc_today()}"]))

    view
    |> element(~s(#recipe-ratings button[phx-click="set_rating"][phx-value-rating="4.5"]))
    |> render_click()

    eaten_on = Date.add(Date.utc_today(), -2)

    html =
      view
      |> form("#recipe-rating-form", %{
        "rating[rating]" => "4.5",
        "rating[comment]" => "Crisp and cozy.",
        "rating[eaten_on]" => Date.to_iso8601(eaten_on)
      })
      |> render_submit()

    assert html =~ "Rating saved."
    assert html =~ "Crisp and cozy."
    assert html =~ "4.5"
    assert_push_event(view, "close-dialog", %{id: "recipe-ratings"})

    rating = Recipes.get_recipe_rating(recipe.id, user.id)
    assert rating.rating_date == eaten_on
    assert Decimal.equal?(rating.rating, Decimal.new("4.5"))
    assert rating.comment == "Crisp and cozy."
  end

  test "updating a rating keeps the eaten-on date and closes the drawer", %{conn: conn} do
    user = user_fixture()
    {:ok, recipe} = Recipes.create_recipe(%{title: "Updateable Soup"}, user)
    yesterday = Date.add(Date.utc_today(), -1)

    {:ok, _rating} =
      Recipes.rate_recipe(recipe, user, %{
        "rating" => "3",
        "comment" => "Fine.",
        "eaten_on" => Date.to_iso8601(yesterday)
      })

    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/recipes/#{recipe.id}")

    assert has_element?(view, ~s(#recipe-rating-eaten-on[value="#{yesterday}"]))

    view
    |> element(~s(#recipe-ratings button[phx-click="set_rating"][phx-value-rating="5"]))
    |> render_click()

    html =
      view
      |> form("#recipe-rating-form", %{
        "rating[rating]" => "5",
        "rating[comment]" => "Better today.",
        "rating[eaten_on]" => Date.to_iso8601(Date.utc_today())
      })
      |> render_submit()

    assert html =~ "Rating saved."
    assert_push_event(view, "close-dialog", %{id: "recipe-ratings"})

    rating = Recipes.get_recipe_rating(recipe.id, user.id)
    assert Decimal.equal?(rating.rating, Decimal.new("5"))
    assert rating.rating_date == Date.utc_today()
  end

  test "recipe owner and admin see the delete-rating X; other members do not", %{conn: conn} do
    owner = user_fixture()
    partner = user_fixture()
    admin = admin_fixture()
    {:ok, recipe} = Recipes.create_recipe(%{title: "Moderated Soup"}, owner)
    {:ok, rating} = Recipes.rate_recipe(recipe, partner, %{"rating" => "3", "comment" => "Okay."})

    {:ok, owner_view, owner_html} = live(log_in(conn, owner), ~p"/recipes/#{recipe.id}")
    assert owner_html =~ "All ratings"
    refute owner_html =~ "All comments"

    assert has_element?(
             owner_view,
             ~s(#recipe-ratings button[phx-click="delete_rating"][phx-value-id="#{rating.id}"])
           )

    {:ok, admin_view, _admin_html} =
      live(log_in(build_conn(), admin), ~p"/recipes/#{recipe.id}")

    assert has_element?(
             admin_view,
             ~s(#recipe-ratings button[phx-click="delete_rating"][phx-value-id="#{rating.id}"])
           )

    {:ok, member_view, _member_html} =
      live(log_in(build_conn(), partner), ~p"/recipes/#{recipe.id}")

    refute has_element?(member_view, ~s(#recipe-ratings button[phx-click="delete_rating"]))

    html = render_click(member_view, "delete_rating", %{"id" => to_string(rating.id)})
    assert html =~ "Only the recipe owner or an admin can delete a rating."
    assert length(Recipes.list_ratings(recipe.id)) == 1

    html = render_click(owner_view, "delete_rating", %{"id" => to_string(rating.id)})
    assert html =~ "Rating deleted."
    assert Recipes.list_ratings(recipe.id) == []
  end

  test "creates a recipe with an uploaded image", %{conn: conn} do
    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/recipes/new")

    assert has_element?(view, "#recipe-form input[name='recipe[image_url]']")
    assert has_element?(view, "#recipe-form input[type=file]")

    photo =
      file_input(view, "#recipe-form", :image, [
        %{name: "dish.png", content: <<0x89, 0x50, 0x4E, 0x47>>, type: "image/png"}
      ])

    render_upload(photo, "dish.png")

    assert {:error, {:live_redirect, %{to: "/recipes/" <> _}}} =
             view
             |> form("#recipe-form", %{
               "recipe[title]" => "Uploaded Dish",
               "recipe[role]" => "entree",
               "recipe[servings]" => "2"
             })
             |> render_submit()

    recipe = Recipes.list_recipes() |> Enum.find(&(&1.title == "Uploaded Dish"))
    assert %Recipes.Recipe{} = recipe
    assert recipe.image_url =~ ~r"^/uploads/recipes/[^/]+\.png$"

    uploaded_path =
      Path.join([
        :code.priv_dir(:mise),
        "static",
        String.trim_leading(recipe.image_url, "/")
      ])

    assert File.exists?(uploaded_path)
    on_exit(fn -> File.rm(uploaded_path) end)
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

  test "renders recipe instructions as named sections with numbered steps", %{conn: conn} do
    user = user_fixture()

    {:ok, recipe} =
      Recipes.create_recipe(
        %{
          title: "Sectioned Dinner",
          role: :entree,
          raw_ingredients: "1 each onion",
          instructions: "Pork:\n1. Brine the pork.\n2. Dry the pork.\n\nNote\nServe warm."
        },
        user
      )

    {:ok, _view, html} = live(log_in(conn, user), ~p"/recipes/#{recipe.id}/cook")

    assert html =~ "Cook mode"
    assert html =~ "Pork"
    assert html =~ "1."
    assert html =~ "Brine the pork."
    assert html =~ "2."
    assert html =~ "Dry the pork."
    assert html =~ "Note"
    assert html =~ "Serve warm."
    assert html =~ "text-primary"
  end

  test "renders markdown descriptions, tables, and instruction emphasis", %{conn: conn} do
    user = user_fixture()

    {:ok, recipe} =
      Recipes.create_recipe(
        %{
          title: "Markdown Dinner",
          notes: "**Weeknight** favorite.\n\n| Item | Qty |\n| --- | --- |\n| Onion | 1 |",
          instructions: "1. Simmer **gently** with [herbs](https://example.com)."
        },
        user
      )

    {:ok, _view, html} = live(log_in(conn, user), ~p"/recipes/#{recipe.id}")

    assert html =~ "<strong>Weeknight</strong>"
    assert html =~ "<table>"
    assert html =~ "<strong>gently</strong>"
    assert html =~ ~s(<a href="https://example.com">herbs</a>)

    {:ok, _new_view, new_html} = live(log_in(build_conn(), user), ~p"/recipes/new")
    assert new_html =~ "markdown-editor"
    assert new_html =~ ~s(data-markdown-command="bold")
    assert new_html =~ ~s(data-markdown-command="table")
  end

  test "shows the description, combined ingredient summary, and aligned sections", %{
    conn: conn
  } do
    user = user_fixture()

    {:ok, recipe} =
      Recipes.create_recipe(
        %{
          title: "Combined Ramen",
          role: :entree,
          notes: "A creamy weeknight bowl.",
          raw_ingredients: [
            "Ground Pork:",
            "1 lb ground pork",
            "1 tbsp soy sauce",
            "Soup Base:",
            "1 1/2 tbsp soy sauce",
            "2 cups pork stock"
          ],
          instructions:
            "## Soup Base\r\n1. Whisk the base.\r\n\r\n## Ground Pork\n1. Brown the pork."
        },
        user
      )

    {:ok, _view, html} = live(log_in(conn, user), ~p"/recipes/#{recipe.id}/cook")

    assert html =~ "A creamy weeknight bowl."
    assert html =~ "All ingredients"
    refute html =~ "\r"

    summary_items =
      html
      |> Floki.parse_document!()
      |> Floki.find("#total-ingredients li")
      |> Enum.map(&Floki.text/1)

    assert length(summary_items) == 3
    assert Enum.count(summary_items, &(&1 =~ "soy sauce")) == 1
    assert Enum.any?(summary_items, &(&1 =~ "2.5"))
    assert html =~ "Ground Pork"
    assert html =~ "Soup Base"
  end

  test "hides the combined ingredient dropdown for a single-section recipe", %{conn: conn} do
    user = user_fixture()

    {:ok, recipe} =
      Recipes.create_recipe(
        %{
          title: "Simple Soup",
          raw_ingredients: ["1 onion"],
          instructions: "Cook the onion."
        },
        user
      )

    {:ok, _view, html} = live(log_in(conn, user), ~p"/recipes/#{recipe.id}/cook")

    refute html =~ "All ingredients"
    assert html =~ "Ingredients"
    assert html =~ "Cook the onion."
  end

  test "cook mode ticks steps and runs suggested and custom timers", %{conn: conn} do
    user = user_fixture()

    {:ok, recipe} =
      Recipes.create_recipe(
        %{
          title: "Timed Soup",
          role: :entree,
          prep_minutes: 5,
          cook_minutes: 20,
          raw_ingredients: ["1 onion"],
          instructions: "Simmer for 10 minutes.\nRest for 2-3 minutes."
        },
        user
      )

    {:ok, view, html} = live(log_in(conn, user), ~p"/recipes/#{recipe.id}/cook")

    assert html =~ "View recipe"
    refute html =~ "Edit recipe"
    refute html =~ "Public page"
    assert html =~ "0 of 2 steps done"

    assert has_element?(
             view,
             ~s(button[phx-click="toggle_step"][phx-value-section="0"][phx-value-step="0"]),
             "Simmer for 10 minutes."
           )

    assert html =~ "Timer"

    checked =
      view
      |> element(~s(button[phx-click="toggle_step"][phx-value-section="0"][phx-value-step="0"]))
      |> render_click()

    assert checked =~ "1 of 2 steps done"

    assert checked =~ "line-through"

    html = render_click(view, "toggle_timer")
    assert html =~ "From this recipe"
    assert html =~ "10 minutes"
    assert html =~ "Prep time"
    assert html =~ "Cook time"

    html =
      view
      |> form("#custom-timer-form", %{
        "timer[label]" => "Tea",
        "timer[amount]" => "5",
        "timer[unit]" => "minutes"
      })
      |> render_submit()

    assert html =~ "Tea"
    assert html =~ "05:00"
  end

  test "cook mode shows the rating interface at the bottom and saves a rating", %{conn: conn} do
    user = user_fixture()
    {:ok, recipe} = Recipes.create_recipe(%{title: "Cook Rating Soup"}, user)
    {:ok, view, html} = live(log_in(conn, user), ~p"/recipes/#{recipe.id}/cook")

    assert html =~ "Rating"
    assert has_element?(view, "#cook-rating #recipe-rating-form")

    assert has_element?(
             view,
             ~s(#cook-rating #recipe-rating-eaten-on[value="#{Date.utc_today()}"])
           )

    assert has_element?(view, "#cook-rating #recipe-rating-picker")
    refute html =~ "I cooked this"

    view
    |> element(~s(#cook-rating button[phx-click="set_rating"][phx-value-rating="4"]))
    |> render_click()

    eaten_on = Date.add(Date.utc_today(), -1)

    html =
      view
      |> form("#cook-rating #recipe-rating-form", %{
        "rating[rating]" => "4",
        "rating[comment]" => "Cooked and rated.",
        "rating[eaten_on]" => Date.to_iso8601(eaten_on)
      })
      |> render_submit()

    assert html =~ "Rating saved."
    assert html =~ "Cooked and rated."
    assert html =~ "Your rating: 4"
    assert html =~ "All ratings"

    rating = Recipes.get_recipe_rating(recipe.id, user.id)
    assert rating.rating_date == eaten_on
    assert Decimal.equal?(rating.rating, Decimal.new("4"))
    assert rating.comment == "Cooked and rated."

    assert has_element?(
             view,
             ~s(#cook-rating button[phx-click="delete_rating"][phx-value-id="#{rating.id}"])
           )

    html = render_click(view, "delete_rating", %{"id" => to_string(rating.id)})
    assert html =~ "Rating deleted."
    assert Recipes.list_ratings(recipe.id) == []
    refute render(view) =~ "Cooked and rated."
  end

  test "cook mode requires authentication", %{conn: conn} do
    user = user_fixture()
    {:ok, recipe} = Recipes.create_recipe(%{title: "Private Cook"}, user)

    assert {:error, {:redirect, %{to: "/login"}}} =
             live(conn, ~p"/recipes/#{recipe.id}/cook")
  end

  test "edits structured ingredient rows with notes, existing matches, and new ingredients", %{
    conn: conn
  } do
    {:ok, onion} =
      Mise.Ingredients.create_ingredient(%{canonical_name: "onion", category: :produce})

    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/recipes/new")

    view
    |> element(~s(#recipe-section-0 button[phx-click="add_ingredient"]))
    |> render_click()

    form_params = %{
      "recipe[title]" => "Structured Editor Soup",
      "recipe[role]" => "entree",
      "recipe[servings]" => "2",
      "recipe[sections][0][title]" => "Broth",
      "recipe[sections][0][ingredients][0][quantity]" => "2",
      "recipe[sections][0][ingredients][0][unit]" => "each",
      "recipe[sections][0][ingredients][0][name]" => "onion",
      "recipe[sections][0][ingredients][0][notes]" => "diced",
      "recipe[sections][0][ingredients][1][quantity]" => "1",
      "recipe[sections][0][ingredients][1][unit]" => "tsp",
      "recipe[sections][0][ingredients][1][name]" => "mystery herb",
      "recipe[sections][0][instructions]" => "Simmer."
    }

    changed = view |> form("#recipe-form", form_params) |> render_change()
    assert changed =~ onion.canonical_name

    assert {:error, {:live_redirect, %{to: "/recipes/" <> _id}}} =
             view
             |> form("#recipe-form", %{
               "recipe[sections][0][ingredients][0][match_id]" => Integer.to_string(onion.id),
               "recipe[sections][0][ingredients][1][match_id]" => "new"
             })
             |> render_submit()

    recipe = Recipes.get_recipe_by_slug("structured-editor-soup")
    assert recipe
    lines = Recipes.core_ingredients(recipe)
    assert length(lines) == 2

    onion_line = Enum.find(lines, &(&1.ingredient_id == onion.id))
    assert onion_line
    assert onion_line.notes == "diced"
    assert Decimal.equal?(onion_line.quantity, Decimal.new(2))

    new_line =
      Enum.find(lines, &(&1.ingredient && &1.ingredient.canonical_name == "mystery herb"))

    assert new_line

    {:ok, _edit_view, edit_html} = live(conn, ~p"/recipes/#{recipe.id}/edit")
    assert edit_html =~ "Create new ingredient"
    assert edit_html =~ onion.canonical_name
  end

  test "shows a live per-section step preview in the editor", %{conn: conn} do
    user = user_fixture()

    {:ok, recipe} =
      Recipes.create_recipe(
        %{
          title: "Preview Steps",
          raw_ingredients: "1 onion",
          instructions: "1. Chop the onion.\n2. Fry until golden."
        },
        user
      )

    conn = log_in(conn, user)
    {:ok, view, html} = live(conn, ~p"/recipes/#{recipe.id}/edit")

    assert html =~ "Step preview"
    assert has_element?(view, "#recipe-section-0-preview", "Chop the onion.")
    assert has_element?(view, "#recipe-section-0-preview", "Fry until golden.")

    view
    |> form("#recipe-form", %{
      "recipe[sections][0][instructions]" => "Simmer for 5 minutes.\n- Rest."
    })
    |> render_change()

    assert has_element?(view, "#recipe-section-0-preview", "Simmer for 5 minutes.")
    assert has_element?(view, "#recipe-section-0-preview", "Rest.")
    refute has_element?(view, "#recipe-section-0-preview", "Chop the onion.")
  end

  test "flags weak saved ingredient matches and preserves an explicit alternative", %{conn: conn} do
    {:ok, pork_stock} =
      Mise.Ingredients.create_ingredient(%{canonical_name: "pork stock", category: :meat})

    {:ok, shoulder} =
      Mise.Ingredients.create_ingredient(%{canonical_name: "pork shoulder", category: :meat})

    user = user_fixture()

    {:ok, recipe} =
      Recipes.create_recipe(
        %{title: "Stale Match Soup", raw_ingredients: "500 g pork shoulder"},
        user
      )

    [line] = Recipes.core_ingredients(recipe)

    line
    |> Ecto.Changeset.change(raw_text: "500 g pork stock")
    |> Mise.Repo.update!()

    conn = log_in(conn, user)
    {:ok, view, html} = live(conn, ~p"/recipes/#{recipe.id}/edit")

    assert line.ingredient_id == shoulder.id
    assert html =~ "saved match is weak"
    assert html =~ "pork stock"
    assert html =~ "100%"

    assert has_element?(
             view,
             ~s(select[name="recipe[sections][0][ingredients][0][match_id]"] option[value="#{pork_stock.id}"])
           )

    changed =
      view
      |> form("#recipe-form", %{
        "recipe[sections][0][ingredients][0][match_id]" => Integer.to_string(pork_stock.id)
      })
      |> render_change()

    assert changed =~ "auto-linked at 100%"

    view
    |> form("#recipe-form", %{
      "recipe[sections][0][ingredients][0][match_id]" => Integer.to_string(pork_stock.id)
    })
    |> render_submit()

    saved = Recipes.get_recipe(recipe.id)
    [saved_line] = Recipes.core_ingredients(saved)
    assert saved_line.ingredient_id == pork_stock.id
  end

  test "reorders sections and ingredient rows in the editor", %{conn: conn} do
    user = user_fixture()

    {:ok, recipe} =
      Recipes.create_recipe(
        %{
          title: "Reorder Editor",
          raw_ingredients: "Broth:\n1 onion\n2 cups water\nFinish:\n1 lemon",
          instructions: "Broth:\n1. Boil.\n\nFinish:\n1. Squeeze."
        },
        user
      )

    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/recipes/#{recipe.id}/edit")

    assert has_element?(
             view,
             "#recipe-sections[phx-hook='IngredientReorder'][data-reorder-event='reorder_section']"
           )

    assert has_element?(
             view,
             "#recipe-section-0-ingredients[data-reorder-event='reorder_section_ingredient']"
           )

    assert has_element?(view, "[data-drag-handle][draggable='true']")

    view
    |> render_hook("reorder_section_ingredient", %{"section" => 0, "from" => 0, "to" => 1})

    assert has_element?(
             view,
             ~s(input[name="recipe[sections][0][ingredients][0][name]"][value="water"])
           )

    assert has_element?(
             view,
             ~s(input[name="recipe[sections][0][ingredients][1][name]"][value="onion"])
           )

    view
    |> render_hook("reorder_section", %{"from" => 0, "to" => 1})

    assert has_element?(view, ~s(input[name="recipe[sections][0][title]"][value="Finish"]))
    assert has_element?(view, ~s(input[name="recipe[sections][1][title]"][value="Broth"]))
  end

  test "import review groups a single section title across ingredients and steps", %{
    conn: conn
  } do
    html = """
    <html><body>
      <script type="application/ld+json">
      {
        "@type": "Recipe",
        "name": "Chunked Soup",
        "recipeIngredient": ["1 onion", "2 carrots"],
        "recipeInstructions": [{"@type": "HowToStep", "text": "Simmer."}],
        "recipeYield": "2 servings"
      }
      </script>
    </body></html>
    """

    Req.Test.stub(:recipe_import, fn conn -> Req.Test.html(conn, html) end)

    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/recipes/import")
    Req.Test.allow(:recipe_import, self(), view.pid)

    rendered =
      view
      |> form("form[phx-submit=preview]", %{"url" => "https://example.com/chunked"})
      |> render_submit()

    assert rendered =~ "Section title"
    assert rendered =~ "Ingredients"

    edited =
      view
      |> form("#import-commit", %{
        "import[sections][0][title]" => "Broth",
        "import[sections][0][instructions]" => "1. Simmer gently."
      })
      |> render_change()

    assert edited =~ ~s(value="Broth")

    assert {:error, {:live_redirect, %{to: "/recipes"}}} =
             view
             |> form("#import-commit", %{
               "import[sections][0][title]" => "Broth",
               "import[sections][0][instructions]" => "1. Simmer gently."
             })
             |> render_submit()

    recipe = Recipes.get_recipe_by_slug("chunked-soup")
    assert recipe
    assert recipe.instructions =~ "Broth:"
    assert recipe.instructions =~ "Simmer gently."
    assert Enum.all?(Recipes.core_ingredients(recipe), &(&1.group_name == "Broth"))
  end

  test "adds a recipe's ingredients to the shopping list at master defaults", %{conn: conn} do
    Mise.Ingredients.seed_defaults()
    user = user_fixture()

    {:ok, recipe} =
      Recipes.create_recipe(
        %{title: "List Soup", role: :entree, raw_ingredients: ["1 each onion", "1 each potato"]},
        user
      )

    {:ok, view, _html} = live(log_in(conn, user), ~p"/recipes/#{recipe.id}")

    html = render_click(view, "add_to_shopping_list")
    assert html =~ "Added 2 item(s) to the shopping list."

    items = ShoppingList.list_items() |> Map.new(&{&1.name, &1})
    assert items["onion"].source == :rolling
    assert items["onion"].unit == "each"
    assert Decimal.equal?(items["onion"].quantity, Decimal.new(1))
    assert items["potato"].source == :rolling

    html = render_click(view, "add_to_shopping_list")
    assert html =~ "already on the shopping list"
    assert length(ShoppingList.list_items()) == 2
  end

  test "adds a recipe to a meal plan from the detail drawer, overwriting and locking it", %{
    conn: conn
  } do
    user = user_fixture()
    {:ok, recipe} = Recipes.create_recipe(%{title: "Plan Me", role: :entree}, user)
    {:ok, replacement} = Recipes.create_recipe(%{title: "Replace Me", role: :entree}, user)
    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/recipes/#{recipe.id}")

    assert render_click(view, "open_plan_add") =~ "Add to meal plan"
    assert has_element?(view, "#recipe-plan-form")

    date = Date.add(Date.utc_today(), 1)

    html =
      render_submit(view, "add_to_plan", %{
        "plan" => %{"date" => Date.to_iso8601(date), "slot_type" => "dinner"}
      })

    assert html =~ "Added Plan Me to Dinner"
    assert html =~ "Approve the week plan to add its ingredients to the shopping list."

    plan = WeekPlans.get_week_plan_by_week_start(Week.start(date))
    assert plan

    slot =
      Enum.find(WeekPlans.list_slots(plan), &(&1.user_id == user.id and &1.slot_type == :dinner))

    assert slot.recipe_id == recipe.id
    assert slot.cook_user_id == user.id
    assert slot.locked

    {:ok, replacement_view, _html} = live(conn, ~p"/recipes/#{replacement.id}")

    assert render_submit(replacement_view, "add_to_plan", %{
             "plan" => %{"date" => Date.to_iso8601(date), "slot_type" => "dinner"}
           }) =~ "Added Replace Me to Dinner"

    assert WeekPlans.get_slot(slot.id).recipe_id == replacement.id
    assert length(WeekPlans.list_slots(plan)) == 1

    past = Date.add(Date.utc_today(), -1)

    html =
      render_submit(view, "add_to_plan", %{
        "plan" => %{"date" => Date.to_iso8601(past), "slot_type" => "dinner"}
      })

    assert html =~ "Choose today or a later date."
    assert WeekPlans.get_slot(slot.id).recipe_id == replacement.id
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

  test "editing fields in the import review keeps the proposal open", %{conn: conn} do
    Req.Test.stub(:recipe_import, fn conn -> Req.Test.html(conn, @structured_import_html) end)

    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/recipes/import")
    Req.Test.allow(:recipe_import, self(), view.pid)

    view
    |> form("form[phx-submit=preview]", %{"url" => "https://example.com/onion-soup"})
    |> render_submit()

    html =
      view
      |> form("#import-commit", %{
        "import[title]" => "Onion Soup Deluxe",
        "import[ingredients][0][name]" => "yellow onion"
      })
      |> render_change()

    assert html =~ "Review before saving"
    assert html =~ "Onion Soup Deluxe"

    assert has_element?(
             view,
             ~s(input[name="import[ingredients][0][name]"][value="yellow onion"])
           )
  end

  test "shows a chooser for multiple recipes and imports the reviewed one", %{conn: conn} do
    Req.Test.stub(:recipe_import, fn conn -> Req.Test.html(conn, @multi_import_html) end)

    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/recipes/import")
    Req.Test.allow(:recipe_import, self(), view.pid)

    html =
      view
      |> form("form[phx-submit=preview]", %{"url" => "https://example.com/multi"})
      |> render_submit()

    assert html =~ "2 recipes found"
    assert html =~ "First Soup"
    assert html =~ "Second Soup"
    assert Recipes.list_recipes() == []

    html =
      view
      |> element(~s(#import-candidate-1 button[phx-click="review_proposal"]))
      |> render_click()

    assert html =~ "Second Soup"

    assert {:error, {:live_redirect, %{to: "/recipes"}}} =
             view
             |> form("#import-commit", %{
               "import[title]" => "Second Soup Edited",
               "import[role]" => "entree",
               "import[servings]" => "2"
             })
             |> render_submit()

    assert Recipes.get_recipe_by_slug("second-soup-edited")
    refute Recipes.get_recipe_by_slug("first-soup")
  end

  test "imports several selected recipes as separate recipes with review edits", %{conn: conn} do
    Req.Test.stub(:recipe_import, fn conn -> Req.Test.html(conn, @multi_import_html) end)

    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/recipes/import")
    Req.Test.allow(:recipe_import, self(), view.pid)

    view
    |> form("form[phx-submit=preview]", %{"url" => "https://example.com/multi"})
    |> render_submit()

    view
    |> element(~s(#import-candidate-1 input[phx-click="toggle_selection"]))
    |> render_click()

    assert {:error, {:live_redirect, %{to: "/recipes"}}} =
             view
             |> form("#import-commit", %{
               "import[title]" => "First Soup Edited",
               "import[role]" => "entree",
               "import[servings]" => "2"
             })
             |> render_submit()

    first = Recipes.get_recipe_by_slug("first-soup-edited")
    second = Recipes.get_recipe_by_slug("second-soup")
    assert first
    assert second
    assert first.id != second.id
    assert Recipes.components(first) == []
    assert Recipes.components(second) == []
    assert length(Recipes.core_ingredients(first)) == 1
    assert length(Recipes.core_ingredients(second)) == 2
  end

  test "rolls back all selected recipes when one fails validation", %{conn: conn} do
    Req.Test.stub(:recipe_import, fn conn -> Req.Test.html(conn, @multi_import_html) end)

    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/recipes/import")
    Req.Test.allow(:recipe_import, self(), view.pid)

    view
    |> form("form[phx-submit=preview]", %{"url" => "https://example.com/multi"})
    |> render_submit()

    view
    |> element(~s(#import-candidate-1 input[phx-click="toggle_selection"]))
    |> render_click()

    view
    |> element(~s(#import-candidate-1 button[phx-click="review_proposal"]))
    |> render_click()

    html =
      view
      |> form("#import-commit", %{
        "import[title]" => "",
        "import[role]" => "entree",
        "import[servings]" => "2"
      })
      |> render_submit()

    assert html =~ "title can"
    assert html =~ "Review before saving"
    assert Recipes.list_recipes() == []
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

  test "reads multiple cookbook photos into one review", %{conn: conn} do
    Application.put_env(:mise, :photo_import_fixture, %{
      "title" => "Two-page Soup",
      "servings" => 4,
      "raw_ingredients" => ["200 g onion", "1 each garlic"],
      "instructions" => "Cook the onions, then add the garlic.",
      "confidence" => 0.9
    })

    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/recipes/import")

    photo =
      file_input(view, "#photo-import", :photo, [
        %{name: "page1.jpg", content: <<0xFF, 0xD8, 0xFF, 0xE0>>, type: "image/jpeg"},
        %{name: "page2.png", content: <<0x89, 0x50, 0x4E, 0x47>>, type: "image/png"}
      ])

    render_upload(photo, "page1.jpg")
    render_upload(photo, "page2.png")
    html = view |> form("#photo-import", %{}) |> render_submit()

    assert html =~ "Two-page Soup"
    assert html =~ "Review before saving"
    assert html =~ "200 g onion"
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
    assert has_element?(view, "[data-drag-handle][draggable='true']")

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

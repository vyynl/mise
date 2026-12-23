defmodule MiseWeb.CookbooksLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Mise.{Cookbooks, Recipes}

  test "anonymous visitors see only public cookbooks", %{conn: conn} do
    user = user_fixture()
    {:ok, public_book} = Cookbooks.create_cookbook(%{title: "Public Book", public: true}, user)
    {:ok, private_book} = Cookbooks.create_cookbook(%{title: "Private Book"}, user)

    {:ok, view, _html} = live(conn, ~p"/cookbooks")
    html = render_async(view)

    assert html =~ public_book.title
    refute html =~ private_book.title
    refute html =~ "New cookbook"
    assert has_element?(view, ~s(a[aria-label="Open #{public_book.title}"]))

    {:ok, private_view, _html} = live(conn, ~p"/cookbooks")
    assert render_async(private_view) =~ public_book.title
  end

  test "signed-in user creates and organizes a cookbook", %{conn: conn} do
    user = user_fixture()
    {:ok, first} = Recipes.create_recipe(%{title: "First Soup"}, user)
    {:ok, second} = Recipes.create_recipe(%{title: "Second Soup"}, user)
    conn = log_in(conn, user)

    {:ok, view, _html} = live(conn, ~p"/cookbooks")

    edit_path =
      view
      |> form("#new-cookbook-form", %{
        "cookbook[title]" => "Family Cookbook",
        "cookbook[description]" => "Recipes we keep coming back to.",
        "cookbook[public]" => "true"
      })
      |> render_submit()
      |> then(fn
        {:error, {:live_redirect, %{to: path}}} -> path
      end)

    assert edit_path == "/cookbooks/family-cookbook/edit"

    {:ok, edit_view, edit_html} = live(conn, edit_path)
    assert edit_html =~ "Editing Family Cookbook"
    assert edit_html =~ "Publish cookbook"

    edit_view
    |> form("#cookbook-meta-form", %{
      "cookbook[title]" => "Family Cookbook",
      "cookbook[description]" => "Our shared kitchen notes.",
      "cookbook[public]" => "true"
    })
    |> render_submit()

    assert has_element?(edit_view, ~s(a[href="/recipes/new"]))
    assert has_element?(edit_view, ~s(a[href="/recipes/import"]))
    assert has_element?(edit_view, ~s(button[phx-click="save_changes"]))

    edit_view
    |> form("#new-chapter-form", %{
      "chapter[title]" => "Weeknights",
      "chapter[description]" => "Fast dinners for busy days."
    })
    |> render_submit()

    book = Cookbooks.get_cookbook_by_slug("family-cookbook")
    assert book.description == "Our shared kitchen notes."
    [chapter_entry] = Cookbooks.contents(book).chapters
    chapter = chapter_entry.chapter
    assert chapter.description == "Fast dinners for busy days."

    refute has_element?(edit_view, "#chapter-form-#{chapter.id} button[type=submit]")

    edit_view
    |> form("#chapter-form-#{chapter.id}", %{
      "chapters[#{chapter.id}][title]" => "Weeknight Dinners",
      "chapters[#{chapter.id}][description]" => "Updated chapter note."
    })
    |> render_submit()

    updated_chapter = Cookbooks.get_chapter(chapter.id)
    assert updated_chapter.title == "Weeknight Dinners"
    assert updated_chapter.description == "Updated chapter note."

    edit_view
    |> form("#add-recipe-form", %{
      "recipe_id" => first.id,
      "chapter_id" => chapter.id
    })
    |> render_submit()

    edit_view
    |> form("#add-recipe-form", %{
      "recipe_id" => second.id,
      "chapter_id" => chapter.id
    })
    |> render_submit()

    [entry] = Cookbooks.contents(Cookbooks.get_cookbook(book.id)).chapters
    assert Enum.map(entry.recipes, & &1.id) == [second.id, first.id]

    edit_view
    |> render_hook("reorder_recipe", %{
      "section" => chapter.id,
      "from" => 0,
      "to" => 1
    })

    [entry] = Cookbooks.contents(Cookbooks.get_cookbook(book.id)).chapters
    assert Enum.map(entry.recipes, & &1.id) == [first.id, second.id]

    edit_view
    |> form("#new-chapter-form", %{"chapter[title]" => "Soups"})
    |> render_submit()

    contents = Cookbooks.contents(Cookbooks.get_cookbook(book.id))
    chapter_ids = Enum.map(contents.chapters, & &1.chapter.id)
    [first_chapter, second_chapter] = chapter_ids

    edit_view
    |> render_hook("reorder_chapter", %{"from" => 0, "to" => 1})

    contents = Cookbooks.contents(Cookbooks.get_cookbook(book.id))

    assert Enum.map(contents.chapters, & &1.chapter.id) == [second_chapter, first_chapter]

    edit_view
    |> render_hook("move_recipe", %{
      "recipe_id" => first.id,
      "chapter_id" => second_chapter,
      "target_recipe_id" => nil,
      "placement" => "end"
    })

    moved =
      Cookbooks.contents(Cookbooks.get_cookbook(book.id)).chapters
      |> Enum.find(&(&1.chapter.id == second_chapter))

    assert Enum.map(moved.recipes, & &1.id) == [first.id]
  end

  test "public cookbook page shows descriptions and hides edit controls", %{conn: conn} do
    user = user_fixture()
    {:ok, book} = Cookbooks.create_cookbook(%{title: "Weeknight Book", public: true}, user)

    {:ok, chapter} =
      Cookbooks.create_chapter(book, %{
        title: "Quick Dinners",
        description: "Everything here is under 30 minutes."
      })

    {:ok, recipe} = Recipes.create_recipe(%{title: "Quick Pasta"}, user)
    {:ok, _} = Cookbooks.add_recipe(book, recipe.id, chapter.id)
    {:ok, _blank_book} = Cookbooks.create_cookbook(%{title: "No Intro", public: true}, user)

    {:ok, view, html} = live(conn, ~p"/cookbooks/weeknight-book")

    assert html =~ "Weeknight Book"
    assert html =~ "Quick Dinners"
    assert html =~ "Everything here is under 30 minutes."
    assert html =~ "Quick Pasta"
    refute html =~ "Edit cookbook"
    assert has_element?(view, ~s(a[href="/r/quick-pasta"]))

    {:ok, _blank_view, blank_html} = live(conn, ~p"/cookbooks/no-intro")
    assert blank_html =~ "No Intro"
    refute blank_html =~ "description"
  end

  test "private cookbook pages redirect anonymous visitors", %{conn: conn} do
    user = user_fixture()
    {:ok, book} = Cookbooks.create_cookbook(%{title: "Private Book"}, user)

    assert {:error, {:live_redirect, %{to: "/cookbooks"}}} =
             live(conn, ~p"/cookbooks/#{book.slug}")
  end

  test "editing a cookbook requires authentication", %{conn: conn} do
    user = user_fixture()
    {:ok, book} = Cookbooks.create_cookbook(%{title: "Private Book"}, user)

    assert {:error, {:redirect, %{to: "/login"}}} =
             live(conn, ~p"/cookbooks/#{book.slug}/edit")
  end
end

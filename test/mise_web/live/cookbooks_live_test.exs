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

  test "cookbook page renders markdown, contents navigation, and text-only chapters", %{
    conn: conn
  } do
    user = user_fixture()

    {:ok, book} =
      Cookbooks.create_cookbook(
        %{
          title: "Markdown Book",
          author: "Logan",
          description: "**Welcome** to the book.",
          public: true
        },
        user
      )

    {:ok, intro} =
      Cookbooks.create_chapter(book, %{
        title: "Introduction",
        description: "## Start here\n\nA text-only chapter with a [link](https://example.com)."
      })

    {:ok, recipes} = Cookbooks.create_chapter(book, %{title: "Weeknights"})
    {:ok, recipe} = Recipes.create_recipe(%{title: "Public Pasta", public: true}, user)
    {:ok, _} = Cookbooks.add_recipe(book, recipe.id, recipes.id)

    {:ok, view, html} = live(conn, ~p"/cookbooks/markdown-book")

    assert html =~ "<strong>Welcome</strong>"
    assert html =~ ~s(id="cookbook-chapter-view-#{intro.id}")
    assert html =~ ~s(href="#cookbook-chapter-view-#{intro.id}")
    assert html =~ "<h3>Start here</h3>"
    assert html =~ ~s(<a href="https://example.com">link</a>)
    assert html =~ ~s(data-view="grid")
    assert has_element?(view, "#cookbook-author", "Logan")

    assert html
           |> Floki.parse_document!()
           |> Floki.find("#cookbook-chapter-view-#{intro.id} h2")
           |> Floki.text() == "Introduction"

    card_badges =
      html
      |> Floki.parse_document!()
      |> Floki.find(".recipe-card .badge")
      |> Enum.map(&Floki.text/1)

    refute "public" in card_badges
    assert has_element?(view, ~s(a[href="#cookbook-chapter-view-#{intro.id}"]))
    assert has_element?(view, ~s(a[href="#cookbook-recipe-#{recipe.id}"]))
    assert has_element?(view, ~s(#cookbook-recipe-#{recipe.id}))
  end

  test "chapter add-recipe button opens a drawer preset to that chapter", %{conn: conn} do
    user = user_fixture()
    {:ok, book} = Cookbooks.create_cookbook(%{title: "Drawer Book"}, user)
    {:ok, chapter} = Cookbooks.create_chapter(book, %{title: "Weeknights"})
    {:ok, recipe} = Recipes.create_recipe(%{title: "Drawer Pasta"}, user)
    {:ok, view, _html} = live(log_in(conn, user), ~p"/cookbooks/drawer-book/edit")

    assert has_element?(view, ~s(button[aria-label="Add recipe to Weeknights"]))

    render_click(view, "open_chapter_add", %{"chapter_id" => to_string(chapter.id)})

    assert has_element?(view, "#chapter-add-recipe-select")
    assert has_element?(view, "#chapter-add-recipe-form")

    assert has_element?(
             view,
             ~s(#chapter-add-recipe-chapter option[value="#{chapter.id}"][selected])
           )

    view
    |> form("#chapter-add-recipe-form", %{
      "recipe_id" => to_string(recipe.id),
      "chapter_id" => to_string(chapter.id)
    })
    |> render_submit()

    contents = Cookbooks.contents(Cookbooks.get_cookbook(book.id))

    assert Enum.find(contents.chapters, &(&1.chapter.id == chapter.id)).recipes
           |> Enum.map(& &1.id) == [recipe.id]
  end

  test "creates a cookbook with an uploaded cover image", %{conn: conn} do
    user = user_fixture()
    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/cookbooks")

    photo =
      file_input(view, "#new-cookbook-form", :image, [
        %{name: "cover.png", content: <<0x89, 0x50, 0x4E, 0x47>>, type: "image/png"}
      ])

    render_upload(photo, "cover.png")

    view
    |> form("#new-cookbook-form", %{
      "cookbook[title]" => "Cover Cookbook",
      "cookbook[description]" => "A **book** with a cover.",
      "cookbook[public]" => "false"
    })
    |> render_submit()

    book = Cookbooks.get_cookbook_by_slug("cover-cookbook")
    assert book.image_url =~ ~r"^/uploads/cookbooks/[^/]+\.png$"

    uploaded_path =
      Path.join([:code.priv_dir(:mise), "static", String.trim_leading(book.image_url, "/")])

    assert File.exists?(uploaded_path)
    on_exit(fn -> File.rm(uploaded_path) end)

    {:ok, edit_view, edit_html} = live(conn, ~p"/cookbooks/#{book.slug}/edit")
    assert edit_html =~ "Cover image URL"
    assert has_element?(edit_view, "#cookbook-edit-image")

    assert has_element?(
             edit_view,
             "#cookbook-edit-description-markdown [data-markdown-command='bold']"
           )

    assert has_element?(edit_view, "#new-chapter-title")
    assert has_element?(edit_view, "#new-chapter-description-markdown")
    assert has_element?(edit_view, "#cookbook-edit-author")
  end

  test "cookbook editor saves author and public page shows the author section", %{conn: conn} do
    user = user_fixture()
    {:ok, book} = Cookbooks.create_cookbook(%{title: "Authored Book", public: true}, user)
    {:ok, view, _html} = live(log_in(conn, user), ~p"/cookbooks/authored-book/edit")

    view
    |> form("#cookbook-meta-form", %{
      "cookbook[title]" => "Authored Book",
      "cookbook[author]" => "Logan",
      "cookbook[description]" => "Notes",
      "cookbook[public]" => "true"
    })
    |> render_submit()

    assert Cookbooks.get_cookbook(book.id).author == "Logan"

    {:ok, show_view, _html} = live(conn, ~p"/cookbooks/authored-book")
    assert has_element?(show_view, "#cookbook-author", "Logan")
  end
end

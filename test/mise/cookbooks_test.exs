defmodule Mise.CookbooksTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures

  alias Mise.Cookbooks
  alias Mise.Recipes

  setup do
    user = user_fixture()
    %{user: user}
  end

  test "creates cookbooks with unique slugs and public filtering", %{user: user} do
    assert {:ok, one} =
             Cookbooks.create_cookbook(
               %{title: "Family Favorites", description: "Weeknight rotation.", public: true},
               user
             )

    assert one.slug == "family-favorites"
    assert one.public

    assert {:ok, two} = Cookbooks.create_cookbook(%{title: "Family Favorites"}, user)
    refute two.public
    assert two.slug != one.slug

    assert Enum.map(Cookbooks.list_public_cookbooks(), & &1.id) == [one.id]
    assert length(Cookbooks.list_cookbooks()) == 2
  end

  test "recipes can belong to several cookbooks and default to newest-first", %{user: user} do
    {:ok, book_a} = Cookbooks.create_cookbook(%{title: "Book A"}, user)
    {:ok, book_b} = Cookbooks.create_cookbook(%{title: "Book B"}, user)
    {:ok, r1} = Recipes.create_recipe(%{title: "First"}, user)
    {:ok, r2} = Recipes.create_recipe(%{title: "Second"}, user)
    {:ok, r3} = Recipes.create_recipe(%{title: "Third"}, user)

    {:ok, _} = Cookbooks.add_recipe(book_a, r1.id)
    {:ok, _} = Cookbooks.add_recipe(book_a, r2.id)
    {:ok, _} = Cookbooks.add_recipe(book_b, r1.id)

    assert Cookbooks.contents(book_a).unassigned |> Enum.map(& &1.id) == [r2.id, r1.id]
    ids = Cookbooks.list_cookbooks_for_recipe(r1.id) |> Enum.map(& &1.id)
    assert book_a.id in ids
    assert book_b.id in ids

    {:ok, chapter} = Cookbooks.create_chapter(book_a, %{title: "Weeknights", description: "Fast"})
    {:ok, _} = Cookbooks.add_recipe(book_a, r3.id, chapter.id)

    contents = Cookbooks.contents(book_a)
    assert [%{chapter: %{id: chapter_id}, recipes: [%{id: r3_id}]}] = contents.chapters
    assert chapter_id == chapter.id
    assert r3_id == r3.id
  end

  test "reorders chapters and recipes and moves recipes between chapters", %{user: user} do
    {:ok, book} = Cookbooks.create_cookbook(%{title: "Order Book"}, user)
    {:ok, ch1} = Cookbooks.create_chapter(book, %{title: "One"})
    {:ok, ch2} = Cookbooks.create_chapter(book, %{title: "Two"})
    {:ok, r1} = Recipes.create_recipe(%{title: "R1"}, user)
    {:ok, r2} = Recipes.create_recipe(%{title: "R2"}, user)

    {:ok, _} = Cookbooks.add_recipe(book, r1.id, ch1.id)
    {:ok, _} = Cookbooks.add_recipe(book, r2.id, ch1.id)

    assert {:ok, _} = Cookbooks.reorder_recipes(book, ch1.id, [r1.id, r2.id])
    contents = Cookbooks.contents(book)
    first = Enum.find(contents.chapters, &(&1.chapter.id == ch1.id))
    assert Enum.map(first.recipes, & &1.id) == [r1.id, r2.id]

    assert {:ok, _} = Cookbooks.reorder_chapters(book, [ch2.id, ch1.id])
    assert Enum.map(Cookbooks.contents(book).chapters, & &1.chapter.id) == [ch2.id, ch1.id]

    assert {:ok, _} = Cookbooks.move_recipe(book, r1.id, ch2.id)
    contents = Cookbooks.contents(book)

    assert Enum.find(contents.chapters, &(&1.chapter.id == ch2.id)).recipes |> Enum.map(& &1.id) ==
             [r1.id]

    assert {:ok, _} = Cookbooks.delete_chapter(ch1)
    contents = Cookbooks.contents(book)
    assert hd(contents.unassigned).id == r2.id
    second = Enum.find(contents.chapters, &(&1.chapter.id == ch2.id))
    assert second.recipes |> Enum.map(& &1.id) == [r1.id]

    assert {:ok, 1} = Cookbooks.remove_recipe(book, r2.id)
    refute Enum.any?(Cookbooks.contents(book).unassigned, &(&1.id == r2.id))
  end

  test "rejects invalid ordering and chapter moves", %{user: user} do
    {:ok, book} = Cookbooks.create_cookbook(%{title: "Invalid"}, user)
    {:ok, other} = Cookbooks.create_cookbook(%{title: "Other"}, user)
    {:ok, chapter} = Cookbooks.create_chapter(other, %{title: "Other chapter"})
    {:ok, recipe} = Recipes.create_recipe(%{title: "R"}, user)

    assert {:error, :invalid_order} = Cookbooks.reorder_chapters(book, [999_999])
    assert {:error, :invalid_chapter} = Cookbooks.add_recipe(book, recipe.id, chapter.id)
  end

  test "publishing a cookbook cascades public to contained recipes", %{user: user} do
    {:ok, book} = Cookbooks.create_cookbook(%{title: "Publishing Book"}, user)
    {:ok, r1} = Recipes.create_recipe(%{title: "Recipe One", public: false}, user)
    {:ok, r2} = Recipes.create_recipe(%{title: "Recipe Two", public: false}, user)
    {:ok, _} = Cookbooks.add_recipe(book, r1.id)
    {:ok, _} = Cookbooks.add_recipe(book, r2.id)

    refute Recipes.get_recipe(r1.id).public
    refute Recipes.get_recipe(r2.id).public

    assert {:ok, published} = Cookbooks.update_cookbook(book, %{public: true})
    assert published.public
    assert Recipes.get_recipe(r1.id).public
    assert Recipes.get_recipe(r2.id).public

    # Adding a recipe to an already public cookbook publishes it too.
    {:ok, r3} = Recipes.create_recipe(%{title: "Recipe Three", public: false}, user)
    {:ok, _} = Cookbooks.add_recipe(published, r3.id)
    assert Recipes.get_recipe(r3.id).public

    # Unpublishing is one-way: recipes stay public.
    assert {:ok, unpublished} = Cookbooks.update_cookbook(published, %{public: false})
    refute unpublished.public
    assert Recipes.get_recipe(r1.id).public
    assert Recipes.get_recipe(r3.id).public
  end

  test "cookbooks store an optional cover image URL and author", %{user: user} do
    {:ok, book} =
      Cookbooks.create_cookbook(
        %{title: "Cover Book", author: "Logan", image_url: "/uploads/cookbooks/cover.jpg"},
        user
      )

    assert book.author == "Logan"
    assert book.image_url == "/uploads/cookbooks/cover.jpg"
  end
end

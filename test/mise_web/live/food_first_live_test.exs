defmodule MiseWeb.FoodFirstLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mise.AccountsFixtures

  alias Mise.Llm.Fixture
  alias Mise.Recipes

  setup do
    Fixture.reset()
    previous = Application.get_env(:mise, :llm_fixture, %{})

    on_exit(fn ->
      Application.put_env(:mise, :llm_fixture, previous)
      Fixture.reset()
    end)

    Application.put_env(:mise, :llm_fixture, %{})
    :ok
  end

  test "chat drafts a recipe from a description and only writes on confirm", %{conn: conn} do
    Application.put_env(:mise, :llm_fixture, %{
      "recipe.draft" => %{
        "title" => "Lemon Garlic Pasta",
        "role" => "entree",
        "cuisine" => "Italian",
        "servings" => 2,
        "prep_minutes" => 5,
        "cook_minutes" => 15,
        "active_minutes" => 15,
        "instructions" => "1. Boil pasta.\n2. Toss with lemon and garlic.",
        "raw_ingredients" => ["200 g pasta", "1 lemon", "2 clove garlic"],
        "confidence" => 0.9
      }
    })

    user = user_fixture()
    {:ok, view, _html} = live(log_in(conn, user), ~p"/chat")

    view
    |> form("form#chat-form", %{
      "message" => %{"text" => "make me a recipe for lemon garlic pasta"}
    })
    |> render_submit()

    html = render_async(view, 1_000)
    assert html =~ "Lemon Garlic Pasta"
    assert has_element?(view, "button[phx-click=save_recipe_draft]")
    assert Recipes.search_recipes("Lemon Garlic Pasta") == []

    view |> render_click("save_recipe_draft", %{})
    assert [recipe] = Recipes.search_recipes("Lemon Garlic Pasta")
    assert recipe.title == "Lemon Garlic Pasta"
  end

  test "freezer page adds manual items and adjusts portions", %{conn: conn} do
    user = user_fixture()
    {:ok, view, _html} = live(log_in(conn, user), ~p"/freezer")

    view
    |> form("#freezer-add-form", %{
      "batch" => %{
        "name" => "Chili",
        "portions" => "2",
        "cooked_on" => Date.to_iso8601(Date.utc_today())
      }
    })
    |> render_submit()

    assert Mise.Freezer.list_batches() |> Enum.any?(&(&1.name == "Chili"))

    [batch] = Mise.Freezer.list_batches()
    view |> render_click("adjust", %{"id" => batch.id, "delta" => "-1"})
    assert Mise.Freezer.get_batch(batch.id).portions_remaining == 1
  end
end

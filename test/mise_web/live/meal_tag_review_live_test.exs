defmodule MiseWeb.MealTagReviewLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mise.PlannerFixtures

  alias Mise.Recipes

  test "requires authentication", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/recipes/meal-tags")
  end

  test "lists legacy lunch-tagged recipes and removes an unwanted lunch tag", %{conn: conn} do
    user = user_fixture()

    recipe =
      recipe_fixture(
        user,
        %{
          title: "Legacy lunch entree",
          role: :entree,
          meal_lunch: true,
          meal_tag_default_version: 1
        },
        []
      )

    {:ok, view, _html} = live(log_in(conn, user), ~p"/recipes/meal-tags")
    html = render_async(view, 1_000)
    assert html =~ "Legacy lunch entree"

    html =
      render_submit(view, "resolve", %{
        "action" => "remove_lunch",
        "ids" => [to_string(recipe.id)]
      })

    assert html =~ "Reviewed 1 recipe(s)."
    assert Recipes.list_meal_tag_review() == []
    refute Recipes.get_recipe(recipe.id).meal_lunch
  end

  test "keeps the lunch tag when kept", %{conn: conn} do
    user = user_fixture()

    recipe =
      recipe_fixture(
        user,
        %{
          title: "Intentional lunch side",
          role: :side,
          meal_lunch: true,
          meal_tag_default_version: 1
        },
        []
      )

    {:ok, view, _html} = live(log_in(conn, user), ~p"/recipes/meal-tags")
    _html = render_async(view, 1_000)

    html = render_submit(view, "resolve", %{"action" => "keep", "ids" => [recipe.id]})
    assert html =~ "Reviewed 1 recipe(s)."
    assert Recipes.list_meal_tag_review() == []
    assert Recipes.get_recipe(recipe.id).meal_lunch
  end

  test "rejects an unknown action", %{conn: conn} do
    user = user_fixture()
    {:ok, view, _html} = live(log_in(conn, user), ~p"/recipes/meal-tags")
    _html = render_async(view, 1_000)

    html = render_submit(view, "resolve", %{"action" => "nope", "ids" => ["1"]})
    assert html =~ "Choose keep or remove lunch."
  end
end

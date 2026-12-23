defmodule Mise.Recipes.RatingTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures

  alias Mise.Recipes

  setup do
    user = user_fixture()
    {:ok, recipe} = Recipes.create_recipe(%{title: "Rating soup"}, user)
    %{user: user, recipe: recipe}
  end

  test "saves a half-star rating with today's date and updates the same row", %{
    user: user,
    recipe: recipe
  } do
    assert {:ok, rating} =
             Recipes.rate_recipe(recipe, user, %{"rating" => "4.5", "comment" => "  Bright  "})

    assert Decimal.equal?(rating.rating, Decimal.new("4.5"))
    assert rating.comment == "Bright"
    assert rating.rating_date == Date.utc_today()

    assert {:ok, updated} =
             Recipes.rate_recipe(recipe, user, %{"rating" => "3.0", "comment" => ""})

    assert updated.id == rating.id
    assert Decimal.equal?(updated.rating, Decimal.new("3.0"))
    assert updated.comment == nil
    assert updated.rating_date == Date.utc_today()
    assert length(Recipes.list_ratings(recipe.id)) == 1
  end

  test "uses the selected eaten-on date and rejects future dates", %{user: user, recipe: recipe} do
    yesterday = Date.add(Date.utc_today(), -1)

    assert {:ok, rating} =
             Recipes.rate_recipe(recipe, user, %{
               "rating" => "4",
               "eaten_on" => Date.to_iso8601(yesterday)
             })

    assert rating.rating_date == yesterday

    tomorrow = Date.add(Date.utc_today(), 1)

    assert {:error, %Ecto.Changeset{errors: errors}} =
             Recipes.rate_recipe(recipe, user, %{
               "rating" => "4",
               "eaten_on" => Date.to_iso8601(tomorrow)
             })

    assert Keyword.get(errors, :rating_date)
  end

  test "rejects ratings outside 0.5 to 5 in half-star steps", %{user: user, recipe: recipe} do
    for invalid <- ["0", "2.3", "5.5", "abc", ""] do
      assert {:error, %Ecto.Changeset{}} =
               Recipes.rate_recipe(recipe, user, %{"rating" => invalid})
    end
  end

  test "aggregates ratings and praise comments", %{user: user, recipe: recipe} do
    partner = user_fixture()
    third = user_fixture()

    {:ok, _} = Recipes.rate_recipe(recipe, user, %{"rating" => "5", "comment" => "Loved it."})
    {:ok, _} = Recipes.rate_recipe(recipe, partner, %{"rating" => "4"})
    {:ok, _} = Recipes.rate_recipe(recipe, third, %{"rating" => "2.5"})

    summary = Recipes.rating_summary(recipe.id)
    assert summary.count == 3
    assert summary.average == 3.83
    assert summary.comment_count == 1
    assert summary.praise_count == 1
    assert [%{comment: "Loved it.", rating: 5.0, user_id: user_id}] = summary.comments
    assert user_id == user.id
  end

  test "filters nutrition comments out of hidden taste context", %{user: user, recipe: recipe} do
    {:ok, _} =
      Recipes.rate_recipe(recipe, user, %{
        "rating" => "5",
        "comment" => "Bright and herby. 500 calories per serving."
      })

    notes = Recipes.taste_notes_for_user(user.id, show_nutrition: false)
    assert [%{recipe_title: "Rating soup", rating: 5.0, comment: comment}] = notes
    assert comment =~ "Bright and herby"
    refute comment =~ "calories"
    refute inspect(notes) =~ "500 calories"

    visible = Recipes.taste_notes_for_user(user.id, show_nutrition: true)
    assert inspect(visible) =~ "500 calories"
  end

  test "allows the recipe owner or an admin to delete a rating", %{
    user: owner,
    recipe: recipe
  } do
    partner = user_fixture()
    stranger = user_fixture()
    admin = admin_fixture()

    {:ok, rating} = Recipes.rate_recipe(recipe, partner, %{"rating" => "4"})

    assert {:error, :forbidden} = Recipes.delete_rating(rating.id, stranger)
    assert {:error, :forbidden} = Recipes.delete_rating(rating.id, partner)
    assert {:ok, _deleted} = Recipes.delete_rating(rating.id, owner)
    assert Recipes.list_ratings(recipe.id) == []
    assert {:error, :not_found} = Recipes.delete_rating(rating.id, owner)

    {:ok, second} = Recipes.rate_recipe(recipe, partner, %{"rating" => "5"})
    assert {:ok, _deleted} = Recipes.delete_rating(second.id, admin)
    assert Recipes.list_ratings(recipe.id) == []
  end

  test "marks the recipe cooked today and refuses future dates", %{user: user, recipe: recipe} do
    assert {:ok, updated} = Recipes.mark_cooked(recipe, user)
    assert updated.last_cooked_on == Date.utc_today()

    assert {:error, :future_date} =
             Recipes.mark_cooked(updated, user, Date.add(Date.utc_today(), 1))
  end
end

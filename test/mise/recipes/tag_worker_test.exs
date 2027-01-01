defmodule Mise.Recipes.TagWorkerTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlannerFixtures

  alias Mise.Recipes
  alias Mise.Recipes.TagWorker

  test "ignores missing recipes and malformed job args" do
    assert :ok = TagWorker.perform(%Oban.Job{args: %{"recipe_id" => -1}})
    assert :ok = TagWorker.perform(%Oban.Job{args: %{"recipe_id" => "nope"}})
    assert :ok = TagWorker.perform(%Oban.Job{args: %{}})
    assert :ok = TagWorker.perform(nil)
  end

  test "applies validated auto tags from the configured adapter" do
    user = user_fixture()

    recipe =
      recipe_fixture(
        user,
        %{title: "Worker curry #{System.unique_integer([:positive])}"},
        ["1 onion"]
      )

    previous = Application.get_env(:mise, :llm_fixture)

    on_exit(fn ->
      if is_nil(previous),
        do: Application.delete_env(:mise, :llm_fixture),
        else: Application.put_env(:mise, :llm_fixture, previous)
    end)

    Application.put_env(:mise, :llm_fixture, %{
      "recipe.tag" => %{
        "cuisine" => "Thai",
        "main_protein" => "chicken",
        "skill_level" => 2,
        "meal_breakfast" => false,
        "meal_lunch" => true,
        "meal_dinner" => true,
        "meal_snacks" => false,
        "confidence" => 0.9
      }
    })

    assert :ok = TagWorker.perform(%Oban.Job{args: %{"recipe_id" => recipe.id}})

    updated = Recipes.get_recipe(recipe.id)
    assert updated.cuisine == "Thai"
    assert updated.main_protein == "chicken"
    assert updated.skill_level == 2
    assert updated.meal_lunch
    assert updated.meal_dinner
  end
end

defmodule Mise.Ingredients.UsdaPrefillWorkerTest do
  use Mise.DataCase, async: false

  alias Mise.Ingredients
  alias Mise.Ingredients.UsdaPrefillWorker

  test "ignores missing ingredients and malformed job args" do
    assert :ok = UsdaPrefillWorker.perform(%Oban.Job{args: %{"ingredient_id" => -1}})
    assert :ok = UsdaPrefillWorker.perform(%Oban.Job{args: %{"ingredient_id" => "nope"}})
    assert :ok = UsdaPrefillWorker.perform(%Oban.Job{args: %{}})
    assert :ok = UsdaPrefillWorker.perform(nil)
  end

  test "leaves a pending ingredient unchanged when USDA is not configured" do
    {:ok, stub} = Ingredients.find_or_create_stub("Mystery spice blend")
    assert stub.source == :generic_pending_review

    assert :ok =
             UsdaPrefillWorker.perform(%Oban.Job{args: %{"ingredient_id" => stub.id}})

    reloaded = Ingredients.get_ingredient(stub.id)
    assert reloaded.source == :generic_pending_review
    assert is_nil(reloaded.kcal)
  end

  test "leaves a confirmed catalog ingredient untouched" do
    Ingredients.seed_defaults()
    onion = Ingredients.get_by_name("onion")

    assert :ok = UsdaPrefillWorker.perform(%Oban.Job{args: %{"ingredient_id" => onion.id}})
    assert Ingredients.get_ingredient(onion.id).source == onion.source
  end
end

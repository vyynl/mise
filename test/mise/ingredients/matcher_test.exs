defmodule Mise.Ingredients.MatcherTest do
  use Mise.DataCase, async: false

  alias Mise.Ingredients
  alias Mise.Ingredients.Matcher

  setup do
    Ingredients.seed_defaults()
    :ok
  end

  test "normalizes prep words and parentheticals without losing identity" do
    assert Matcher.identity_tokens("1/2 large onion") == ["onion"]
    assert Matcher.identity_tokens("chopped fresh coriander") == ["coriander"]
    assert Matcher.identity_tokens("chicken thigh") == ["chicken", "thigh"]
    assert Matcher.identity_tokens("red onion") == ["red", "onion"]
    assert Matcher.identity_tokens("cooking / kosher salt") == ["cooking", "kosher", "salt"]
  end

  test "matches exact names and aliases, including singular/plural" do
    assert %{score: score, reason: :exact_name} = Matcher.best("onion")
    assert score >= 0.99

    assert %{ingredient: ingredient, reason: :exact_alias} = Matcher.best("yellow onion")
    assert ingredient.canonical_name == "onion"

    assert %{ingredient: ingredient, reason: reason} = Matcher.best("onions")
    assert ingredient.canonical_name == "onion"
    assert reason in [:exact_name, :plural]
  end

  test "prefers a verified row over a generic stub on a tie" do
    {:ok, _stub} =
      Ingredients.create_ingredient(%{
        canonical_name: "mystery blend stub",
        aliases: ["shared mystery"],
        category: :spices,
        source: :generic_pending_review
      })

    {:ok, manual} =
      Ingredients.create_ingredient(%{
        canonical_name: "mystery blend verified",
        aliases: ["shared mystery"],
        category: :spices
      })

    assert %{ingredient: winner} = Matcher.best("shared mystery")
    assert winner.id == manual.id
  end

  test "learns a cleaned alias on confirmation" do
    {:ok, salt} = Ingredients.create_ingredient(%{canonical_name: "salt", category: :spices})
    {:ok, learned} = Ingredients.learn_alias(salt, "kosher salt")

    assert "kosher salt" in learned.aliases
    assert %{ingredient: matched} = Matcher.best("kosher salt")
    assert matched.id == salt.id
  end

  test "a slash alternative can resolve to the right identity" do
    {:ok, salt} =
      Ingredients.create_ingredient(%{canonical_name: "kosher salt", category: :spices})

    assert %{ingredient: matched, reason: reason} = Matcher.best("cooking / kosher salt")
    assert matched.id == salt.id
    assert reason in [:exact_name, :name_phrase]
  end
end

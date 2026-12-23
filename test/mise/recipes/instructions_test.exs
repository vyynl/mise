defmodule Mise.Recipes.InstructionsTest do
  use ExUnit.Case, async: true

  alias Mise.Recipes.{Instructions, RecipeIngredient}

  test "parses headings and numbered steps into sections" do
    sections =
      Instructions.parse("""
      Pork:
      1. Brine the pork.
      2. Dry the pork.

      Note
      Serve warm.
      """)

    assert [pork, note] = sections
    assert pork.title == "Pork"
    assert Enum.map(pork.steps, & &1.text) == ["Brine the pork.", "Dry the pork."]
    assert Enum.all?(pork.steps, & &1.numbered)
    assert note.title == "Note"
    assert [%{text: "Serve warm."}] = note.steps
    refute Instructions.numbering?(note)
  end

  test "keeps consecutive lines in one group while preserving group order" do
    lines = [
      %RecipeIngredient{raw_text: "1 onion", group_name: "Pork"},
      %RecipeIngredient{raw_text: "1 tsp salt", group_name: "Pork"},
      %RecipeIngredient{raw_text: "2 carrots", group_name: "Sauce"},
      %RecipeIngredient{raw_text: "1 lemon", group_name: "Sauce"}
    ]

    assert [
             {"Pork", [%{raw_text: "1 onion"}, %{raw_text: "1 tsp salt"}]},
             {"Sauce", [%{raw_text: "2 carrots"}, %{raw_text: "1 lemon"}]}
           ] = RecipeIngredient.grouped(lines)
  end

  test "normalizes CR line endings and fuzzy-aligns ingredient groups" do
    pork = %RecipeIngredient{raw_text: "1 lb ground pork", group_name: "pork mixture"}
    stock = %RecipeIngredient{raw_text: "2 cups pork stock", group_name: "Soup Base"}
    noodles = %RecipeIngredient{raw_text: "8 oz ramen noodles", group_name: "Ramen and Toppings"}

    sections =
      Instructions.sections(
        "## Ground Pork\r\n1. Cook pork.\r\n\r\n## Soup Base\r1. Mix base.\r\n\r\n## Ramen\n1. Boil noodles.",
        [pork, stock, noodles]
      )

    assert Enum.map(sections, & &1.title) == ["Ground Pork", "Soup Base", "Ramen"]
    assert [pork_section, stock_section, ramen_section] = sections
    assert pork_section.ingredients == [pork]
    assert stock_section.ingredients == [stock]
    assert ramen_section.ingredients == [noodles]
    refute Enum.any?(Enum.flat_map(sections, & &1.steps), &String.contains?(&1.text, "\r"))
  end

  test "aligns ingredient groups with matching sections and omits empty sections" do
    pork_onion = %RecipeIngredient{raw_text: "1 onion", group_name: "Pork"}
    sauce_salt = %RecipeIngredient{raw_text: "1 tsp salt", group_name: "Sauce"}

    sections =
      Instructions.sections(
        "Pork:\n1. Cook.\n\nNote\nRest before serving.",
        [pork_onion, sauce_salt]
      )

    assert [pork, note, sauce] = sections
    assert pork.ingredients == [pork_onion]
    assert note.ingredients == []
    assert note.steps != []
    assert sauce.title == "Sauce"
    assert sauce.ingredients == [sauce_salt]
    assert sauce.steps == []
  end
end

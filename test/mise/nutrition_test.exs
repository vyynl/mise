defmodule Mise.NutritionTest do
  use ExUnit.Case, async: true

  alias Mise.Nutrition

  describe "filter/2 for prose" do
    test "passes opted-in content through unchanged" do
      text = "Aim for 2,000 calories and 150g of protein, with carbs around training."

      assert {:ok, ^text} = Nutrition.filter(text, show_nutrition: true)
    end

    test "rewrites a partner-facing sentence that contains nutrition language" do
      text =
        "This curry is quick and warming. It has 650 calories and 40g of protein. " <>
          "Serve it with rice."

      assert {:ok, filtered} = Nutrition.filter(text, show_nutrition: false)

      assert filtered =~ "quick and warming"
      assert filtered =~ "Serve it with rice"
      refute filtered =~ "650"
      refute filtered =~ "calories"
      refute Nutrition.nutrition_language?(filtered)
    end

    test "removes a whole bullet line that is nutrition commentary" do
      text = """
      Tuesday dinner: sheet-pan chicken with lemony potatoes.
      - 620 calories per serving
      - 35 minutes, one tray
      """

      assert {:ok, filtered} = Nutrition.filter(text, show_nutrition: false)

      assert filtered =~ "sheet-pan chicken"
      assert filtered =~ "35 minutes"
      refute filtered =~ "620"
      refute Nutrition.nutrition_language?(filtered)
    end

    test "blocks when nothing safe remains after the rewrite" do
      assert {:blocked, :empty_after_rewrite} =
               Nutrition.filter("Hit your protein target with 180g of protein.",
                 show_nutrition: false
               )
    end

    test "blocks mixed content that cannot be split safely" do
      assert {:blocked, :empty_after_rewrite} =
               Nutrition.filter("A great dish with 500 calories", show_nutrition: false)
    end
  end

  describe "framing rules" do
    test "allows ordinary cooking and planning language" do
      for text <- [
            "Cut the onions into thin slices.",
            "Bulk cooking is welcome on Sundays.",
            "Use the bulk bin for lentils.",
            "At least two different proteins a week.",
            "A healthy portion of greens alongside the rice.",
            "Set a target of four servings.",
            "Brown the meat in a hot pan.",
            "I'm cutting the onions for the stew."
          ] do
        assert {:ok, ^text} = Nutrition.filter(text, show_nutrition: false),
               "expected to pass: #{text}"
      end
    end

    test "blocks goal framing and nutrient claims" do
      for text <- [
            "I'm on a cut right now.",
            "I'm cutting weight.",
            "Bulk up with extra rice.",
            "Hit your protein target.",
            "This is the healthier choice.",
            "That's a cheat meal.",
            "It has 40g of protein.",
            "Low in carbs and high in protein.",
            "A good source of protein.",
            "Guilt-free dessert.",
            "You need a caloric deficit.",
            "This will help with fat loss.",
            "It has 500 kcal.",
            "It has 2100 kJ.",
            "About 450 cal per bowl.",
            "40% protein by weight."
          ] do
        refute match?({:ok, _}, Nutrition.filter(text, show_nutrition: false)),
               "expected to block: #{text}"
      end
    end
  end

  describe "filter/2 for structured content" do
    test "blocks nutrition-shaped keys instead of silently dropping them" do
      assert {:blocked, {:nutrition_field, [:kcal]}} =
               Nutrition.filter(%{kcal: 500}, show_nutrition: false)

      assert {:blocked, {:nutrition_field, [:slot, :protein_g]}} =
               Nutrition.filter(%{slot: %{protein_g: 30}}, show_nutrition: false)

      assert {:blocked, {:nutrition_field, [:slots, 1, :macros]}} =
               Nutrition.filter(%{slots: [%{summary: "ok"}, %{macros: %{}}]},
                 show_nutrition: false
               )
    end

    test "recognizes camelCase and prefixed nutrition keys" do
      assert {:blocked, {:nutrition_field, [:targetKcal]}} =
               Nutrition.filter(%{targetKcal: 2_000}, show_nutrition: false)
    end

    test "blocks nutrient keys outside the explicit list" do
      assert {:blocked, {:nutrition_field, [:sugar_g]}} =
               Nutrition.filter(%{sugar_g: "12g"}, show_nutrition: false)

      assert {:blocked, {:nutrition_field, [:sodium_mg]}} =
               Nutrition.filter(%{sodium_mg: 500}, show_nutrition: false)

      assert {:blocked, {:nutrition_field, [:fiber_g]}} =
               Nutrition.filter(%{fiber_g: 5}, show_nutrition: false)

      assert {:blocked, {:nutrition_field, [:energy_kj]}} =
               Nutrition.filter(%{energy_kj: 2_100}, show_nutrition: false)

      assert {:blocked, {:nutrition_field, [:key]}} =
               Nutrition.filter(%{"nutrition_facts" => %{}}, show_nutrition: false)
    end

    test "filters prose values inside structured content" do
      assert {:ok, filtered} =
               Nutrition.filter(
                 %{summary: "Great dish. It has 500 calories.", day: "Monday"},
                 show_nutrition: false
               )

      assert filtered.day == "Monday"
      assert filtered.summary == "Great dish."
      refute Nutrition.nutrition_language?(filtered.summary)
    end

    test "passes structured content through for opted-in users" do
      payload = %{kcal: 500, summary: "650 calories and 40g protein"}

      assert {:ok, ^payload} = Nutrition.filter(payload, show_nutrition: true)
    end

    test "blocks unsupported terms fail-closed" do
      assert {:blocked, :unsupported_content} =
               Nutrition.filter(%URI{scheme: "https"}, show_nutrition: false)
    end
  end

  describe "contract" do
    test "requires the show_nutrition option" do
      assert_raise KeyError, fn -> Nutrition.filter("anything", []) end
    end

    test "accepts a user-shaped struct and a bare value" do
      assert {:ok, "anything"} = Nutrition.filter("anything", %{show_nutrition: false})
      assert {:ok, "anything"} = Nutrition.filter("anything", false)
      assert {:ok, "anything"} = Nutrition.filter("anything", true)
    end

    test "treats a missing or non-true flag as hidden" do
      assert {:ok, "anything"} = Nutrition.filter("anything", nil)
      assert {:blocked, _reason} = Nutrition.filter("500 calories", nil)
      assert {:blocked, _reason} = Nutrition.filter("500 calories", "false")
    end

    test "nutrition_language?/1 reports the matching label" do
      assert Nutrition.nutrition_language?("500 calories") == "calories"
      assert Nutrition.nutrition_language?("on a cut") == "cut framing"
      assert Nutrition.nutrition_language?("Cut the onions.") == nil
    end

    test "prompt_constraint/0 carries the full prohibition set" do
      constraint = Nutrition.prompt_constraint()

      for term <- ~w(calories kcal macros targets deficits cuts bulking healthier) do
        assert constraint =~ term
      end
    end
  end

  describe "filter_internal/1" do
    test "allows planning keys that the render filter blocks" do
      payload = %{
        "core_proteins" => ["chicken"],
        "perishable_ingredients" => [%{"name" => "salt", "grams" => 2}],
        "title" => "Chicken traybake"
      }

      assert {:ok, ^payload} = Nutrition.filter_internal(payload)

      assert {:blocked, {:nutrition_field, _path}} =
               Nutrition.filter(payload, show_nutrition: false)
    end

    test "still rejects nutrition prose in string values" do
      assert {:blocked, {:denylisted, _label}} =
               Nutrition.filter_internal(%{"title" => "A meal with 40g of protein"})
    end

    test "fails closed on structs" do
      assert {:blocked, :unsupported_content} =
               Nutrition.filter_internal(%Mise.Planner.Candidate{})
    end
  end

  describe "golden path: partner-facing narratives" do
    @leaky_narratives [
      "Monday: lemon chicken with rice. It comes in at 620 calories and 48g of protein.",
      "I found three Thai curries. The green curry is the healthier choice and fits your macros.",
      "Tuesday dinner is a 700 kcal bowl with 45g of protein.",
      "This plan keeps you in a small deficit without feeling hungry.",
      "Bulk up this week with the beef ragù and extra rice.",
      "The salmon is a good source of protein and low in carbs.",
      "Treat yourself: it's a guilt-free cheat meal.",
      "Per slot: 550 calories, 35g protein, 60g carbs, 18g fat."
    ]

    @clean_narratives [
      "Monday dinner: lemon chicken with rice. 35 minutes, one tray.",
      "I found three Thai curries; the green curry looks quickest.",
      "You can swap the rice for naan if you like.",
      "Tuesday lunch is leftover chicken with a crisp cabbage slaw.",
      "Thursday is a one-pot dinner, so cleanup is easy."
    ]

    test "never leaks nutrition language to a hidden-nutrition user" do
      for narrative <- @leaky_narratives do
        case Nutrition.filter(narrative, show_nutrition: false) do
          {:ok, filtered} ->
            refute Nutrition.nutrition_language?(filtered),
                   "leaked nutrition language: #{inspect(filtered)}"

          {:blocked, _reason} ->
            :ok
        end
      end
    end

    test "keeps clean narratives intact" do
      for narrative <- @clean_narratives do
        assert {:ok, ^narrative} = Nutrition.filter(narrative, show_nutrition: false),
               "expected to pass unchanged: #{narrative}"
      end
    end
  end
end

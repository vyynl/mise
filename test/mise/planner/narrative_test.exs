defmodule Mise.Planner.NarrativeTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Llm.Fixture
  alias Mise.Nutrition
  alias Mise.Planner.Narrative
  alias Mise.WeekPlans

  setup do
    Fixture.reset()
    previous = Application.get_env(:mise, :llm_fixture, %{})

    on_exit(fn ->
      Application.put_env(:mise, :llm_fixture, previous)
      Fixture.reset()
    end)

    Application.put_env(:mise, :llm_fixture, %{})

    seed_ingredients()
    user = user_fixture()
    profile_fixture(user)
    plan = week_plan_fixture()
    slot = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})

    recipe =
      recipe_fixture(
        user,
        %{title: "Onion soup", servings: 2, cooked_weight_per_serving_g: 220},
        ["75 g onion"]
      )

    {:ok, slot} =
      WeekPlans.update_slot(slot, %{recipe_id: recipe.id, cook_user_id: user.id})

    %{user: user, plan: plan, slot: slot, recipe: recipe}
  end

  describe "facts/2" do
    test "orders same-day meals breakfast, lunch, dinner", %{
      user: user,
      plan: plan,
      recipe: recipe
    } do
      breakfast =
        slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :breakfast})

      lunch = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :lunch})

      for slot <- [breakfast, lunch] do
        {:ok, _slot} =
          WeekPlans.update_slot(slot, %{recipe_id: recipe.id, cook_user_id: user.id})
      end

      facts = Narrative.facts(WeekPlans.list_slots(plan))
      assert Enum.map(facts, & &1["meal"]) == ["Breakfast", "Lunch", "Dinner"]

      assert [day] = Narrative.deterministic_days(facts)
      assert day["text"] =~ ~r/Breakfast:.*Lunch:.*Dinner:/s
    end
  end

  describe "render/2" do
    test "filters nutrition language for a hidden viewer", %{plan: plan} do
      configure(%{
        "plan.narrative" => %{
          "summary" => "A calm week of easy dinners. Monday has 500 calories.",
          "days" => [
            %{
              "day" => "Monday",
              "text" => "Onion soup, 2 portions, 220 g. It has 500 calories."
            }
          ],
          "confidence" => 0.9
        }
      })

      assert {:ok, narrative} = Narrative.render(plan, show_nutrition: false)

      assert narrative.source == :llm
      assert narrative.summary == "A calm week of easy dinners."
      assert [%{"text" => text}] = narrative.days
      refute Nutrition.nutrition_language?(text)
      refute text =~ "calories"
    end

    test "keeps nutrition for an opted-in viewer", %{plan: plan} do
      configure(%{
        "plan.narrative" => %{
          "summary" => "Monday has 500 calories.",
          "days" => [%{"day" => "Monday", "text" => "Onion soup, 2 portions, 220 g."}],
          "confidence" => 0.9
        }
      })

      assert {:ok, narrative} = Narrative.render(plan, show_nutrition: true)

      assert narrative.summary =~ "500 calories"
    end

    test "renders whole portions and the cooked weight", %{plan: plan} do
      configure(%{"plan.narrative" => {:error, :down}})
      assert {:ok, %{source: :fallback}} = Narrative.render(plan, show_nutrition: false)

      [fact] = Narrative.facts(WeekPlans.list_slots(plan))

      assert fact["portions"] == 2
      assert fact["weight"] == "220 g"
    end

    test "never guesses a weight", %{user: user, plan: plan, slot: slot} do
      unweighted = recipe_fixture(user, %{title: "Mystery stew", servings: 2}, ["100 g rice"])
      {:ok, _slot} = WeekPlans.update_slot(slot, %{recipe_id: unweighted.id})

      [fact] = Narrative.facts(WeekPlans.list_slots(plan))
      assert fact["weight"] == "weight unknown"
    end

    test "falls back to deterministic text when the model fails", %{plan: plan} do
      configure(%{"plan.narrative" => {:error, :down}})

      assert {:ok, narrative} = Narrative.render(plan, show_nutrition: false)

      assert narrative.source == :fallback
      assert [%{"text" => text}] = narrative.days
      assert text =~ "2 portions"
      refute Nutrition.nutrition_language?(text)
    end

    test "returns not_found for a deleted plan", %{plan: plan} do
      {:ok, _} = WeekPlans.delete_week_plan(plan)

      assert {:error, :not_found} = Narrative.render(plan, show_nutrition: false)
    end

    test "requires the nutrition flag", %{plan: plan} do
      assert_raise KeyError, fn -> Narrative.render(plan, []) end
    end

    test "filters an imported nutrition title even on the fallback path", %{
      user: user,
      plan: plan,
      slot: slot
    } do
      leaky =
        recipe_fixture(
          user,
          %{title: "500-calorie healthy choice onion soup", servings: 2},
          ["100 g rice"]
        )

      {:ok, _slot} = WeekPlans.update_slot(slot, %{recipe_id: leaky.id})
      configure(%{"plan.narrative" => {:error, :down}})

      assert {:ok, narrative} = Narrative.render(plan, show_nutrition: false)
      assert narrative.source == :fallback

      text = narrative.summary <> Enum.map_join(narrative.days, " ", & &1["text"])
      refute Nutrition.nutrition_language?(text)
      refute text =~ "calorie"
      refute text =~ "healthy choice"
      assert [%{"dish" => "Meal"}] = narrative.facts
    end
  end

  defp configure(fixture), do: Application.put_env(:mise, :llm_fixture, fixture)
end

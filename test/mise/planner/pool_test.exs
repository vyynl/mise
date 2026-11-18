defmodule Mise.Planner.PoolTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Llm.Fixture
  alias Mise.Planner.Pool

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
    profile = profile_fixture(user)
    plan = week_plan_fixture()
    slot = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})

    recipe =
      recipe_fixture(user, %{title: "Chicken traybake", servings: 2}, ["400 g chicken breast"])

    %{user: user, profile: profile, plan: plan, slot: slot, recipe: recipe}
  end

  describe "build/2" do
    test "tags local recipes with the model's planning metadata", %{
      plan: plan,
      slot: slot,
      profile: profile,
      recipe: recipe
    } do
      configure(%{
        "plan.pool" => %{
          "candidates" => [
            %{
              "recipe_id" => recipe.id,
              "title" => "Chicken traybake",
              "role" => "entree",
              "cuisine" => "British",
              "est_skill_required" => 2,
              "est_time_minutes" => 40,
              "core_proteins" => ["chicken"],
              "perishable_ingredients" => [
                %{"name" => "chicken breast", "unit" => "pack", "grams" => 400}
              ]
            }
          ],
          "discovered" => ["Miso noodles"],
          "confidence" => 0.85
        }
      })

      assert {:ok, pool} =
               Pool.build(plan,
                 recipes: [recipe],
                 slots: [slot],
                 profiles: [profile],
                 show_nutrition: false
               )

      assert pool.source == :llm
      assert pool.discovered == ["Miso noodles"]

      candidate = Enum.find(pool.candidates, &(&1.source == :llm))
      assert candidate.recipe_id == recipe.id
      assert candidate.source == :llm
      assert candidate.cuisine == "British"
      assert candidate.est_skill_required == 2
      assert candidate.est_time_minutes == 40
      assert candidate.core_proteins == ["chicken"]

      assert Enum.any?(
               pool.candidates,
               &(&1.source == :needs_import and &1.title == "Miso noodles")
             )
    end

    test "falls back to the catalog when the model fails", %{
      plan: plan,
      slot: slot,
      profile: profile,
      recipe: recipe
    } do
      configure(%{"plan.pool" => {:error, :down}})

      assert {:ok, pool} =
               Pool.build(plan,
                 recipes: [recipe],
                 slots: [slot],
                 profiles: [profile],
                 show_nutrition: false
               )

      assert pool.source == :catalog
      assert pool.fallback == {:error, :down}
      assert [candidate] = pool.candidates
      assert candidate.source == :catalog
      assert candidate.est_time_minutes == 0
    end

    test "drops unknown recipe ids and still includes the catalog", %{
      plan: plan,
      slot: slot,
      profile: profile,
      recipe: recipe
    } do
      configure(%{
        "plan.pool" => %{
          "candidates" => [
            %{
              "recipe_id" => 999_999,
              "title" => "Ghost",
              "role" => "entree",
              "est_skill_required" => 1,
              "est_time_minutes" => 10
            }
          ],
          "discovered" => [],
          "confidence" => 0.9
        }
      })

      assert {:ok, pool} =
               Pool.build(plan,
                 recipes: [recipe],
                 slots: [slot],
                 profiles: [profile],
                 show_nutrition: false
               )

      assert [%{recipe_id: recipe_id, source: :catalog}] = pool.candidates
      assert recipe_id == recipe.id
    end
  end

  defp configure(fixture), do: Application.put_env(:mise, :llm_fixture, fixture)
end

defmodule Mise.Planner.SolverTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Planner.Solver
  alias Mise.Planner.Waste
  alias Mise.WeekPlans

  setup do
    seed_ingredients()
    user = user_fixture()
    profile = profile_fixture(user)
    plan = week_plan_fixture()
    %{user: user, profile: profile, plan: plan}
  end

  describe "perishable partials" do
    test "prefers two recipes that share a whole onion over a wasteful pairing", %{
      user: user,
      plan: plan
    } do
      tart = recipe_fixture(user, %{title: "Onion tart", servings: 1}, ["75 g onion"])
      soup = recipe_fixture(user, %{title: "Onion soup", servings: 1}, ["75 g onion"])

      cabbage =
        recipe_fixture(user, %{title: "Cabbage stew", servings: 1}, [
          "75 g onion",
          "225 g cabbage"
        ])

      slots = [
        slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner}),
        slot_fixture(plan, user, %{date: Date.add(plan.week_start_date, 1), slot_type: :dinner})
      ]

      candidates = [
        candidate_fixture(cabbage),
        candidate_fixture(tart),
        candidate_fixture(soup)
      ]

      selection = Solver.solve(slots, candidates, preferred_limit: 3)
      selected = selected_recipe_ids(selection)

      assert Enum.sort(selected) == Enum.sort([tart.id, soup.id])
      assert selection.audit.waste_g == 0
      assert selection.audit.blocking == []
    end

    test "uses the whole cabbage across two recipes", %{user: user, plan: plan} do
      quarter = recipe_fixture(user, %{title: "Cabbage slaw", servings: 1}, ["225 g cabbage"])

      remainder =
        recipe_fixture(user, %{title: "Cabbage soup", servings: 1}, ["675 g cabbage"])

      slots = [
        slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner}),
        slot_fixture(plan, user, %{date: Date.add(plan.week_start_date, 1), slot_type: :dinner})
      ]

      candidates = [candidate_fixture(quarter), candidate_fixture(remainder)]
      selection = Solver.solve(slots, candidates, preferred_limit: 2)

      assert Enum.sort(selected_recipe_ids(selection)) == Enum.sort([quarter.id, remainder.id])
      assert selection.audit.waste_g == 0
    end

    test "a single quarter-cabbage recipe still leaves a partial", %{user: user, plan: plan} do
      quarter = recipe_fixture(user, %{title: "Cabbage slaw", servings: 1}, ["225 g cabbage"])
      slot = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})

      selection = Solver.solve([slot], [candidate_fixture(quarter)], preferred_limit: 1)

      assert selection.audit.waste_g == 675
      assert [%Waste.Entry{kind: :perishable_partial}] = selection.audit.blocking
    end

    test "uses a whole herb bunch across two recipes", %{user: user, plan: plan} do
      first = recipe_fixture(user, %{title: "Basil pasta", servings: 1}, ["10 g basil"])
      second = recipe_fixture(user, %{title: "Basil chicken", servings: 1}, ["20 g basil"])

      slots = [
        slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner}),
        slot_fixture(plan, user, %{date: Date.add(plan.week_start_date, 1), slot_type: :dinner})
      ]

      selection =
        Solver.solve(slots, [candidate_fixture(first), candidate_fixture(second)],
          preferred_limit: 2
        )

      assert selection.audit.waste_g == 0
      assert Enum.sort(selected_recipe_ids(selection)) == Enum.sort([first.id, second.id])
    end
  end

  describe "batch surplus" do
    test "a single eater with a two-serving batch has unclaimed surplus", %{
      user: user,
      plan: plan
    } do
      recipe =
        recipe_fixture(user, %{servings: 2, meal_lunch: true, meal_dinner: true}, ["100 g rice"])

      slot = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})

      selection = Solver.solve([slot], [candidate_fixture(recipe)], preferred_limit: 1)

      assert selection.audit.surplus_portions == 1
      assert [%Waste.Entry{kind: :batch_surplus}] = selection.audit.blocking
    end

    test "a later meal becomes a leftover consumer instead of cooking again", %{
      user: user,
      plan: plan
    } do
      recipe =
        recipe_fixture(user, %{servings: 2, meal_lunch: true, meal_dinner: true}, ["100 g rice"])

      dinner = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})

      lunch =
        slot_fixture(plan, user, %{
          date: Date.add(plan.week_start_date, 1),
          slot_type: :lunch
        })

      selection = Solver.solve([dinner, lunch], [candidate_fixture(recipe)], preferred_limit: 1)

      assert selection.audit.surplus_portions == 0
      assert selection.audit.blocking == []
      assert selection.blocked_groups == []

      updated = Map.fetch!(selection.slot_updates, lunch.id)
      assert updated.source == :leftover
      assert updated.leftover_of_slot_id == dinner.id
    end

    test "a cook_own eater is never forced onto leftovers", %{
      user: user,
      profile: profile,
      plan: plan
    } do
      {:ok, profile} = Mise.Planning.update_profile(profile, %{leftover_preference: :cook_own})
      assert profile.leftover_preference == :cook_own

      recipe =
        recipe_fixture(user, %{servings: 2, meal_lunch: true, meal_dinner: true}, ["100 g rice"])

      dinner = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})

      lunch =
        slot_fixture(plan, user, %{
          date: Date.add(plan.week_start_date, 1),
          slot_type: :lunch
        })

      selection = Solver.solve([dinner, lunch], [candidate_fixture(recipe)], preferred_limit: 1)

      assert selection.audit.surplus_portions == 2
      updated = Map.get(selection.slot_updates, lunch.id, %{})
      refute Map.get(updated, :source) == :leftover
    end
  end

  describe "re-run with a wider pool" do
    test "retries with the full pool when the preferred recipes waste", %{user: user, plan: plan} do
      wasteful = recipe_fixture(user, %{title: "Cabbage stew", servings: 1}, ["225 g cabbage"])
      tart = recipe_fixture(user, %{title: "Onion tart", servings: 1}, ["75 g onion"])
      soup = recipe_fixture(user, %{title: "Onion soup", servings: 1}, ["75 g onion"])

      slots = [
        slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner}),
        slot_fixture(plan, user, %{date: Date.add(plan.week_start_date, 1), slot_type: :dinner})
      ]

      candidates = [
        candidate_fixture(wasteful),
        candidate_fixture(tart),
        candidate_fixture(soup)
      ]

      selection = Solver.solve(slots, candidates, preferred_limit: 1)

      assert selection.attempts == 2
      assert selection.audit.waste_g == 0
      assert Enum.sort(selected_recipe_ids(selection)) == Enum.sort([tart.id, soup.id])
    end

    test "retries when the preferred pool leaves a group unfilled", %{user: user, plan: plan} do
      dessert =
        recipe_fixture(user, %{title: "Cake", role: :dessert, servings: 1}, ["100 g rice"])

      dinner = recipe_fixture(user, %{title: "Stew", role: :entree, servings: 1}, ["100 g rice"])

      slot = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})

      selection =
        Solver.solve([slot], [candidate_fixture(dessert), candidate_fixture(dinner)],
          preferred_limit: 1
        )

      assert selection.attempts == 2
      assert selection.blocked_groups == []
      assert selected_recipe_ids(selection) == [dinner.id]
    end
  end

  describe "hard filters" do
    test "skips a recipe that needs more skill than the cook has", %{user: user, plan: plan} do
      easy = recipe_fixture(user, %{title: "Easy pasta", servings: 1}, ["100 g rice"])

      hard =
        recipe_fixture(user, %{title: "Hard pasta", servings: 1}, ["100 g rice"])

      slot = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})

      candidates = [
        candidate_fixture(hard, %{est_skill_required: 5}),
        candidate_fixture(easy, %{est_skill_required: 1})
      ]

      selection = Solver.solve([slot], candidates, preferred_limit: 2)
      assert selected_recipe_ids(selection) == [easy.id]
    end

    test "skips a recipe that does not fit the slot role", %{user: user, plan: plan} do
      dessert =
        recipe_fixture(user, %{title: "Cake", role: :dessert, servings: 1}, ["100 g rice"])

      dinner = recipe_fixture(user, %{title: "Stew", role: :entree, servings: 1}, ["100 g rice"])

      slot = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})

      candidates = [candidate_fixture(dessert), candidate_fixture(dinner)]
      selection = Solver.solve([slot], candidates, preferred_limit: 2)

      assert selected_recipe_ids(selection) == [dinner.id]
    end

    test "honours the non-repeat window", %{user: user, profile: profile, plan: plan} do
      recipe = recipe_fixture(user, %{title: "Same dinner", servings: 1}, ["100 g rice"])
      other = recipe_fixture(user, %{title: "Other dinner", servings: 1}, ["100 g rice"])

      assert {:ok, _} =
               Mise.Planning.upsert_variety_tunables(profile, :dinner, %{
                 non_repeat_window_days: 7
               })

      slots = [
        slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner}),
        slot_fixture(plan, user, %{date: Date.add(plan.week_start_date, 1), slot_type: :dinner})
      ]

      candidates = [candidate_fixture(recipe), candidate_fixture(other)]
      selection = Solver.solve(slots, candidates, preferred_limit: 2)

      assert length(Enum.uniq(selected_recipe_ids(selection))) == 2
    end

    test "lets a praised high-rated recipe repeat slightly sooner", %{
      user: user,
      profile: profile,
      plan: plan
    } do
      grain_a =
        ingredient_fixture(%{
          canonical_name: "rating grain a",
          is_perishable: false,
          waste_tracked: false,
          default_unit: "kg",
          default_grams_per_unit: 1000
        })

      grain_b =
        ingredient_fixture(%{
          canonical_name: "rating grain b",
          is_perishable: false,
          waste_tracked: false,
          default_unit: "kg",
          default_grams_per_unit: 1000
        })

      favorite =
        recipe_fixture(user, %{title: "Loved dinner", servings: 1}, [
          "100 g #{grain_a.canonical_name}"
        ])

      other =
        recipe_fixture(user, %{title: "Other dinner", servings: 1}, [
          "100 g #{grain_b.canonical_name}"
        ])

      assert {:ok, _} =
               Mise.Planning.upsert_variety_tunables(profile, :dinner, %{
                 non_repeat_window_days: 7
               })

      slots = [
        slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner}),
        slot_fixture(plan, user, %{date: Date.add(plan.week_start_date, 6), slot_type: :dinner})
      ]

      candidates = [candidate_fixture(favorite), candidate_fixture(other)]

      selection =
        Solver.solve(slots, candidates,
          preferred_limit: 2,
          rating_summaries: %{
            favorite.id => %{count: 1, average: 5.0, praise_count: 1}
          }
        )

      assert selected_recipe_ids(selection) == [favorite.id, favorite.id]
    end

    test "tightens the repeat window for a low-rated recipe", %{
      user: user,
      profile: profile,
      plan: plan
    } do
      disliked = recipe_fixture(user, %{title: "Meh dinner", servings: 1}, ["100 g rice"])
      other = recipe_fixture(user, %{title: "Other dinner", servings: 1}, ["100 g rice"])

      assert {:ok, _} =
               Mise.Planning.upsert_variety_tunables(profile, :dinner, %{
                 non_repeat_window_days: 6
               })

      slots = [
        slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner}),
        slot_fixture(plan, user, %{date: Date.add(plan.week_start_date, 6), slot_type: :dinner})
      ]

      candidates = [candidate_fixture(disliked), candidate_fixture(other)]

      selection =
        Solver.solve(slots, candidates,
          preferred_limit: 2,
          rating_summaries: %{
            disliked.id => %{count: 1, average: 2.0, praise_count: 0}
          }
        )

      assert length(Enum.uniq(selected_recipe_ids(selection))) == 2
    end
  end

  test "respects an existing cook assignment", %{user: eater, plan: plan} do
    cook = user_fixture()
    profile_fixture(cook, %{skill_level: 1})

    {:ok, _profile} =
      Mise.Planning.update_profile(Mise.Planning.get_profile_by_user(eater), %{skill_level: 5})

    recipe = recipe_fixture(eater, %{title: "Hard dinner", servings: 1}, ["100 g rice"])

    slot =
      slot_fixture(plan, eater, %{
        date: plan.week_start_date,
        slot_type: :dinner,
        cook_user_id: cook.id
      })

    selection =
      Solver.solve([slot], [candidate_fixture(recipe, %{est_skill_required: 3})],
        preferred_limit: 1
      )

    assert [%{producer: producer}] = selection.blocked_groups
    assert producer.id == slot.id
    refute Map.has_key?(selection.slot_updates, slot.id)
  end

  test "every leftover link points at a planned producer with a recipe", %{
    user: user,
    plan: plan
  } do
    {:ok, _tunables} =
      Mise.Planning.upsert_variety_tunables(
        Mise.Planning.get_profile_by_user(user),
        :dinner,
        %{non_repeat_window_days: 0}
      )

    recipe = recipe_fixture(user, %{servings: 2}, ["100 g rice"])

    slots =
      for day <- 0..2 do
        slot_fixture(plan, user, %{
          date: Date.add(plan.week_start_date, day),
          slot_type: :dinner
        })
      end

    selection = Solver.solve(slots, [candidate_fixture(recipe)], preferred_limit: 1)
    selected = Map.new(selection.proposed_slots, &{&1.id, &1})
    prep_sessions = Map.new(selection.prep_sessions, &{&1.ref || &1.id, &1})

    leftovers =
      Enum.filter(selection.proposed_slots, &(&1.source == :leftover))

    assert leftovers != []

    for leftover <- leftovers do
      case leftover.prep_session_ref do
        nil ->
          producer = Map.fetch!(selected, leftover.leftover_of_slot_id)
          assert producer.source == :planned
          assert producer.recipe_id == recipe.id

        ref ->
          prep = Map.fetch!(prep_sessions, ref)
          assert prep.recipe_id == recipe.id
      end
    end
  end

  test "does not force a cook_own eater onto a partner's leftovers", %{user: partner, plan: plan} do
    cook_own = user_fixture()
    profile_fixture(cook_own, %{leftover_preference: :cook_own})

    recipe = recipe_fixture(partner, %{servings: 2}, ["100 g rice"])

    partner_slot =
      slot_fixture(plan, partner, %{date: plan.week_start_date, slot_type: :dinner})

    cook_own_slot =
      slot_fixture(plan, cook_own, %{date: plan.week_start_date, slot_type: :dinner})

    selection =
      Solver.solve([partner_slot, cook_own_slot], [candidate_fixture(recipe)], preferred_limit: 1)

    proposed = Map.new(selection.proposed_slots, &{&1.id, &1})

    assert proposed[cook_own_slot.id].source == :planned
    assert proposed[cook_own_slot.id].recipe_id == recipe.id
  end

  test "batch leftovers are not blocked by the non-repeat window", %{
    user: user,
    plan: plan
  } do
    recipe = recipe_fixture(user, %{servings: 3}, ["100 g rice"])

    dinner = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})

    lunch_one =
      slot_fixture(plan, user, %{
        date: Date.add(plan.week_start_date, 1),
        slot_type: :lunch
      })

    lunch_two =
      slot_fixture(plan, user, %{
        date: Date.add(plan.week_start_date, 2),
        slot_type: :lunch
      })

    selection =
      Solver.solve([dinner, lunch_one, lunch_two], [candidate_fixture(recipe)],
        preferred_limit: 1
      )

    assert selection.audit.surplus_portions == 0
    assert Map.fetch!(selection.slot_updates, lunch_one.id).source == :leftover
    assert Map.fetch!(selection.slot_updates, lunch_two.id).source == :leftover
  end

  test "orders meals chronologically across a month boundary", %{user: user} do
    # 2027-08-29 is a Sunday; the planned week crosses into September, where
    # day-of-month ordering disagrees with chronology.
    plan = week_plan_fixture(%{week_start_date: ~D[2027-08-29]})
    recipe = recipe_fixture(user, %{servings: 3}, ["100 g rice"])

    dinner = slot_fixture(plan, user, %{date: ~D[2027-08-30], slot_type: :dinner})

    lunch_one =
      slot_fixture(plan, user, %{date: ~D[2027-08-31], slot_type: :lunch})

    lunch_two =
      slot_fixture(plan, user, %{date: ~D[2027-09-01], slot_type: :lunch})

    selection =
      Solver.solve([dinner, lunch_one, lunch_two], [candidate_fixture(recipe)],
        preferred_limit: 1
      )

    assert selection.audit.surplus_portions == 0
    assert Map.fetch!(selection.slot_updates, lunch_one.id).source == :leftover
    assert Map.fetch!(selection.slot_updates, lunch_two.id).source == :leftover
  end

  test "a leftover never points at a later meal on the same day", %{user: user, plan: plan} do
    recipe = recipe_fixture(user, %{servings: 2}, ["100 g rice"])

    dinner = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})

    lunch = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :lunch})

    selection =
      Solver.solve([dinner, lunch], [candidate_fixture(recipe)], preferred_limit: 1)

    proposed = Map.new(selection.proposed_slots, &{&1.id, &1})

    for leftover <- Enum.filter(selection.proposed_slots, &(&1.source == :leftover)) do
      producer = Map.fetch!(proposed, leftover.leftover_of_slot_id)

      assert Date.compare(producer.date, leftover.date) == :lt or
               (producer.date == leftover.date and
                  Mise.Week.meal_index(producer.slot_type) <=
                    Mise.Week.meal_index(leftover.slot_type))
    end
  end

  test "is deterministic", %{user: user, plan: plan} do
    first = recipe_fixture(user, %{title: "Onion tart", servings: 1}, ["75 g onion"])
    second = recipe_fixture(user, %{title: "Onion soup", servings: 1}, ["75 g onion"])

    slots = [
      slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner}),
      slot_fixture(plan, user, %{date: Date.add(plan.week_start_date, 1), slot_type: :dinner})
    ]

    candidates = [candidate_fixture(first), candidate_fixture(second)]

    one = Solver.solve(slots, candidates, preferred_limit: 2)
    two = Solver.solve(slots, candidates, preferred_limit: 2)

    assert one.slot_updates == two.slot_updates
    assert one.audit == two.audit
  end

  describe "meal tags and snack slots" do
    test "a lunch/dinner recipe is not offered at breakfast", %{user: user, plan: plan} do
      recipe =
        recipe_fixture(user, %{title: "Dinner plate", role: :entree, servings: 1}, ["100 g onion"])

      slot = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :breakfast})

      selection = Solver.solve([slot], [candidate_fixture(recipe)], preferred_limit: 1)

      assert selected_recipe_ids(selection) == []
      assert selection.blocked_groups != []
    end

    test "a snacks-tagged recipe fills a snack slot", %{user: user, plan: plan} do
      recipe =
        recipe_fixture(user, %{title: "Apple and almonds", role: :snack, servings: 1}, [
          "100 g onion"
        ])

      slot = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :snack})

      selection = Solver.solve([slot], [candidate_fixture(recipe)], preferred_limit: 1)

      assert selected_recipe_ids(selection) == [recipe.id]
    end
  end

  describe "assumed intake" do
    setup do
      assert Mise.Week.slot_label(:snack) == "Snacks"
      :ok
    end

    test "a fallback breakfast changes the solver choice", %{plan: plan} do
      user = user_fixture(%{show_nutrition: false})

      profile =
        profile_fixture(user, %{
          goals_opt_in: true,
          goal: :maintain,
          target_kcal: 500,
          target_protein_g: 20,
          target_carbs_g: 50,
          target_fat_g: 20
        })

      ingredient_fixture(%{
        canonical_name: "oats",
        kcal: Decimal.new(300),
        protein_g: Decimal.new(10),
        carbs_g: Decimal.new(50),
        fat_g: Decimal.new(5)
      })

      light = recipe_fixture(user, %{title: "Light oats", servings: 1}, ["100 g oats"])
      heavy = recipe_fixture(user, %{title: "Heavy oats", servings: 1}, ["200 g oats"])

      slots = [slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})]
      candidates = [candidate_fixture(light), candidate_fixture(heavy)]

      without =
        Solver.solve(slots, candidates,
          preferred_limit: 2,
          profiles: [profile],
          recipes: Map.new([light, heavy], &{&1.id, &1})
        )

      {:ok, _row} =
        Mise.Planning.upsert_fallback_meal(profile, :breakfast, %{
          name: "Protein shake",
          kcal: 400,
          protein_g: 20,
          carbs_g: 10,
          fat_g: 5,
          enabled: true
        })

      with_fallback =
        Solver.solve(slots, candidates,
          preferred_limit: 2,
          profiles: [profile],
          recipes: Map.new([light, heavy], &{&1.id, &1})
        )

      assert selected_recipe_ids(without) == [heavy.id]
      assert selected_recipe_ids(with_fallback) == [light.id]
    end

    test "goals off means fallbacks have no effect", %{plan: plan} do
      user = user_fixture()
      profile = profile_fixture(user)
      recipe = recipe_fixture(user, %{title: "Plain oats", servings: 1}, ["100 g onion"])
      slot = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})
      candidates = [candidate_fixture(recipe)]

      without = Solver.solve([slot], candidates, preferred_limit: 1, profiles: [profile])

      {:ok, _row} =
        Mise.Planning.upsert_fallback_meal(profile, :breakfast, %{
          name: "Shake",
          kcal: 900,
          protein_g: 60,
          carbs_g: 10,
          fat_g: 5,
          enabled: true
        })

      with_fallback = Solver.solve([slot], candidates, preferred_limit: 1, profiles: [profile])

      assert selected_recipe_ids(without) == selected_recipe_ids(with_fallback)
    end
  end

  describe "prep sessions and active minutes" do
    test "Sunday prep feeds Monday through Wednesday lunch", %{user: user} do
      week_start = week_start_fixture(3)

      plan = week_plan_fixture(%{week_start_date: week_start})

      recipe =
        recipe_fixture(
          user,
          %{
            title: "Sunday lunch prep",
            role: :entree,
            servings: 3,
            active_minutes: 20,
            prep_minutes: 10,
            cook_minutes: 20,
            meal_lunch: true
          },
          ["100 g rice"]
        )

      slots =
        for offset <- 1..3 do
          slot_fixture(plan, user, %{
            date: Date.add(week_start, offset),
            slot_type: :lunch
          })
        end

      selection = Solver.solve(slots, [candidate_fixture(recipe)], preferred_limit: 1)

      assert [prep] = selection.prep_sessions
      assert prep.date == week_start
      assert prep.recipe_id == recipe.id
      assert prep.batch_size == 1
      assert prep.label == "Lunch prep"

      for slot <- slots do
        update = Map.fetch!(selection.slot_updates, slot.id)
        assert update.source == :leftover
        assert update.prep_session_ref == prep.ref
        assert is_nil(Map.get(update, :recipe_id))
        assert is_nil(Map.get(update, :leftover_of_slot_id))
      end

      assert selection.audit.blocking == []
      assert selection.audit.surplus_portions == 0
      assert selection.active_minutes == 20
      assert selection.elapsed_minutes == 30
    end

    test "does not re-apply an existing prep session or duplicate it", %{user: user} do
      week_start = week_start_fixture(7)
      plan = week_plan_fixture(%{week_start_date: week_start})

      recipe =
        recipe_fixture(user, %{title: "Existing prep", servings: 2, active_minutes: 10}, [
          "100 g rice"
        ])

      prep =
        prep_session_fixture(plan, user, %{
          recipe_id: recipe.id,
          cook_user_id: user.id,
          batch_size: 1
        })

      for offset <- 1..2 do
        slot_fixture(plan, user, %{
          date: Date.add(week_start, offset),
          slot_type: :lunch,
          source: :leftover,
          prep_session_id: prep.id
        })
      end

      planned =
        slot_fixture(plan, user, %{date: Date.add(week_start, 3), slot_type: :lunch})

      other =
        recipe_fixture(
          user,
          %{title: "Wednesday lunch", servings: 1, active_minutes: 10, meal_lunch: true},
          [
            "100 g rice"
          ]
        )

      slots = WeekPlans.list_slots(plan)

      selection =
        Solver.solve(slots, [candidate_fixture(other, %{est_active_minutes: 10})],
          preferred_limit: 1,
          prep_sessions: [prep]
        )

      assert selection.prep_sessions == []
      assert selection.prep_session_deletions == []

      assert {:ok, _} =
               WeekPlans.apply_plan(
                 plan.id,
                 selection.slot_updates,
                 selection.prep_sessions,
                 selection.prep_session_deletions
               )

      assert [only] = WeekPlans.list_prep_sessions(plan)
      assert only.id == prep.id
      assert WeekPlans.get_slot(planned.id).recipe_id == other.id
    end

    test "deletes an existing prep session the solver drops", %{user: user} do
      week_start = week_start_fixture(8)
      plan = week_plan_fixture(%{week_start_date: week_start})

      recipe =
        recipe_fixture(user, %{title: "Orphan prep", servings: 2, active_minutes: 10}, [
          "100 g rice"
        ])

      prep =
        prep_session_fixture(plan, user, %{
          recipe_id: recipe.id,
          cook_user_id: user.id,
          batch_size: 1
        })

      planned =
        slot_fixture(plan, user, %{date: Date.add(week_start, 1), slot_type: :dinner})

      selection =
        Solver.solve([planned], [candidate_fixture(recipe, %{est_active_minutes: 10})],
          preferred_limit: 1,
          prep_sessions: [prep]
        )

      assert selection.prep_session_deletions == [prep.id]

      assert {:ok, _} =
               WeekPlans.apply_plan(
                 plan.id,
                 selection.slot_updates,
                 selection.prep_sessions,
                 selection.prep_session_deletions
               )

      assert WeekPlans.list_prep_sessions(plan) == []
    end

    test "proposes prep on a fully populated week", %{user: user} do
      {:ok, _} =
        Mise.Planning.upsert_variety_tunables(
          Mise.Planning.get_profile_by_user(user),
          :lunch,
          %{non_repeat_window_days: 0}
        )

      week_start = week_start_fixture(9)
      plan = week_plan_fixture(%{week_start_date: week_start})

      recipe =
        recipe_fixture(
          user,
          %{
            title: "Daily prep",
            role: :entree,
            servings: 1,
            active_minutes: 10,
            meal_lunch: true
          },
          [
            "100 g rice"
          ]
        )

      slots =
        for offset <- 0..6 do
          slot_fixture(plan, user, %{
            date: Date.add(week_start, offset),
            slot_type: :lunch
          })
        end

      selection =
        Solver.solve(slots, [candidate_fixture(recipe, %{est_active_minutes: 10})],
          preferred_limit: 1
        )

      assert selection.prep_sessions != []
      assert Enum.any?(selection.prep_sessions, &(&1.date == week_start))
    end

    test "an existing over-budget prep does not block unrelated days", %{
      user: user,
      profile: profile
    } do
      budgets = Map.new(Mise.Week.days(), fn day -> {day, if(day == "sun", do: 10, else: 45)} end)
      {:ok, _} = Mise.Planning.update_profile(profile, %{time_budget_minutes: budgets})

      week_start = week_start_fixture(10)
      plan = week_plan_fixture(%{week_start_date: week_start})

      recipe =
        recipe_fixture(user, %{title: "Over-budget prep", servings: 3, active_minutes: 20}, [
          "100 g rice"
        ])

      prep =
        prep_session_fixture(plan, user, %{
          recipe_id: recipe.id,
          cook_user_id: user.id,
          batch_size: 1,
          active_minutes: 100
        })

      monday =
        slot_fixture(plan, user, %{
          date: Date.add(week_start, 1),
          slot_type: :lunch,
          source: :leftover,
          prep_session_id: prep.id
        })

      tuesday =
        slot_fixture(plan, user, %{date: Date.add(week_start, 2), slot_type: :dinner})

      selection =
        Solver.solve(
          [monday, tuesday],
          [candidate_fixture(recipe, %{est_active_minutes: 10})],
          preferred_limit: 1,
          prep_sessions: [prep]
        )

      assert Map.fetch!(selection.slot_updates, tuesday.id).recipe_id == recipe.id
    end

    test "max_minutes caps, rather than raises, a weekday budget", %{
      user: user,
      profile: profile
    } do
      budgets = Map.new(Mise.Week.days(), fn day -> {day, if(day == "mon", do: 10, else: 45)} end)
      {:ok, _} = Mise.Planning.update_profile(profile, %{time_budget_minutes: budgets})

      week_start = week_start_fixture(11)
      plan = week_plan_fixture(%{week_start_date: week_start})

      recipe =
        recipe_fixture(user, %{title: "Too long for Monday", servings: 1, active_minutes: 20}, [
          "100 g rice"
        ])

      monday =
        slot_fixture(plan, user, %{date: Date.add(week_start, 1), slot_type: :dinner})

      selection =
        Solver.solve([monday], [candidate_fixture(recipe, %{est_active_minutes: 20})],
          preferred_limit: 1,
          max_minutes: 30
        )

      refute Map.has_key?(selection.slot_updates, monday.id)
      assert selection.blocked_groups != []
    end

    test "dinner budget constrains only dinner slots", %{
      user: user,
      profile: profile
    } do
      budgets =
        Map.new(Mise.Week.days(), fn day -> {day, if(day == "tue", do: 30, else: 0)} end)

      {:ok, _profile} =
        Mise.Planning.update_profile(profile, %{
          leftover_preference: :cook_own,
          time_budget_minutes: budgets
        })

      week_start = week_start_fixture(4)
      plan = week_plan_fixture(%{week_start_date: week_start})

      recipe =
        recipe_fixture(
          user,
          %{
            title: "Long dinner",
            servings: 1,
            active_minutes: 40,
            prep_minutes: 5,
            cook_minutes: 35,
            meal_lunch: true
          },
          ["100 g rice"]
        )

      lunch =
        slot_fixture(plan, user, %{date: Date.add(week_start, 2), slot_type: :lunch})

      dinner =
        slot_fixture(plan, user, %{date: Date.add(week_start, 2), slot_type: :dinner})

      selection =
        Solver.solve([lunch, dinner], [candidate_fixture(recipe, %{est_active_minutes: 40})],
          preferred_limit: 1
        )

      lunch_update = Map.fetch!(selection.slot_updates, lunch.id)
      assert lunch_update.recipe_id == recipe.id
      assert lunch_update.cook_user_id
      refute Map.has_key?(selection.slot_updates, dinner.id)

      assert Enum.any?(selection.blocked_groups, fn group ->
               Enum.any?(group.members, &(&1.id == dinner.id))
             end)
    end

    test "a batch's active time is counted once per batch, not per eater", %{user: user} do
      week_start = week_start_fixture(5)
      plan = week_plan_fixture(%{week_start_date: week_start})

      recipe =
        recipe_fixture(
          user,
          %{
            title: "Single-portion prep",
            servings: 1,
            active_minutes: 15,
            prep_minutes: 10,
            cook_minutes: 20,
            meal_lunch: true
          },
          ["100 g rice"]
        )

      slots =
        for offset <- 1..3 do
          slot_fixture(plan, user, %{
            date: Date.add(week_start, offset),
            slot_type: :lunch
          })
        end

      selection = Solver.solve(slots, [candidate_fixture(recipe)], preferred_limit: 1)

      assert [prep] = selection.prep_sessions
      assert prep.batch_size == 3
      assert selection.active_minutes == 45
      assert selection.elapsed_minutes == 90
      assert selection.audit.surplus_portions == 0
    end

    test "goals scoring counts prep consumers as eating the prep recipe" do
      user = user_fixture(%{show_nutrition: false})

      profile =
        profile_fixture(user, %{
          goals_opt_in: true,
          goal: :maintain,
          target_kcal: 600,
          target_protein_g: 30,
          target_carbs_g: 60,
          target_fat_g: 20
        })

      ingredient_fixture(%{
        canonical_name: "goal oats",
        kcal: Decimal.new(100),
        protein_g: Decimal.new(5),
        carbs_g: Decimal.new(10),
        fat_g: Decimal.new(2),
        is_perishable: false
      })

      low =
        recipe_fixture(
          user,
          %{title: "Low protein prep", servings: 1, active_minutes: 10, meal_lunch: true},
          [
            "100 g goal oats"
          ]
        )

      high =
        recipe_fixture(
          user,
          %{title: "High protein prep", servings: 1, active_minutes: 10, meal_lunch: true},
          [
            "200 g goal oats"
          ]
        )

      week_start = week_start_fixture(6)
      plan = week_plan_fixture(%{week_start_date: week_start})

      slots =
        for offset <- 1..3 do
          slot_fixture(plan, user, %{
            date: Date.add(week_start, offset),
            slot_type: :lunch
          })
        end

      selection =
        Solver.solve(slots, [candidate_fixture(low), candidate_fixture(high)],
          preferred_limit: 2,
          profiles: [profile],
          recipes: Map.new([low, high], &{&1.id, &1})
        )

      assert [prep] = selection.prep_sessions
      assert prep.recipe_id == high.id

      for slot <- slots do
        update = Map.fetch!(selection.slot_updates, slot.id)
        assert update.prep_session_ref == prep.ref
      end
    end
  end

  defp selected_recipe_ids(selection) do
    selection.slot_updates
    |> Enum.map(fn {_id, changes} -> Map.get(changes, :recipe_id) end)
    |> Enum.reject(&is_nil/1)
  end
end

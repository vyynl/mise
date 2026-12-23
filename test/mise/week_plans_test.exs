defmodule Mise.WeekPlansTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Planning
  alias Mise.Recipes
  alias Mise.Week
  alias Mise.WeekPlans

  setup do
    %{user: user_fixture()}
  end

  describe "schedule_recipe" do
    test "creates a locked slot in a new week plan and refuses past dates", %{user: user} do
      recipe = recipe_fixture(user, %{servings: 1}, ["1 each onion"])
      date = Date.add(Date.utc_today(), 1)

      assert {:ok, slot} = WeekPlans.schedule_recipe(recipe.id, date, :dinner, user)
      assert slot.locked
      assert slot.recipe_id == recipe.id
      assert slot.user_id == user.id
      assert slot.cook_user_id == user.id
      assert slot.date == date
      assert WeekPlans.get_week_plan(slot.week_plan_id).week_start_date == Week.start(date)

      past = Date.add(Date.utc_today(), -1)
      assert {:error, :past_date} = WeekPlans.schedule_recipe(recipe.id, past, :dinner, user)
    end

    test "overwrites the recipe on an existing slot", %{user: user} do
      first = recipe_fixture(user, %{title: "First plan meal", servings: 1}, [])
      second = recipe_fixture(user, %{title: "Second plan meal", servings: 1}, [])
      date = week_start_fixture(1)
      plan = week_plan_fixture(%{week_start_date: date})

      slot =
        slot_fixture(plan, user, %{
          date: date,
          slot_type: :dinner,
          recipe_id: first.id,
          cook_user_id: user.id
        })

      assert {:ok, updated} = WeekPlans.schedule_recipe(second.id, date, :dinner, user)
      assert updated.id == slot.id
      assert updated.recipe_id == second.id
      assert updated.locked
      assert length(WeekPlans.list_slots(plan)) == 1
    end
  end

  describe "week plans" do
    test "requires a Sunday", %{user: _user} do
      tuesday = Date.add(week_start_fixture(1), 1)

      assert {:error, changeset} =
               WeekPlans.create_week_plan(%{week_start_date: tuesday})

      assert errors_on(changeset).week_start_date
    end

    test "is unique per week start", %{user: _user} do
      week_start = week_start_fixture(1)
      assert {:ok, _plan} = WeekPlans.create_week_plan(%{week_start_date: week_start})
      assert {:error, changeset} = WeekPlans.create_week_plan(%{week_start_date: week_start})
      assert errors_on(changeset).week_start_date
    end

    test "ensure_week normalizes any date to its Sunday and is idempotent", %{user: user} do
      profile_fixture(user, %{availability: availability(%{"mon" => ["dinner"]})})

      monday = week_start_fixture(1)
      wednesday = Date.add(monday, 2)

      assert {:ok, plan} = WeekPlans.ensure_week(wednesday)
      assert plan.week_start_date == monday
      assert length(plan.slots) == 1

      assert {:ok, again} = WeekPlans.ensure_week(Date.add(monday, 5))
      assert again.id == plan.id
      assert length(WeekPlans.list_slots(again)) == 1
    end

    test "generates one slot per available meal and skips users without profiles", %{
      user: user
    } do
      profile_fixture(user, %{
        availability: availability(%{"mon" => ["dinner"], "tue" => ["lunch"]})
      })

      _unprofiled = user_fixture()

      assert {:ok, plan} = WeekPlans.ensure_week(week_start_fixture(1))
      slots = WeekPlans.list_slots(plan)

      assert length(slots) == 2
      assert Enum.all?(slots, &(&1.user_id == user.id))
      assert Enum.all?(slots, &(&1.source == :planned))
      assert Enum.all?(slots, &is_nil(&1.cook_user_id))

      dates = Enum.map(slots, & &1.date)
      assert Week.date_for(plan.week_start_date, "mon") in dates
      assert Week.date_for(plan.week_start_date, "tue") in dates
    end

    test "snack slots are generated only when a weekday opts in", %{user: user} do
      profile = profile_fixture(user)

      assert {:ok, default_plan} = WeekPlans.ensure_week(week_start_fixture(1))
      refute Enum.any?(WeekPlans.list_slots(default_plan), &(&1.slot_type == :snack))

      {:ok, _profile} =
        Planning.update_profile(profile, %{
          availability: availability(%{"mon" => ["breakfast", "lunch", "dinner", "snack"]})
        })

      assert {:ok, plan} = WeekPlans.ensure_week(week_start_fixture(2))
      snacks = Enum.filter(WeekPlans.list_slots(plan), &(&1.slot_type == :snack))

      assert [%{slot_type: :snack}] = snacks
      assert Week.weekday_key(hd(snacks).date) == "mon"
    end

    test "ensure_week_plan creates a plan without generating default slots", %{user: user} do
      profile_fixture(user)
      monday = week_start_fixture(1)

      assert {:ok, plan} = WeekPlans.ensure_week_plan(monday)
      assert plan.week_start_date == monday
      assert WeekPlans.list_slots(plan) == []
    end

    test "ensure_slots inserts the selection and prunes empty unselected slots", %{user: user} do
      profile_fixture(user)
      monday = week_start_fixture(1)
      assert {:ok, plan} = WeekPlans.ensure_week_plan(monday)

      dinner = {monday, :dinner, user.id}
      breakfast = {monday, :breakfast, user.id}

      assert {:ok, 2} = WeekPlans.ensure_slots(plan, [dinner, breakfast])
      assert length(WeekPlans.list_slots(plan)) == 2

      assert {:ok, 1} = WeekPlans.ensure_slots(plan, [dinner])
      slots = WeekPlans.list_slots(plan)
      assert [%{slot_type: :dinner}] = slots
    end

    test "adding a profile later adds only the missing slots", %{user: user} do
      monday = week_start_fixture(1)
      profile_fixture(user, %{availability: availability(%{"mon" => ["dinner"]})})
      assert {:ok, plan} = WeekPlans.ensure_week(monday)

      partner = user_fixture()
      profile_fixture(partner, %{availability: availability(%{"mon" => ["dinner"]})})

      assert {:ok, reloaded} = WeekPlans.ensure_week(monday)
      assert reloaded.id == plan.id
      assert length(WeekPlans.list_slots(reloaded)) == 2
    end
  end

  describe "slots" do
    setup %{user: user} do
      week_plan = week_plan_fixture()
      %{week_plan: week_plan, user: user}
    end

    test "must fall inside the plan's week", %{week_plan: plan, user: user} do
      slot = slot_fixture(plan, user)
      outside = Date.add(plan.week_start_date, 7)

      assert {:error, changeset} = WeekPlans.update_slot(slot, %{date: outside})
      assert errors_on(changeset).date
    end

    test "skip clears the cook, recipe and leftover link", %{week_plan: plan, user: user} do
      {:ok, recipe} = Recipes.create_recipe(%{title: "Soup", servings: 2}, user)
      slot = slot_fixture(plan, user)

      {:ok, assigned} =
        WeekPlans.update_slot(slot, %{cook_user_id: user.id, recipe_id: recipe.id})

      assert assigned.cook_user_id == user.id
      assert assigned.recipe_id == recipe.id

      assert {:ok, skipped} = WeekPlans.update_slot(assigned, %{source: :skip})
      assert skipped.source == :skip
      assert is_nil(skipped.cook_user_id)
      assert is_nil(skipped.recipe_id)
      assert is_nil(skipped.leftover_of_slot_id)
    end

    test "leftover requires a source slot", %{week_plan: plan, user: user} do
      slot = slot_fixture(plan, user, %{date: Date.add(plan.week_start_date, 1)})

      assert {:error, changeset} = WeekPlans.update_slot(slot, %{source: :leftover})
      assert errors_on(changeset).leftover_of_slot_id
    end

    test "leftover points at an earlier slot in the same week", %{week_plan: plan, user: user} do
      producer = slot_fixture(plan, user)

      lunch =
        slot_fixture(plan, user, %{date: Date.add(plan.week_start_date, 1), slot_type: :lunch})

      assert {:ok, leftover} =
               WeekPlans.update_slot(lunch, %{
                 source: :leftover,
                 leftover_of_slot_id: producer.id,
                 batch_size: 2
               })

      assert leftover.leftover_of_slot_id == producer.id
      assert leftover.batch_size == 2
    end

    test "leftover cannot point at itself, the future, or another week", %{
      week_plan: plan,
      user: user
    } do
      slot = slot_fixture(plan, user, %{date: Date.add(plan.week_start_date, 2)})
      later = slot_fixture(plan, user, %{date: Date.add(plan.week_start_date, 3)})
      other_plan = week_plan_fixture(%{week_start_date: week_start_fixture(2)})

      other_user = user_fixture()
      foreign = slot_fixture(other_plan, other_user, %{date: other_plan.week_start_date})

      assert {:error, changeset} =
               WeekPlans.update_slot(slot, %{
                 source: :leftover,
                 leftover_of_slot_id: slot.id
               })

      assert errors_on(changeset).leftover_of_slot_id

      assert {:error, changeset} =
               WeekPlans.update_slot(slot, %{
                 source: :leftover,
                 leftover_of_slot_id: later.id
               })

      assert errors_on(changeset).leftover_of_slot_id

      assert {:error, changeset} =
               WeekPlans.update_slot(slot, %{
                 source: :leftover,
                 leftover_of_slot_id: foreign.id
               })

      assert errors_on(changeset).leftover_of_slot_id
    end

    test "leftover cannot come from a later meal on the same day", %{
      week_plan: plan,
      user: user
    } do
      dinner = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})
      lunch = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :lunch})

      assert {:error, changeset} =
               WeekPlans.update_slot(lunch, %{
                 source: :leftover,
                 leftover_of_slot_id: dinner.id
               })

      assert errors_on(changeset).leftover_of_slot_id

      # The same meal may feed another eater, and an earlier meal may feed a later one.
      partner = user_fixture()

      partner_lunch =
        slot_fixture(plan, partner, %{date: plan.week_start_date, slot_type: :lunch})

      assert {:ok, _leftover} =
               WeekPlans.update_slot(partner_lunch, %{
                 source: :leftover,
                 leftover_of_slot_id: lunch.id
               })
    end

    test "leftover cannot come from a skipped slot", %{week_plan: plan, user: user} do
      producer = slot_fixture(plan, user)
      {:ok, skipped} = WeekPlans.update_slot(producer, %{source: :skip})
      lunch = slot_fixture(plan, user, %{date: Date.add(plan.week_start_date, 1)})

      assert {:error, changeset} =
               WeekPlans.update_slot(lunch, %{source: :leftover, leftover_of_slot_id: skipped.id})

      assert errors_on(changeset).leftover_of_slot_id
    end

    test "a per-week override never mutates profile defaults", %{week_plan: plan, user: user} do
      profile =
        profile_fixture(user, %{availability: availability(%{"mon" => ["dinner"]})})

      slot = slot_fixture(plan, user)

      assert {:ok, updated} =
               WeekPlans.update_slot(slot, %{
                 override_notes: "eating out, skip the cook",
                 cook_user_id: user.id
               })

      assert updated.override_notes == "eating out, skip the cook"

      reloaded = Mise.Planning.get_profile(profile.id)
      assert reloaded.availability["mon"] == ["dinner"]
    end

    test "readiness_blockers lists missing cooks and recipes", %{week_plan: plan, user: user} do
      {:ok, recipe} = Recipes.create_recipe(%{title: "Soup", servings: 2}, user)
      slot = slot_fixture(plan, user)

      reasons =
        plan
        |> WeekPlans.readiness_blockers()
        |> Enum.map(&elem(&1, 1))

      assert :no_cook in reasons
      assert :no_recipe in reasons
      refute WeekPlans.slots_ready?(plan)

      {:ok, _assigned} = WeekPlans.assign_cook(slot, user.id)
      {:ok, _cooked} = WeekPlans.assign_recipe(slot, recipe.id)

      assert WeekPlans.readiness_blockers(plan) == []
      assert WeekPlans.slots_ready?(plan)
    end

    test "rejects an unknown cook or recipe without raising", %{week_plan: plan, user: user} do
      slot = slot_fixture(plan, user)

      assert {:error, changeset} = WeekPlans.update_slot(slot, %{cook_user_id: 999_999})
      assert errors_on(changeset).cook_user_id

      assert {:error, changeset} = WeekPlans.update_slot(slot, %{recipe_id: 999_999})
      assert errors_on(changeset).recipe_id
    end

    test "the week list aggregates slot counts without loading slots", %{
      week_plan: plan,
      user: user
    } do
      profile =
        profile_fixture(user, %{availability: availability(%{"mon" => ["dinner"]})})

      _ = profile
      {:ok, generated} = WeekPlans.ensure_week(week_start_fixture(3))

      summary = Enum.find(WeekPlans.list_week_plans(), &(&1.id == generated.id))
      assert summary.slot_count == 1
      assert summary.unassigned_count == 1

      [slot] = WeekPlans.list_slots(generated)
      {:ok, _} = WeekPlans.assign_cook(slot, user.id)

      updated = Enum.find(WeekPlans.list_week_plans(), &(&1.id == generated.id))
      assert updated.unassigned_count == 0

      # The setup plan is untouched.
      assert Enum.find(WeekPlans.list_week_plans(), &(&1.id == plan.id)).slot_count == 0
    end

    test "authorizes the eater, the cook, and an admin", %{week_plan: plan, user: eater} do
      slot = slot_fixture(plan, eater)
      partner = user_fixture()
      admin = admin_fixture()

      assert :ok = WeekPlans.authorize_slot_edit(slot, eater)
      assert {:error, :forbidden} = WeekPlans.authorize_slot_edit(slot, partner)

      {:ok, cooked} = WeekPlans.update_slot(slot, %{cook_user_id: partner.id})
      assert :ok = WeekPlans.authorize_slot_edit(cooked, partner)
      assert :ok = WeekPlans.authorize_slot_edit(cooked, admin)
    end
  end

  describe "prep sessions" do
    setup %{user: user} do
      plan = week_plan_fixture()
      recipe = recipe_fixture(user, %{title: "Prep soup", servings: 3}, [])

      %{plan: plan, recipe: recipe, user: user, user2: user}
    end

    test "creates a prep session and resolves a consumer's ref atomically", %{
      plan: plan,
      recipe: recipe,
      user: user
    } do
      slot =
        slot_fixture(plan, user, %{date: Date.add(plan.week_start_date, 1), slot_type: :lunch})

      prep_attrs = %{
        ref: "prep:test",
        date: plan.week_start_date,
        cook_user_id: user.id,
        recipe_id: recipe.id,
        label: "Lunch prep",
        batch_size: 1
      }

      assert {:ok, _result} =
               WeekPlans.apply_plan(
                 plan.id,
                 %{
                   slot.id => %{
                     source: :leftover,
                     recipe_id: nil,
                     prep_session_ref: "prep:test"
                   }
                 },
                 [prep_attrs]
               )

      assert [prep] = WeekPlans.list_prep_sessions(plan)
      assert prep.label == "Lunch prep"
      assert prep.recipe_id == recipe.id

      reloaded = WeekPlans.get_slot(slot.id)
      assert reloaded.source == :leftover
      assert reloaded.prep_session_id == prep.id
      assert is_nil(reloaded.leftover_of_slot_id)
      assert WeekPlans.readiness_blockers(plan) == []
    end

    test "a prep session needs a recipe and cook to be ready", %{plan: plan, user: user} do
      prep = prep_session_fixture(plan, user, %{recipe_id: nil, cook_user_id: nil})

      reasons =
        plan
        |> WeekPlans.readiness_blockers()
        |> Enum.map(&elem(&1, 1))

      assert :no_prep_cook in reasons
      assert :no_prep_recipe in reasons
      assert is_nil(prep.recipe_id)
    end

    test "deleting a prep session leaves its consumers as readiness blockers", %{
      plan: plan,
      recipe: recipe,
      user: user
    } do
      prep = prep_session_fixture(plan, user, %{recipe_id: recipe.id, cook_user_id: user.id})

      slot =
        slot_fixture(plan, user, %{
          date: Date.add(plan.week_start_date, 1),
          slot_type: :lunch,
          source: :leftover,
          prep_session_id: prep.id
        })

      assert WeekPlans.readiness_blockers(plan) == []
      assert {:ok, _deleted} = WeekPlans.delete_prep_session(prep)

      assert WeekPlans.get_slot(slot.id).prep_session_id == nil

      assert {_subject, :no_leftover_source} =
               Enum.find(WeekPlans.readiness_blockers(plan), fn {subject, _} ->
                 match?(%Mise.WeekPlans.Slot{id: id} when id == slot.id, subject)
               end)
    end

    test "refuses a prep day after one of its consumers", %{
      plan: plan,
      recipe: recipe,
      user: user
    } do
      prep = prep_session_fixture(plan, user, %{recipe_id: recipe.id, cook_user_id: user.id})

      slot =
        slot_fixture(plan, user, %{
          date: Date.add(plan.week_start_date, 1),
          slot_type: :lunch,
          source: :leftover,
          prep_session_id: prep.id
        })

      assert {:error, changeset} =
               WeekPlans.update_prep_session(prep, %{date: Date.add(plan.week_start_date, 2)})

      assert errors_on(changeset).date
      assert WeekPlans.get_prep_session(prep.id).date == plan.week_start_date

      later_prep =
        prep_session_fixture(plan, user, %{
          recipe_id: recipe.id,
          cook_user_id: user.id,
          date: Date.add(plan.week_start_date, 2)
        })

      assert {:error, changeset} =
               WeekPlans.update_slot(slot, %{prep_session_id: later_prep.id})

      assert errors_on(changeset).prep_session_id
    end

    test "only the cook or an admin may edit a prep session", %{plan: plan, user: cook} do
      prep = prep_session_fixture(plan, cook)
      partner = user_fixture()
      admin = admin_fixture()

      assert :ok = WeekPlans.authorize_prep_edit(prep, cook)
      assert {:error, :forbidden} = WeekPlans.authorize_prep_edit(prep, partner)
      assert :ok = WeekPlans.authorize_prep_edit(prep, admin)

      unassigned = prep_session_fixture(plan, cook, %{cook_user_id: nil})
      assert :ok = WeekPlans.authorize_prep_edit(unassigned, partner)
    end
  end

  describe "approval state" do
    setup %{user: user} do
      week_plan = week_plan_fixture()
      %{week_plan: week_plan, user: user}
    end

    test "mark_approved refuses an incomplete plan", %{week_plan: plan, user: user} do
      slot_fixture(plan, user)

      assert {:error, {:blocked, blockers}} = WeekPlans.mark_approved(plan, user)
      assert Enum.any?(blockers, &match?({:slot, _slot, :no_cook}, &1))
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end

    test "mark_approved refuses a plan without slots", %{user: user} do
      empty = week_plan_fixture(%{week_start_date: week_start_fixture(4)})

      assert {:error, {:blocked, [{:week_plan, :no_slots}]}} =
               WeekPlans.mark_approved(empty, user)
    end

    test "persists and clears approval", %{week_plan: plan, user: user} do
      recipe = recipe_fixture(user, %{servings: 1}, [])
      slot_fixture(plan, user, %{recipe_id: recipe.id, cook_user_id: user.id})

      assert {:ok, approved} = WeekPlans.mark_approved(plan, user)
      assert approved.approved_at
      assert approved.approved_by_id == user.id
      assert WeekPlans.approved?(approved)

      assert {:ok, cleared} = WeekPlans.mark_unapproved(approved)
      refute WeekPlans.approved?(cleared)
      assert is_nil(cleared.approved_by_id)
    end

    test "a slot write revokes an existing approval", %{week_plan: plan, user: user} do
      recipe = recipe_fixture(user, %{servings: 1}, [])
      slot = slot_fixture(plan, user, %{recipe_id: recipe.id, cook_user_id: user.id})

      assert {:ok, _approved} = WeekPlans.mark_approved(plan, user)
      assert {:ok, _edited} = WeekPlans.update_slot(slot, %{override_notes: "cook earlier"})

      reloaded = WeekPlans.get_week_plan(plan.id)
      refute WeekPlans.approved?(reloaded)
      assert is_nil(reloaded.approved_by_id)
    end

    test "generating slots revokes an existing approval", %{week_plan: plan, user: user} do
      recipe = recipe_fixture(user, %{servings: 1}, [])
      slot_fixture(plan, user, %{recipe_id: recipe.id, cook_user_id: user.id})

      assert {:ok, _approved} = WeekPlans.mark_approved(plan, user)
      assert WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))

      # A new profile adds an unplanned slot to the same week. Generation is a
      # slot write, so the approval must not survive it.
      newcomer = user_fixture()
      profile_fixture(newcomer, %{availability: availability(%{"mon" => ["dinner"]})})

      assert {:ok, ensured} = WeekPlans.ensure_week(plan.week_start_date)
      refute WeekPlans.approved?(ensured)
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
      assert length(WeekPlans.list_slots(WeekPlans.get_week_plan(plan.id))) == 2
    end

    test "generating nothing preserves an existing approval", %{week_plan: plan, user: user} do
      recipe = recipe_fixture(user, %{servings: 1}, [])
      slot_fixture(plan, user, %{recipe_id: recipe.id, cook_user_id: user.id})

      assert {:ok, _approved} = WeekPlans.mark_approved(plan, user)

      # Re-opening an already-generated week inserts no slots, so the approval
      # must survive; this pins the `insert_all` count semantics.
      assert {:ok, ensured} = WeekPlans.ensure_week(plan.week_start_date)
      assert WeekPlans.approved?(ensured)
      assert WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end

    test "a removed member cannot approve", %{week_plan: plan, user: user} do
      recipe = recipe_fixture(user, %{servings: 1}, [])
      slot_fixture(plan, user, %{recipe_id: recipe.id, cook_user_id: user.id})

      Mise.Repo.delete!(user)

      assert {:error, :not_found} = WeekPlans.mark_approved(plan, user)
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end
  end
end

defmodule Mise.PlannerTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Planner
  alias Mise.Planner.{Candidate, Proposal, Solver, Waste}
  alias Mise.WeekPlans

  setup do
    seed_ingredients()
    user = user_fixture()
    profile_fixture(user)
    plan = week_plan_fixture()
    slot = slot_fixture(plan, user, %{date: plan.week_start_date, slot_type: :dinner})
    %{user: user, plan: plan, slot: slot}
  end

  describe "propose/2 and apply/2" do
    test "selects, writes slots, and blocks approval on a half onion", %{
      user: user,
      plan: plan,
      slot: slot
    } do
      recipe = recipe_fixture(user, %{title: "Onion tart", servings: 1}, ["75 g onion"])

      assert {:ok, proposal} =
               Planner.propose(plan,
                 pool: [candidate_fixture(recipe)],
                 preferred_limit: 1
               )

      assert proposal.week_plan_id == plan.id
      assert proposal.audit.waste_g == 75

      assert {:ok, 1} = Planner.apply(plan, proposal, user)

      reloaded = WeekPlans.get_slot(slot.id)
      assert reloaded.recipe_id == recipe.id
      assert reloaded.cook_user_id == user.id
      assert reloaded.source == :planned

      assert [%Waste.Entry{kind: :perishable_partial}] =
               Enum.map(Planner.audit(plan) |> elem(1) |> Map.fetch!(:blocking), & &1)

      refute Planner.approvable?(plan)
      assert [{:waste, %Waste.Entry{kind: :perishable_partial}}] = Planner.approval_blockers(plan)
    end

    test "has no candidates for an empty pool", %{plan: plan} do
      assert {:error, :no_candidates} = Planner.propose(plan, pool: [])
    end

    test "a locked meal is preserved by the solver", %{user: user, plan: plan, slot: slot} do
      locked = recipe_fixture(user, %{title: "Locked dinner", servings: 1}, ["150 g onion"])
      other = recipe_fixture(user, %{title: "Other dinner", servings: 1}, ["150 g onion"])
      date = plan.week_start_date

      assert {:ok, locked_slot} = WeekPlans.schedule_recipe(locked.id, date, :dinner, user)
      assert locked_slot.id == slot.id

      assert {:ok, proposal} =
               Planner.propose(plan,
                 pool: [candidate_fixture(other)],
                 preferred_limit: 1
               )

      assert proposal.selection.slot_updates == %{}

      assert Enum.any?(
               proposal.selection.proposed_slots,
               &(&1.id == slot.id and &1.recipe_id == locked.id)
             )

      assert {:ok, 0} = Planner.apply(plan, proposal, user)
      reloaded = WeekPlans.get_slot(slot.id)
      assert reloaded.recipe_id == locked.id
      assert reloaded.locked
    end

    test "a pool candidate without recipe data does not crash", %{plan: plan} do
      ghost = %Candidate{
        recipe_id: 999_999,
        recipe: nil,
        title: "Ghost",
        role: :entree,
        servings: 1,
        est_skill_required: 1,
        est_time_minutes: 10,
        source: :catalog
      }

      assert {:ok, proposal} = Planner.propose(plan, pool: [ghost], preferred_limit: 1)
      assert proposal.selection.blocked_groups != []
    end
  end

  describe "approval gate" do
    test "includes readiness blockers before any plan is applied", %{plan: plan} do
      blockers = Planner.approval_blockers(plan)

      assert Enum.any?(blockers, fn
               {:slot, _slot, :no_cook} -> true
               _other -> false
             end)

      assert Enum.any?(blockers, fn
               {:slot, _slot, :no_recipe} -> true
               _other -> false
             end)

      refute Planner.approvable?(plan)
    end

    test "a missing plan is never approvable", %{user: user, plan: plan} do
      assert [{:week_plan, :not_found}] = Planner.approval_blockers(999_999)
      refute Planner.approvable?(999_999)

      entry = %Waste.Entry{kind: :perishable_partial, fingerprint: "ingredient:1:1"}

      assert {:error, :not_found} =
               Planner.acknowledge_waste(999_999, entry, user, "reason")

      {:ok, _} = WeekPlans.delete_week_plan(plan)
      assert [{:week_plan, :not_found}] = Planner.approval_blockers(plan)
    end

    test "an empty plan is never approvable" do
      empty = week_plan_fixture(%{week_start_date: week_start_fixture(2)})

      assert [{:week_plan, :no_slots}] = Planner.approval_blockers(empty)
      refute Planner.approvable?(empty)
    end

    test "apply refuses a proposal for another plan", %{user: user, plan: plan} do
      other = week_plan_fixture(%{week_start_date: week_start_fixture(2)})
      recipe = recipe_fixture(user, %{title: "Onion tart", servings: 1}, ["100 g rice"])

      {:ok, proposal} =
        Planner.propose(plan, pool: [candidate_fixture(recipe)], preferred_limit: 1)

      assert {:error, :plan_mismatch} = Planner.apply(other, proposal, user)
    end

    test "apply refuses a slot outside the target plan", %{user: user, plan: plan} do
      other = week_plan_fixture(%{week_start_date: week_start_fixture(2)})
      other_user = user_fixture()
      other_slot = slot_fixture(other, other_user, %{date: other.week_start_date})

      fake = %Proposal{
        week_plan_id: plan.id,
        selection: %Solver.Selection{
          slot_updates: %{other_slot.id => %{source: :skip}}
        }
      }

      assert {:error, :foreign_slot} = Planner.apply(plan, fake, user)
    end

    test "acknowledging a waste row with a reason unblocks approval", %{
      user: user,
      plan: plan
    } do
      recipe = recipe_fixture(user, %{title: "Onion tart", servings: 1}, ["75 g onion"])

      {:ok, proposal} =
        Planner.propose(plan, pool: [candidate_fixture(recipe)], preferred_limit: 1)

      {:ok, 1} = Planner.apply(plan, proposal, user)

      {:ok, %{blocking: [entry]}} = Planner.audit(plan)

      assert {:error, :reason_required} = Planner.acknowledge_waste(plan, entry, user, "   ")

      assert {:ok, _ack} = Planner.acknowledge_waste(plan, entry, user, "using the rest tomorrow")

      {:ok, audit} = Planner.audit(plan)
      assert audit.blocking == []
      assert [%Waste.Entry{acknowledged?: true}] = audit.acknowledged
      assert Planner.approvable?(plan)
    end

    test "an edit changes the fingerprint and reopens the panel", %{
      user: user,
      plan: plan,
      slot: slot
    } do
      small = recipe_fixture(user, %{title: "Onion tart", servings: 1}, ["75 g onion"])
      larger = recipe_fixture(user, %{title: "Onion soup", servings: 1}, ["100 g onion"])

      {:ok, proposal} =
        Planner.propose(plan, pool: [candidate_fixture(small)], preferred_limit: 1)

      {:ok, 1} = Planner.apply(plan, proposal, user)

      {:ok, %{blocking: [entry]}} = Planner.audit(plan)
      assert entry.fingerprint == "ingredient:#{Mise.Ingredients.get_by_name("onion").id}:75"

      assert {:ok, _ack} = Planner.acknowledge_waste(plan, entry, user, "acceptable this week")
      assert Planner.approvable?(plan)

      {:ok, _updated} =
        WeekPlans.update_slot(WeekPlans.get_slot(slot.id), %{recipe_id: larger.id})

      refute Planner.approvable?(plan)
      {:ok, audit} = Planner.audit(plan)

      assert audit.acknowledged == []
      assert [%Waste.Entry{waste_g: waste}] = audit.blocking
      assert Decimal.equal?(waste, Decimal.new(50))
    end

    test "a non-blocking warning cannot be acknowledged", %{user: user, plan: plan} do
      warning = %Waste.Entry{kind: :unknown_quantity, blocking?: false, fingerprint: "x"}

      assert {:error, :not_blocking} =
               Planner.acknowledge_waste(plan, warning, user, "no weight")
    end

    test "an arbitrary or stale fingerprint cannot be acknowledged", %{
      user: user,
      plan: plan,
      slot: slot
    } do
      assert {:error, :not_blocking} =
               Planner.acknowledge_waste(plan, "ingredient:999:999", user, "invented")

      small = recipe_fixture(user, %{title: "Small onion tart", servings: 1}, ["75 g onion"])
      larger = recipe_fixture(user, %{title: "Large onion tart", servings: 1}, ["100 g onion"])

      {:ok, proposal} =
        Planner.propose(plan, pool: [candidate_fixture(small)], preferred_limit: 1)

      {:ok, 1} = Planner.apply(plan, proposal, user)

      {:ok, %{blocking: [entry]}} = Planner.audit(plan)
      old_fingerprint = entry.fingerprint

      assert {:ok, _ack} = Planner.acknowledge_waste(plan, entry, user, "acceptable")

      {:ok, _updated} =
        WeekPlans.update_slot(WeekPlans.get_slot(slot.id), %{recipe_id: larger.id})

      assert {:error, :not_blocking} =
               Planner.acknowledge_waste(plan, old_fingerprint, user, "stale")
    end
  end

  describe "persisted approval" do
    test "refuses while slot readiness is incomplete", %{user: user, plan: plan} do
      assert {:error, {:blocked, blockers}} = Planner.approve(plan, user)

      assert Enum.any?(blockers, &match?({:slot, _slot, :no_cook}, &1))
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end

    test "refuses while waste is unresolved, then persists after acknowledgement", %{
      user: user,
      plan: plan
    } do
      recipe = recipe_fixture(user, %{title: "Onion tart", servings: 1}, ["75 g onion"])

      {:ok, proposal} =
        Planner.propose(plan, pool: [candidate_fixture(recipe)], preferred_limit: 1)

      {:ok, 1} = Planner.apply(plan, proposal, user)

      assert {:error, {:blocked, blockers}} = Planner.approve(plan, user)
      assert Enum.any?(blockers, &match?({:waste, _entry}, &1))
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))

      {:ok, %{blocking: [entry]}} = Planner.audit(plan)
      {:ok, _ack} = Planner.acknowledge_waste(plan, entry, user, "using the rest tomorrow")

      assert {:ok, approved} = Planner.approve(plan, user)
      assert approved.approved_at
      assert approved.approved_by_id == user.id
      assert WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))

      assert {:ok, cleared} = Planner.unapprove(approved, user)
      refute WeekPlans.approved?(cleared)
    end

    test "a clean plan persists approval", %{user: user, plan: plan, slot: slot} do
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])

      {:ok, _slot} =
        WeekPlans.update_slot(WeekPlans.get_slot(slot.id), %{
          recipe_id: recipe.id,
          cook_user_id: user.id
        })

      assert {:ok, approved} = Planner.approve(plan, user)
      assert approved.approved_by_id == user.id
      assert Planner.approvable?(approved)
    end

    test "a slot edit revokes the persisted approval", %{user: user, plan: plan, slot: slot} do
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])

      {:ok, _slot} =
        WeekPlans.update_slot(WeekPlans.get_slot(slot.id), %{
          recipe_id: recipe.id,
          cook_user_id: user.id
        })

      assert {:ok, _approved} = Planner.approve(plan, user)
      assert WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))

      {:ok, _edited} =
        WeekPlans.update_slot(WeekPlans.get_slot(slot.id), %{override_notes: "cook earlier"})

      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end

    test "an empty plan is never approvable", %{user: user} do
      empty = week_plan_fixture(%{week_start_date: week_start_fixture(3)})

      assert {:error, {:blocked, [{:week_plan, :no_slots}]}} = Planner.approve(empty, user)
    end

    test "a removed actor cannot approve", %{user: user, plan: plan, slot: slot} do
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])

      {:ok, _slot} =
        WeekPlans.update_slot(WeekPlans.get_slot(slot.id), %{
          recipe_id: recipe.id,
          cook_user_id: user.id
        })

      Mise.Repo.delete!(user)

      assert {:error, :forbidden} = Planner.approve(plan, user)
      refute WeekPlans.approved?(WeekPlans.get_week_plan(plan.id))
    end
  end
end

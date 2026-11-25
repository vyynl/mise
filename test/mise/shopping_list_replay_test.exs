defmodule Mise.ShoppingListReplayTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Planner
  alias Mise.Repo
  alias Mise.ShoppingList
  alias Mise.ShoppingList.Replay

  setup do
    seed_ingredients()
    user = user_fixture()
    profile_fixture(user)
    plan = week_plan_fixture()
    %{user: user, plan: plan}
  end

  describe "operation validation" do
    test "accepts the four op shapes" do
      assert {:ok, %Replay{op: :add}} =
               Replay.new(%{"op" => "add", "uuid" => uuid(), "fields" => %{"name" => "milk"}})

      assert {:ok, %Replay{op: :check}} =
               Replay.new(%{"op" => "check", "uuid" => uuid(), "fields" => %{"checked" => true}})

      assert {:ok, %Replay{op: :update}} =
               Replay.new(%{
                 "op" => "update",
                 "uuid" => uuid(),
                 "fields" => %{"category" => "produce"}
               })

      assert {:ok, %Replay{op: :delete}} =
               Replay.new(%{"op" => "delete", "uuid" => uuid(), "fields" => %{}})
    end

    test "rejects an unknown op without creating atoms" do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Replay.new(%{"op" => "destroy", "uuid" => uuid(), "fields" => %{}})

      assert changeset.errors[:op]
    end

    test "rejects a malformed UUID" do
      assert {:error, %Ecto.Changeset{errors: errors}} =
               Replay.new(%{
                 "op" => "add",
                 "uuid" => "not-a-uuid",
                 "fields" => %{"name" => "milk"}
               })

      assert errors[:uuid]
    end

    test "rejects fields the context owns" do
      for field <- ["source", "week_plan_id", "key", "checked"] do
        assert {:error, %Ecto.Changeset{}} =
                 Replay.new(%{
                   "op" => "add",
                   "uuid" => uuid(),
                   "fields" => %{"name" => "milk", field => "plan_generated"}
                 }),
               "expected #{field} to be refused"
      end
    end

    test "requires an explicit boolean for a check" do
      assert {:error, _} =
               Replay.new(%{"op" => "check", "uuid" => uuid(), "fields" => %{}})

      assert {:error, _} =
               Replay.new(%{
                 "op" => "check",
                 "uuid" => uuid(),
                 "fields" => %{"checked" => "true"}
               })
    end

    test "requires at least one field for an update" do
      assert {:error, _} = Replay.new(%{"op" => "update", "uuid" => uuid(), "fields" => %{}})
    end

    test "rejects a negative quantity and an unknown category" do
      assert {:error, _} =
               Replay.new(%{
                 "op" => "add",
                 "uuid" => uuid(),
                 "fields" => %{"name" => "milk", "quantity" => "-1"}
               })

      assert {:error, _} =
               Replay.new(%{
                 "op" => "add",
                 "uuid" => uuid(),
                 "fields" => %{"name" => "milk", "category" => "not_a_category"}
               })
    end

    test "rejects non-finite quantities" do
      for value <- ["NaN", "Inf", "-Inf", "Infinity"] do
        assert {:error, %Ecto.Changeset{errors: errors}} =
                 Replay.new(%{
                   "op" => "add",
                   "uuid" => uuid(),
                   "fields" => %{"name" => "milk", "quantity" => value}
                 }),
               "expected #{value} to be rejected"

        assert errors[:fields]
      end
    end

    test "accepts an ISO-8601 timestamp and rejects garbage" do
      assert {:ok, %Replay{client_ts: "2026-11-25T10:00:00.000Z"}} =
               Replay.new(%{
                 "op" => "delete",
                 "uuid" => uuid(),
                 "fields" => %{},
                 "client_ts" => "2026-11-25T10:00:00.000Z"
               })

      assert {:error, %Ecto.Changeset{errors: errors}} =
               Replay.new(%{
                 "op" => "delete",
                 "uuid" => uuid(),
                 "fields" => %{},
                 "client_ts" => "yesterday"
               })

      assert errors[:client_ts]
    end

    test "normalizes atom keys from Elixir callers" do
      assert {:ok, %Replay{op: :add, fields: %{"name" => "milk"}}} =
               Replay.new(%{op: :add, uuid: uuid(), fields: %{name: "milk"}})
    end
  end

  describe "add" do
    test "is idempotent by client UUID", %{user: user} do
      id = uuid()
      operation = add_op(id, %{"name" => "oat milk", "quantity" => "2", "unit" => "carton"})

      assert {:ok, :applied, item} = ShoppingList.replay_operation(operation, user)
      assert item.uuid == id
      assert item.source == :manual
      assert item.created_by_id == user.id
      assert item.quantity == Decimal.new(2)

      assert {:ok, :unchanged, same} = ShoppingList.replay_operation(operation, user)
      assert same.id == item.id
      assert [only] = ShoppingList.list_items()
      assert only.id == item.id
      assert ShoppingList.get_item_by_uuid(id).id == item.id
      assert is_nil(ShoppingList.get_item_by_uuid("not-a-uuid"))
    end

    test "replaying a duplicate batch never duplicates rows", %{user: user} do
      id = uuid()

      batch = [
        add_op(id, %{"name" => "bread"}),
        check_op(id, true)
      ]

      assert {:ok, results} = ShoppingList.replay_batch(batch, user)
      assert Enum.map(results, & &1.status) == [:applied, :applied]

      assert {:ok, results} = ShoppingList.replay_batch(batch, user)
      assert Enum.map(results, & &1.status) == [:unchanged, :unchanged]

      assert [item] = ShoppingList.list_items()
      assert item.uuid == id
      assert item.checked
    end
  end

  describe "check" do
    test "sets the explicit state; it is not a toggle", %{user: user} do
      id = uuid()

      {:ok, _applied, _item} =
        ShoppingList.replay_operation(add_op(id, %{"name" => "eggs"}), user)

      assert {:ok, :applied, checked} = ShoppingList.replay_operation(check_op(id, true), user)
      assert checked.checked

      # A toggle would flip back here; an explicit-state replay must not.
      assert {:ok, :unchanged, still_checked} =
               ShoppingList.replay_operation(check_op(id, true), user)

      assert still_checked.checked

      assert {:ok, :applied, unchecked} = ShoppingList.replay_operation(check_op(id, false), user)
      refute unchecked.checked
    end

    test "is last-write-wins across replayed operations", %{user: user} do
      id = uuid()

      {:ok, _applied, _item} =
        ShoppingList.replay_operation(add_op(id, %{"name" => "eggs"}), user)

      assert {:ok, _results} =
               ShoppingList.replay_batch([check_op(id, true), check_op(id, false)], user)

      refute ShoppingList.get_item_by_uuid(id).checked

      assert {:ok, _results} =
               ShoppingList.replay_batch([check_op(id, false), check_op(id, true)], user)

      assert ShoppingList.get_item_by_uuid(id).checked
    end
  end

  describe "update" do
    test "is last-write-wins per supplied field", %{user: user} do
      id = uuid()

      {:ok, _applied, _item} =
        ShoppingList.replay_operation(add_op(id, %{"name" => "milk"}), user)

      assert {:ok, :applied, updated} =
               ShoppingList.replay_operation(
                 update_op(id, %{"name" => "oat milk", "quantity" => "3"}),
                 user
               )

      assert updated.name == "oat milk"
      assert updated.quantity == Decimal.new(3)

      assert {:ok, :applied, updated} =
               ShoppingList.replay_operation(update_op(id, %{"quantity" => "4"}), user)

      assert updated.name == "oat milk"
      assert updated.quantity == Decimal.new(4)

      assert {:ok, :applied, moved} =
               ShoppingList.replay_operation(update_op(id, %{"category" => "produce"}), user)

      assert moved.category == :produce
    end
  end

  describe "missing rows" do
    test "check, update and delete are superseded no-ops", %{user: user} do
      missing = uuid()

      assert {:ok, :superseded, nil} =
               ShoppingList.replay_operation(check_op(missing, true), user)

      assert {:ok, :superseded, nil} =
               ShoppingList.replay_operation(update_op(missing, %{"name" => "ghost"}), user)

      assert {:ok, :superseded, nil} = ShoppingList.replay_operation(delete_op(missing), user)
      assert ShoppingList.list_items() == []
    end

    test "operations apply in batch order", %{user: user} do
      id = uuid()

      assert {:ok, [first, second]} =
               ShoppingList.replay_batch(
                 [check_op(id, true), add_op(id, %{"name" => "tea"})],
                 user
               )

      assert first.status == :superseded
      assert second.status == :applied
      refute ShoppingList.get_item_by_uuid(id).checked
    end

    test "a delete between the read and the write is superseded, not a crash", %{user: user} do
      id = uuid()
      {:ok, :applied, item} = ShoppingList.replay_operation(add_op(id, %{"name" => "milk"}), user)

      # Simulate a concurrent reconciliation delete landing after replay's read
      # but before its UPDATE. SQLite's BEFORE UPDATE trigger deletes the row,
      # so Ecto sees zero changed rows and raises StaleEntryError; replay maps
      # that to :superseded.
      Repo.query!("""
      CREATE TRIGGER replay_stale_check BEFORE UPDATE ON shopping_items
      WHEN OLD.id = #{item.id}
      BEGIN
        DELETE FROM shopping_items WHERE id = OLD.id;
      END
      """)

      assert {:ok, :superseded, nil} = ShoppingList.replay_operation(check_op(id, true), user)
      assert is_nil(ShoppingList.get_item_by_uuid(id))

      Repo.query!("DROP TRIGGER replay_stale_check")
    end
  end

  describe "plan-generated rows" do
    setup %{user: user, plan: plan} do
      recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])
      planned_slot(plan, recipe, user)
      {:ok, approved} = Planner.approve(plan, user)
      {:ok, _stats} = ShoppingList.sync_for_plan(approved)
      %{plan: approved, item: hd(ShoppingList.plan_items(approved))}
    end

    test "refuse delete and update but allow check", %{user: user, item: item} do
      assert {:error, :plan_generated_item} =
               ShoppingList.replay_operation(delete_op(item.uuid), user)

      assert {:error, :plan_generated_item} =
               ShoppingList.replay_operation(update_op(item.uuid, %{"category" => "misc"}), user)

      # The context functions refuse the same writes, not only the replay
      # boundary, so no surface can reach a plan row by another route.
      assert {:error, :plan_generated_item} = ShoppingList.delete_item(item, user)

      assert {:error, :plan_generated_item} =
               ShoppingList.update_item(item, %{category: :misc}, user)

      assert Repo.get!(Mise.ShoppingList.Item, item.id).category == :produce

      assert {:ok, :applied, checked} =
               ShoppingList.replay_operation(check_op(item.uuid, true), user)

      assert checked.checked
    end

    test "a row removed by reconciliation is superseded", %{user: user, plan: plan, item: item} do
      {:ok, unapproved} = Planner.unapprove(plan, user)
      {:ok, _stats} = ShoppingList.sync_for_plan(unapproved)
      assert is_nil(ShoppingList.get_item_by_uuid(item.uuid))

      assert {:ok, :superseded, nil} =
               ShoppingList.replay_operation(check_op(item.uuid, true), user)

      assert is_nil(ShoppingList.get_item_by_uuid(item.uuid))
    end

    test "a checked plan row survives reconciliation and replay", %{
      user: user,
      plan: plan,
      item: item
    } do
      {:ok, :applied, _checked} = ShoppingList.replay_operation(check_op(item.uuid, true), user)

      {:ok, unapproved} = Planner.unapprove(plan, user)
      {:ok, _stats} = ShoppingList.sync_for_plan(unapproved)

      assert %{checked: true} = ShoppingList.get_item_by_uuid(item.uuid)

      assert {:ok, :unchanged, _item} =
               ShoppingList.replay_operation(check_op(item.uuid, true), user)
    end
  end

  describe "authorization" do
    test "a removed actor writes nothing", %{user: user} do
      id = uuid()
      {:ok, applied, _item} = ShoppingList.replay_operation(add_op(id, %{"name" => "eggs"}), user)
      assert applied == :applied

      Repo.delete!(user)

      assert {:error, :forbidden} =
               ShoppingList.replay_operation(add_op(uuid(), %{"name" => "milk"}), user)

      assert {:error, :forbidden} = ShoppingList.replay_operation(check_op(id, true), user)
      assert {:error, :forbidden} = ShoppingList.replay_operation(delete_op(id), user)

      refute ShoppingList.get_item_by_uuid(id).checked
      assert length(ShoppingList.list_items()) == 1
    end

    test "a batch reports forbidden per operation", %{user: user} do
      Repo.delete!(user)

      assert {:ok, results} =
               ShoppingList.replay_batch([add_op(uuid(), %{"name" => "milk"})], user)

      assert [%{status: :forbidden, reason: :forbidden}] = results
      assert ShoppingList.list_items() == []
    end
  end

  describe "batch" do
    test "broadcasts once after applying a batch", %{user: user} do
      ShoppingList.subscribe()
      id = uuid()

      assert {:ok, results} =
               ShoppingList.replay_batch(
                 [add_op(id, %{"name" => "rice"}), check_op(id, true)],
                 user
               )

      assert Enum.map(results, & &1.status) == [:applied, :applied]
      assert_receive {:shopping_list_changed, _actor_id}
      refute_receive {:shopping_list_changed, _actor_id}, 50
    end

    test "does not broadcast when nothing was applied", %{user: user} do
      ShoppingList.subscribe()

      assert {:ok, [%{status: :superseded}]} =
               ShoppingList.replay_batch([check_op(uuid(), true)], user)

      refute_receive {:shopping_list_changed, _actor_id}, 50
    end

    test "does not broadcast when every operation was rejected" do
      user = user_fixture()
      ShoppingList.subscribe()

      assert {:ok, [%{status: :rejected}]} =
               ShoppingList.replay_batch(
                 [%{"op" => "nope", "uuid" => uuid(), "fields" => %{}}],
                 user
               )

      refute_receive {:shopping_list_changed, _actor_id}, 50
    end

    test "refuses an oversized batch", %{user: user} do
      operations = for _ <- 1..101, do: delete_op(uuid())
      assert {:error, :batch_too_large} = ShoppingList.replay_batch(operations, user)
    end

    test "continues past a rejected operation and reports it", %{user: user} do
      id = uuid()
      ShoppingList.subscribe()

      assert {:ok, [rejected, applied]} =
               ShoppingList.replay_batch(
                 [
                   %{"op" => "nope", "uuid" => id, "fields" => %{}},
                   add_op(id, %{"name" => "rice"})
                 ],
                 user
               )

      assert rejected.status == :rejected
      assert rejected.reason == :invalid_operation
      assert applied.status == :applied
      assert ShoppingList.get_item_by_uuid(id)
      assert_receive {:shopping_list_changed, _actor_id}
      refute_receive {:shopping_list_changed, _actor_id}, 50
    end
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp add_op(id, fields), do: %{"op" => "add", "uuid" => id, "fields" => fields}

  defp check_op(id, checked),
    do: %{"op" => "check", "uuid" => id, "fields" => %{"checked" => checked}}

  defp update_op(id, fields), do: %{"op" => "update", "uuid" => id, "fields" => fields}
  defp delete_op(id), do: %{"op" => "delete", "uuid" => id, "fields" => %{}}

  defp uuid, do: Ecto.UUID.generate()

  defp planned_slot(plan, recipe, user, attrs \\ %{}) do
    default = %{
      date: plan.week_start_date,
      slot_type: :dinner,
      source: :planned,
      recipe_id: recipe.id,
      cook_user_id: user.id,
      batch_size: 1
    }

    slot_fixture(plan, user, Map.merge(default, Map.new(attrs)))
  end
end

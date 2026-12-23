defmodule MiseWeb.ShoppingLiveTest do
  use MiseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mise.PlannerFixtures
  import Mise.PlanningFixtures

  alias Mise.Planner
  alias Mise.ShoppingList

  test "requires authentication", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, ~p"/shopping")
  end

  test "adds, checks, moves and deletes an item", %{conn: conn} do
    user = user_fixture()
    conn = log_in(conn, user)
    {:ok, view, html} = live(conn, ~p"/shopping")

    assert html =~ "The list is empty"

    html =
      render_submit(view, "add", %{
        "item" => %{"name" => "olive oil", "quantity" => "1", "unit" => "bottle"}
      })

    assert html =~ "olive oil"
    assert html =~ "Added to the list."

    item = ShoppingList.list_items() |> List.first()
    assert item.name == "olive oil"
    assert item.quantity == Decimal.new(1)
    assert item.unit == "bottle"

    html = render_click(view, "toggle", %{"id" => to_string(item.id)})
    assert ShoppingList.get_item(item.id).checked
    assert html =~ "olive oil"
    assert html =~ "line-through"
    assert html =~ "Clear bought"
    assert has_element?(view, "#shopping-item-#{item.id}")

    html =
      render_click(view, "move_item_category", %{
        "item_id" => to_string(item.id),
        "category_id" => "dry_goods"
      })

    assert html =~ "Dry goods"
    assert ShoppingList.get_item(item.id).category == :dry_goods

    html = render_click(view, "clear_bought")
    assert html =~ "Cleared 1 bought item(s)."
    assert ShoppingList.list_items() == []
  end

  test "shows every category with alphabetical items, no per-item dropdown, and tap rows", %{
    conn: conn
  } do
    user = user_fixture()
    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/shopping")

    render_submit(view, "add", %{"item" => %{"name" => "zucchini", "category" => "produce"}})
    render_submit(view, "add", %{"item" => %{"name" => "apple", "category" => "produce"}})
    render_submit(view, "add", %{"item" => %{"name" => "milk", "category" => "cold"}})

    html = render(view)
    assert html =~ "Shopping List"
    assert html =~ "Master List"
    refute html =~ "To buy"
    refute html =~ ">Bought<"
    assert html =~ "Nothing yet."
    assert has_element?(view, "#shopping-category-produce")
    assert has_element?(view, "#shopping-category-freezer")
    assert has_element?(view, "#shopping-category-misc")

    produce_html = view |> element("#shopping-category-produce") |> render()
    assert produce_html =~ ~r/apple.*zucchini/s
    refute produce_html =~ "item[category]"
    assert has_element?(view, "#shopping-category-produce [data-row-check]")
    assert has_element?(view, "#shopping-category-produce [data-row-check-button]")
  end

  test "dragging a plan-generated item refuses a category move", %{conn: conn} do
    seed_ingredients()
    user = user_fixture()
    profile_fixture(user)
    plan = week_plan_fixture()
    recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])

    slot_fixture(plan, user, %{
      date: plan.week_start_date,
      slot_type: :dinner,
      source: :planned,
      recipe_id: recipe.id,
      cook_user_id: user.id,
      batch_size: 1
    })

    {:ok, approved} = Planner.approve(plan, user)
    {:ok, _stats} = ShoppingList.sync_for_plan(approved)
    item = ShoppingList.list_items() |> List.first()

    {:ok, view, _html} = live(log_in(conn, user), ~p"/shopping")

    html =
      render_click(view, "move_item_category", %{
        "item_id" => to_string(item.id),
        "category_id" => "cold"
      })

    assert html =~ "Plan items follow the approved plan category"
    assert ShoppingList.get_item(item.id).category == item.category
  end

  test "dragging a plan-only master row refuses a category move", %{conn: conn} do
    seed_ingredients()
    user = user_fixture()
    profile_fixture(user)
    plan = week_plan_fixture()
    recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])

    slot_fixture(plan, user, %{
      date: plan.week_start_date,
      slot_type: :dinner,
      source: :planned,
      recipe_id: recipe.id,
      cook_user_id: user.id,
      batch_size: 1
    })

    {:ok, approved} = Planner.approve(plan, user)
    {:ok, _stats} = ShoppingList.sync_for_plan(approved)
    master = Enum.find(ShoppingList.list_master_items(), &(&1.name == "onion"))

    {:ok, view, _html} = live(log_in(conn, user), ~p"/shopping")
    render_click(view, "filter", %{"filter" => "master"})

    assert has_element?(view, "#master-item-#{master.id}[data-reorder-disabled='true']")
    refute has_element?(view, "#master-item-#{master.id} [data-drag-handle]")

    html =
      render_click(view, "move_master_item_category", %{
        "item_id" => to_string(master.id),
        "category_id" => "cold"
      })

    assert html =~ "Plan items follow the approved plan category"
    assert ShoppingList.get_master_item(master.id).category == :produce
    assert Mise.Ingredients.get_by_name("onion").category == :produce
  end

  test "rejects an empty name", %{conn: conn} do
    conn = log_in(conn, user_fixture())
    {:ok, view, _html} = live(conn, ~p"/shopping")

    html = render_submit(view, "add", %{"item" => %{"name" => "  "}})
    assert html =~ "Enter an item name."

    assert ShoppingList.list_items() == []
  end

  test "two viewers co-edit the same list", %{conn: conn} do
    user = user_fixture()
    conn = log_in(conn, user)
    {:ok, first, _html} = live(conn, ~p"/shopping")
    {:ok, second, _html} = live(log_in(build_conn(), user), ~p"/shopping")

    render_submit(first, "add", %{"item" => %{"name" => "milk"}})
    item = ShoppingList.list_items() |> List.first()

    # The write broadcast reaches the other socket; rendering it flushes the
    # pending handle_info message first.
    assert render(second) =~ "milk"

    render_click(second, "toggle", %{"id" => to_string(item.id)})
    assert ShoppingList.get_item(item.id).checked
    assert render(first) =~ "milk"
  end

  test "reverts an optimistic check when the server sees a concurrent change", %{conn: conn} do
    user = user_fixture()
    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/shopping")

    render_submit(view, "add", %{"item" => %{"name" => "bread"}})
    item = ShoppingList.list_items() |> List.first()

    # Another writer checks the item without broadcasting: the socket still
    # believes checked == false, so its next optimistic toggle must be rejected
    # and reverted.
    {:ok, _} =
      item
      |> Ecto.Changeset.change(checked: true)
      |> Mise.Repo.update()

    html = render_click(view, "toggle", %{"id" => to_string(item.id)})

    assert html =~ "Someone else changed that item"
    assert ShoppingList.get_item(item.id).checked
  end

  test "a revoked session cannot write", %{conn: conn} do
    user = user_fixture()
    conn = log_in(conn, user)
    {:ok, view, _html} = live(conn, ~p"/shopping")

    render_submit(view, "add", %{"item" => %{"name" => "eggs"}})
    item = ShoppingList.list_items() |> List.first()
    Mise.Repo.delete!(user)

    html = render_click(view, "toggle", %{"id" => to_string(item.id)})
    assert html =~ "Sign in to continue."
    refute ShoppingList.get_item(item.id).checked
  end

  test "shows the items generated by an approved plan", %{conn: conn} do
    seed_ingredients()
    user = user_fixture()
    profile_fixture(user)
    plan = week_plan_fixture()
    recipe = recipe_fixture(user, %{servings: 1}, ["150 g onion"])

    slot_fixture(plan, user, %{
      date: plan.week_start_date,
      slot_type: :dinner,
      source: :planned,
      recipe_id: recipe.id,
      cook_user_id: user.id,
      batch_size: 1
    })

    {:ok, approved} = Planner.approve(plan, user)
    {:ok, _stats} = ShoppingList.sync_for_plan(approved)

    {:ok, view, html} = live(log_in(conn, user), ~p"/shopping")

    assert html =~ "onion"
    assert html =~ "from plan"

    # The item can be bought from the shared list like any other.
    item = ShoppingList.list_items() |> List.first()
    render_click(view, "toggle", %{"id" => to_string(item.id)})
    assert ShoppingList.get_item(item.id).checked
  end

  test "the Master tab lists items and toggles them on the list with default quantities", %{
    conn: conn
  } do
    seed_ingredients()
    user = user_fixture()
    {:ok, view, _html} = live(log_in(conn, user), ~p"/shopping")

    html = render_click(view, "filter", %{"filter" => "master"})
    assert html =~ "Master list"
    assert html =~ "onion"

    onion = Enum.find(ShoppingList.list_master_items(), &(&1.name == "onion"))

    render_change(view, "set_master_default", %{
      "master" => %{"id" => to_string(onion.id), "quantity" => "2", "unit" => "each"}
    })

    assert Decimal.equal?(ShoppingList.get_master_item(onion.id).default_quantity, Decimal.new(2))

    html = render_click(view, "toggle_master", %{"id" => to_string(onion.id)})
    assert html =~ "Added to the list."

    assert [item] = ShoppingList.list_items()
    assert item.name == "onion"
    assert item.source == :rolling
    assert item.unit == "each"
    assert Decimal.equal?(item.quantity, Decimal.new(2))

    render_click(view, "toggle_master", %{"id" => to_string(onion.id)})
    assert ShoppingList.list_items() == []
  end

  test "master list categories and items can be dragged to reorder or recategorize", %{
    conn: conn
  } do
    seed_ingredients()
    user = user_fixture()
    {:ok, view, _html} = live(log_in(conn, user), ~p"/shopping")

    render_click(view, "filter", %{"filter" => "master"})

    assert has_element?(
             view,
             "#master-categories[data-reorder-local-key='shopping-categories-#{user.id}']"
           )

    assert has_element?(
             view,
             "#master-category-produce[data-master-category-row][draggable='true'] [data-drag-handle]"
           )

    onion = Enum.find(ShoppingList.list_master_items(), &(&1.name == "onion"))

    assert has_element?(
             view,
             "#master-item-#{onion.id}[data-master-item-row][data-reorder-disabled='false'] [data-drag-handle]"
           )

    html =
      render_click(view, "move_master_item_category", %{
        "item_id" => to_string(onion.id),
        "category_id" => "cold"
      })

    assert ShoppingList.get_master_item(onion.id).category == :cold
    assert html =~ "Cold"
    assert view |> element("#master-category-cold") |> render() =~ "onion"
  end

  test "replays an outbox batch in order, broadcasts, and reloads the list", %{conn: conn} do
    user = user_fixture()
    {:ok, view, _html} = live(log_in(conn, user), ~p"/shopping")
    ShoppingList.subscribe()

    uuid = Ecto.UUID.generate()

    operations = [
      %{"op" => "add", "uuid" => uuid, "fields" => %{"name" => "oat milk"}},
      %{"op" => "check", "uuid" => uuid, "fields" => %{"checked" => true}}
    ]

    render_hook(view, "replay_outbox", %{"operations" => operations})

    assert_reply view, %{applied: 2, rejected: 0, results: results}
    assert Enum.map(results, & &1.status) == ["applied", "applied"]
    assert_receive {:shopping_list_changed, _actor_id}

    assert [item] = ShoppingList.list_items()
    assert item.uuid == uuid
    assert item.checked

    # The acting client reloaded from the server; the checked row stays visible
    # on the unified shopping list.
    assert render(view) =~ "oat milk"
  end

  test "a duplicated outbox batch keeps one row and one written state", %{conn: conn} do
    user = user_fixture()
    {:ok, view, _html} = live(log_in(conn, user), ~p"/shopping")

    uuid = Ecto.UUID.generate()

    operations = [
      %{"op" => "add", "uuid" => uuid, "fields" => %{"name" => "queso"}},
      %{"op" => "check", "uuid" => uuid, "fields" => %{"checked" => true}}
    ]

    render_hook(view, "replay_outbox", %{"operations" => operations})
    assert_reply view, %{applied: 2}

    # A second flush (for example a retry after a dropped reply) must converge.
    render_hook(view, "replay_outbox", %{"operations" => operations})
    assert_reply view, %{applied: 0, rejected: 0, results: results}
    assert Enum.all?(results, &(&1.status == "unchanged"))

    assert [item] = ShoppingList.list_items()
    assert item.checked

    html = render(view)
    assert length(Regex.scan(~r/id="shopping-item-\d+"/, html)) == 1
  end

  test "a revoked session cannot replay queued writes", %{conn: conn} do
    user = user_fixture()
    {:ok, view, _html} = live(log_in(conn, user), ~p"/shopping")
    Mise.Repo.delete!(user)

    html =
      render_hook(view, "replay_outbox", %{
        "operations" => [
          %{"op" => "add", "uuid" => Ecto.UUID.generate(), "fields" => %{"name" => "milk"}}
        ]
      })

    assert html =~ "Sign in to continue."
    assert_reply view, %{applied: 0, rejected: 1, results: [%{status: "forbidden"}]}
    assert ShoppingList.list_items() == []
  end

  test "reports a rejected operation without crashing", %{conn: conn} do
    user = user_fixture()
    {:ok, view, _html} = live(log_in(conn, user), ~p"/shopping")

    render_hook(view, "replay_outbox", %{
      "operations" => [%{"op" => "destroy", "uuid" => Ecto.UUID.generate(), "fields" => %{}}]
    })

    assert_reply view, %{applied: 0, rejected: 1, results: [%{reason: "invalid_operation"}]}
    assert ShoppingList.list_items() == []
  end
end

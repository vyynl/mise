defmodule MiseWeb.ShoppingLive do
  @moduledoc """
  The household shopping list (`mise-spec.md` §3).

  Two people can edit the same list at once. Every committed write broadcasts
  on `Mise.ShoppingList`'s PubSub topic; the other open list reloads. The
  checkbox paints from socket assigns before the write and restores the previous
  assigns when the server rejects it (`:stale` after a concurrent edit), so a
  rejected optimistic update has a visible revert path.

  Every write handler re-authorizes against the database (`MiseWeb.LiveAuth`);
  mount-time authorization alone is not enough. Nothing nutrition-related is
  stored or rendered here: plan-generated items are catalog ingredient names and
  quantities, never macro fields.

  The list is a household-sized collection (tens of items) and is kept in
  assigns so it can be grouped, filtered and optimistically updated as one
  snapshot. Move to a stream if a deployment can hold a few hundred items.

  Plan-generated rows are check-only: the category override and delete controls
  are hidden for them because reconciliation would revert or re-create the row.
  Remove them by unapproving or editing the week plan.

  ## Offline replay

  The PWA outbox posts an ordered batch over the socket to `replay_outbox`. The
  handler re-authorizes, calls `ShoppingList.replay_batch/2` (the typed replay
  boundary), reloads the list and replies with per-operation results. The
  server socket remains the only writer; Cache Storage never holds list HTML.
  See `docs/ADRs/0010-offline-replay.md`.
  """

  use MiseWeb, :live_view

  alias Mise.Ingredients.Categories
  alias Mise.ShoppingList
  alias Mise.ShoppingList.Item

  on_mount {MiseWeb.Auth, :require_authenticated}

  @filters %{
    "list" => :list,
    "master" => :master,
    "all" => :list,
    "to_buy" => :list,
    "bought" => :list
  }

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Shopping list")
      |> assign(:active, :shopping)
      |> assign(:filter, :list)
      |> assign(:categories, Item.categories())
      |> assign(:items, [])
      |> assign(:groups, [])
      |> assign(:master_groups, [])
      |> assign(:counts, %{to_buy: 0, bought: 0, master: 0})
      |> assign(:form, empty_form())
      |> assign(:form_errors, [])

    if connected?(socket) do
      ShoppingList.subscribe()
      {:ok, load(socket)}
    else
      {:ok, socket}
    end
  end

  @impl true
  def handle_info({:shopping_list_changed, _actor_id}, socket) do
    {:noreply, load(socket)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("filter", %{"filter" => filter}, socket) when is_map_key(@filters, filter) do
    {:noreply, socket |> assign(:filter, Map.fetch!(@filters, filter)) |> reload_items()}
  end

  def handle_event("toggle", %{"id" => id}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> toggle(socket, user, parse_id(id))
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("add", %{"item" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> add_item(socket, user, params)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("move_item_category", params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> move_dragged_item(socket, user, params)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("move_master_item_category", params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> move_dragged_master_item(socket, user, params)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("reorder_items", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> {:noreply, socket}
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> delete_item(socket, user, parse_id(id))
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("clear_bought", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> clear_bought(socket, user)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("toggle_master", %{"id" => id}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> toggle_master(socket, user, parse_id(id))
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("set_master_default", %{"master" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> set_master_default(socket, user, params)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("replay_outbox", %{"operations" => operations}, socket)
      when is_list(operations) do
    if length(operations) > 100 do
      {:reply, too_many_payload(),
       put_flash(socket, :error, "Too many queued changes; sync in smaller batches.")}
    else
      case MiseWeb.LiveAuth.authorize(socket) do
        {:ok, user} ->
          replay_outbox(socket, user, operations)

        {:error, _} ->
          {:reply, error_payload(operations, "forbidden", "unauthenticated"),
           put_flash(socket, :error, "Sign in to continue.")}
      end
    end
  end

  def handle_event("replay_outbox", _params, socket) do
    {:reply, error_payload([], "rejected", "invalid_batch"), socket}
  end

  def handle_event("reload", _params, socket), do: {:noreply, load(socket)}

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={@active}>
      <div
        id="shopping-page"
        phx-hook="ShoppingOutbox"
        data-user-id={@current_user.id}
        class="space-y-3"
      >
        <.page_header>
          Shopping list
          <:subtitle>
            The rolling list and the items generated by an approved week plan live
            together. Rolling and manual items are never changed by a plan.
          </:subtitle>
          <:actions>
            <div class="join segmented-toggle" role="group" aria-label="Shopping list view">
              <button
                :for={
                  {label, value, atom} <- [
                    {"Shopping List", "list", :list},
                    {"Master List", "master", :master}
                  ]
                }
                type="button"
                phx-click="filter"
                phx-value-filter={value}
                aria-pressed={to_string(@filter == atom)}
                class={["btn btn-sm join-item", @filter == atom && "btn-active"]}
              >
                {label}
              </button>
            </div>
            <button
              :if={@filter == :list and @counts.bought > 0}
              type="button"
              phx-click="clear_bought"
              data-offline-requires-network
              data-confirm="Remove all bought items from the shopping list?"
              class="btn btn-ghost btn-sm"
              phx-disable-with="Clearing…"
            >
              Clear bought
            </button>
          </:actions>
        </.page_header>

        <div
          class="hidden rounded-field border border-warning/40 bg-warning/10 p-2 text-sm"
          id="outbox-banner"
          role="status"
          aria-live="polite"
        >
          <span class="font-medium">Offline. Changes are queued.</span>
          <p id="outbox-status" class="text-xs"></p>
          <ul id="outbox-pending" class="mt-1 space-y-0.5 text-xs"></ul>
        </div>

        <section :if={@filter != :master} class="index-card sticky top-16 z-20 p-3 sm:p-4">
          <details open>
            <summary class="flex cursor-pointer list-none items-center justify-between">
              <h2 class="font-display text-lg font-semibold">Add an item</h2>
              <span class="text-xs muted">tap to collapse</span>
            </summary>
            <form
              id="add-item"
              phx-submit="add"
              data-outbox="add"
              class="mt-3 grid grid-cols-2 items-end gap-2 sm:grid-cols-[minmax(0,2.4fr)_5.5rem_5.5rem_minmax(0,1.2fr)_auto]"
            >
              <label class="form-control col-span-2 min-w-0 sm:col-span-1">
                <span class="label-text text-xs">Item</span>
                <input
                  type="text"
                  name="item[name]"
                  value={@form.name}
                  required
                  maxlength="200"
                  placeholder="e.g. olive oil"
                  class="input input-bordered input-sm w-full"
                />
              </label>
              <label class="form-control min-w-0">
                <span class="label-text text-xs">Quantity</span>
                <input
                  type="number"
                  name="item[quantity]"
                  value={@form.quantity}
                  min="0"
                  step="any"
                  class="input input-bordered input-sm w-full"
                />
              </label>
              <label class="form-control min-w-0">
                <span class="label-text text-xs">Unit</span>
                <input
                  type="text"
                  name="item[unit]"
                  value={@form.unit}
                  maxlength="24"
                  placeholder="each"
                  class="input input-bordered input-sm w-full"
                />
              </label>
              <label class="form-control min-w-0">
                <span class="label-text text-xs">Category</span>
                <select name="item[category]" class="select select-bordered select-sm w-full">
                  <option value="" selected={@form.category == ""}>Auto</option>
                  <option
                    :for={category <- @categories}
                    value={category}
                    selected={@form.category == to_string(category)}
                  >
                    {category_label(category)}
                  </option>
                </select>
              </label>
              <button
                type="submit"
                class="btn btn-primary btn-sm justify-self-end sm:justify-self-auto sm:min-w-20"
                phx-disable-with="Adding…"
              >
                Add
              </button>
            </form>

            <p :for={message <- @form_errors} class="text-sm text-error">{message}</p>
          </details>
        </section>

        <%= if @filter == :master do %>
          <p class="rounded-field bg-base-200 p-3 text-sm muted">
            Master list. Every ingredient and item ever logged. Check an item to add it
            with its default quantity; uncheck it to take it off the list. Default
            quantities and units are saved here.
          </p>

          <div
            id="master-categories"
            class="space-y-3"
            phx-hook="IngredientReorder"
            data-reorder-scope
            data-reorder-event="reorder_master_categories"
            data-reorder-items="[data-master-category-row]"
            data-reorder-index="data-master-category-index"
            data-reorder-local-key={"shopping-categories-#{@current_user.id}"}
            data-reorder-id-attribute="data-reorder-id"
          >
            <section
              :for={
                {{category, entries}, category_index} <-
                  Enum.with_index(@master_groups)
              }
              id={"master-category-#{category}"}
              data-master-category-row
              data-master-category-index={category_index}
              data-reorder-id={category}
              draggable="true"
              class="index-card"
            >
              <header class="flex items-center justify-between gap-2 border-b border-base-200 px-4 py-2">
                <div class="flex min-w-0 items-center gap-2">
                  <span
                    class="drag-handle-hit"
                    draggable="true"
                    data-drag-handle
                    role="button"
                    tabindex="0"
                    aria-label={"Drag #{category_label(category)} category"}
                    title="Drag to reorder category"
                  ></span>
                  <h2 class="truncate text-sm font-semibold uppercase tracking-wide">
                    {category_label(category)}
                  </h2>
                </div>
                <span class="text-xs opacity-60">{length(entries)}</span>
              </header>

              <ul
                id={"master-category-list-#{category}"}
                class="min-h-12 divide-y divide-base-200"
                phx-hook="IngredientReorder"
                data-reorder-scope
                data-reorder-event="reorder_master_items"
                data-reorder-move-event="move_master_item_category"
                data-reorder-accept="move_master_item_category"
                data-reorder-move-mode="master"
                data-reorder-internal="false"
                data-reorder-items="[data-master-item-row]"
                data-reorder-index="data-master-item-index"
                data-reorder-section={category}
              >
                <li
                  :for={{entry, item_index} <- Enum.with_index(entries)}
                  id={"master-item-#{entry.item.id}"}
                  data-master-item-row
                  data-master-item-index={item_index}
                  data-move-id={entry.item.id}
                  data-reorder-disabled={to_string(entry.plan_only)}
                  data-row-check
                  class="row-highlight hl flex cursor-pointer flex-wrap items-center gap-3 px-4 py-2"
                >
                  <button
                    type="button"
                    phx-click="toggle_master"
                    phx-value-id={entry.item.id}
                    data-row-check-button
                    data-offline-requires-network
                    aria-label={
                      if entry.checked,
                        do: "Remove #{entry.item.name} from the list",
                        else: "Add #{entry.item.name} to the list"
                    }
                    class={[
                      "btn btn-circle btn-xs flex h-6 w-6 min-h-0 min-w-0 shrink-0 items-center justify-center rounded-full p-0",
                      entry.checked && "btn-success",
                      !entry.checked && "btn-outline"
                    ]}
                  >
                    <.icon :if={entry.checked} name="hero-check" class="size-3" />
                  </button>

                  <div class="min-w-0 flex-1">
                    <p class="truncate">{entry.item.name}</p>
                    <span :if={entry.plan_only} class="badge badge-ghost badge-xs">from plan</span>
                  </div>

                  <span
                    :if={!entry.plan_only}
                    class="drag-handle-hit"
                    draggable="true"
                    data-drag-handle
                    role="button"
                    tabindex="0"
                    aria-label={"Drag #{entry.item.name} to another category"}
                    title="Drag to another category"
                  ></span>

                  <form
                    id={"master-default-#{entry.item.id}"}
                    phx-change="set_master_default"
                    phx-submit="set_master_default"
                    class="flex items-center gap-1"
                  >
                    <input type="hidden" name="master[id]" value={entry.item.id} />
                    <label for={"master-qty-#{entry.item.id}"} class="sr-only">
                      Default quantity for {entry.item.name}
                    </label>
                    <input
                      id={"master-qty-#{entry.item.id}"}
                      type="number"
                      name="master[quantity]"
                      value={
                        entry.item.default_quantity && format_quantity(entry.item.default_quantity)
                      }
                      min="0"
                      step="any"
                      placeholder="Qty"
                      phx-debounce="400"
                      class="input input-bordered input-xs w-20"
                    />
                    <label for={"master-unit-#{entry.item.id}"} class="sr-only">
                      Default unit for {entry.item.name}
                    </label>
                    <input
                      id={"master-unit-#{entry.item.id}"}
                      type="text"
                      name="master[unit]"
                      value={entry.item.unit}
                      maxlength="24"
                      placeholder="unit"
                      phx-debounce="400"
                      class="input input-bordered input-xs w-24"
                    />
                  </form>
                </li>
              </ul>
            </section>
          </div>
        <% else %>
          <div :if={@items == []} class="index-card">
            <.empty_state icon="hero-shopping-cart" title="The list is empty">
              Add an item above, or approve a week plan to pull in its core ingredients.
              <:action>
                <.link navigate={~p"/plans"} class="btn btn-primary btn-sm">Open week plans</.link>
              </:action>
            </.empty_state>
          </div>

          <p
            :if={@items != [] and not Enum.any?(@groups, fn {_category, items} -> items != [] end)}
            class="rounded-field bg-base-200 p-3 text-sm muted"
          >
            Nothing in this view. Try “All”.
          </p>

          <div
            :if={@items != [] and Enum.any?(@groups, fn {_category, items} -> items != [] end)}
            id="shopping-categories"
            class="space-y-3"
            phx-hook="IngredientReorder"
            data-reorder-scope
            data-reorder-event="reorder_categories"
            data-reorder-items="[data-category-row]"
            data-reorder-index="data-category-index"
            data-reorder-local-key={"shopping-categories-#{@current_user.id}"}
            data-reorder-id-attribute="data-reorder-id"
          >
            <section
              :for={{{category, items}, index} <- Enum.with_index(@groups)}
              id={"shopping-category-#{category}"}
              data-category-row
              data-category-index={index}
              data-reorder-id={category}
              draggable="true"
              class="index-card"
            >
              <header class="flex items-center justify-between gap-2 border-b border-base-200 px-4 py-2">
                <div class="flex min-w-0 items-center gap-2">
                  <span
                    class="drag-handle-hit"
                    draggable="true"
                    data-drag-handle
                    role="button"
                    tabindex="0"
                    aria-label={"Drag #{category_label(category)} category"}
                    title="Drag to reorder category"
                  ></span>
                  <h2 class="truncate text-sm font-semibold uppercase tracking-wide">
                    {category_label(category)}
                  </h2>
                </div>
                <span class="text-xs opacity-60">{length(items)}</span>
              </header>

              <ul
                id={"shopping-category-list-#{category}"}
                class="min-h-12 divide-y divide-base-200"
                phx-hook="IngredientReorder"
                data-reorder-scope
                data-reorder-event="reorder_items"
                data-reorder-move-event="move_item_category"
                data-reorder-accept="move_item_category"
                data-reorder-move-mode="shopping"
                data-reorder-internal="false"
                data-reorder-items="[data-item-row]"
                data-reorder-index="data-item-index"
                data-reorder-section={category}
              >
                <li
                  :if={items == []}
                  class="px-4 py-3 text-xs muted"
                >
                  Nothing yet.
                </li>

                <li
                  :for={{item, item_index} <- Enum.with_index(items)}
                  id={"shopping-item-#{item.id}"}
                  data-item-row
                  data-item-index={item_index}
                  data-move-id={item.id}
                  data-item-uuid={item.uuid}
                  data-reorder-disabled={to_string(item.source == :plan_generated)}
                  data-row-check
                  class="row-highlight hl flex cursor-pointer flex-wrap items-center gap-3 px-4 py-2"
                >
                  <button
                    type="button"
                    phx-click="toggle"
                    phx-value-id={item.id}
                    data-row-check-button
                    data-outbox="check"
                    data-item-uuid={item.uuid}
                    data-checked={to_string(item.checked)}
                    aria-label={if item.checked, do: "Mark as to buy", else: "Mark as bought"}
                    class={[
                      "btn btn-circle btn-xs flex h-6 w-6 min-h-0 min-w-0 shrink-0 items-center justify-center rounded-full p-0",
                      item.checked && "btn-success",
                      !item.checked && "btn-outline"
                    ]}
                  >
                    <.icon :if={item.checked} name="hero-check" class="size-3" />
                  </button>

                  <div class="min-w-0 flex-1">
                    <p class={["truncate", item.checked && "line-through opacity-60"]}>
                      {item.name}
                    </p>
                    <p class="text-xs opacity-60">
                      <span :if={item.quantity}>{format_quantity(item.quantity)}</span>
                      <span :if={item.unit}>{item.unit}</span>
                      <span :if={item.quantity == nil and item.notes} class="truncate">
                        {item.notes}
                      </span>
                      <span
                        :if={item.source == :plan_generated}
                        class="ml-2 badge badge-ghost badge-xs"
                      >
                        from plan
                      </span>
                    </p>
                  </div>

                  <span
                    :if={item.source != :plan_generated}
                    class="drag-handle-hit"
                    draggable="true"
                    data-drag-handle
                    role="button"
                    tabindex="0"
                    aria-label={"Drag #{item.name} to another category"}
                    title="Drag to another category"
                  ></span>

                  <button
                    :if={item.source != :plan_generated}
                    type="button"
                    phx-click="delete"
                    phx-value-id={item.id}
                    data-outbox="delete"
                    data-item-uuid={item.uuid}
                    data-confirm="Remove this item?"
                    aria-label="Remove item"
                    class="btn btn-ghost btn-xs"
                  >
                    <.icon name="hero-x-mark" class="size-4" />
                  </button>
                </li>
              </ul>
            </section>
          </div>
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  # ---------------------------------------------------------------------------
  # State
  # ---------------------------------------------------------------------------

  defp load(socket) do
    socket |> assign(:items, ShoppingList.list_items()) |> reload_items()
  end

  defp reload_items(socket) do
    items = socket.assigns.items
    filter = socket.assigns.filter
    master_entries = ShoppingList.list_master_entries()

    socket
    |> assign(:groups, ShoppingList.grouped_by_category(filter_items(items, filter)))
    |> assign(:master_groups, group_master_entries(master_entries))
    |> assign(:counts, %{
      to_buy: Enum.count(items, &(not &1.checked)),
      bought: Enum.count(items, & &1.checked),
      master: length(master_entries)
    })
  end

  defp group_master_entries(entries) do
    order =
      Map.new(Enum.with_index(Categories.categories()), fn {category, index} ->
        {category, index}
      end)

    entries
    |> Enum.group_by(& &1.item.category)
    |> Enum.sort_by(fn {category, _entries} -> Map.get(order, category, 99) end)
    |> Enum.map(fn {category, entries} ->
      {category, Enum.sort_by(entries, & &1.item.name)}
    end)
  end

  defp assign_items(socket, items) do
    socket |> assign(:items, items) |> reload_items()
  end

  defp filter_items(items, :list), do: items
  defp filter_items(_items, :master), do: []

  # ---------------------------------------------------------------------------
  # Writes
  # ---------------------------------------------------------------------------

  defp toggle(socket, user, id) do
    case Enum.find(socket.assigns.items, &(&1.id == id)) do
      nil ->
        {:noreply, socket |> load() |> put_flash(:error, "That item no longer exists.")}

      item ->
        previous = socket.assigns.items

        optimistic =
          Enum.map(previous, &if(&1.id == item.id, do: %{&1 | checked: !&1.checked}, else: &1))

        socket = assign_items(socket, optimistic)

        case ShoppingList.toggle_item(item.id, user, item.checked) do
          {:ok, _item} ->
            {:noreply, load(socket)}

          {:error, :stale} ->
            {:noreply,
             socket
             |> assign_items(previous)
             |> load()
             |> put_flash(:error, "Someone else changed that item. The list was refreshed.")}

          {:error, _reason} ->
            {:noreply,
             socket
             |> assign_items(previous)
             |> put_flash(:error, "Could not update that item.")}
        end
    end
  end

  defp add_item(socket, user, params) do
    attrs = %{
      name: params["name"],
      quantity: params["quantity"],
      unit: params["unit"],
      category: params["category"]
    }

    case ShoppingList.add_item(attrs, user) do
      {:ok, _item} ->
        {:noreply,
         socket
         |> assign(:form, empty_form())
         |> assign(:form_errors, [])
         |> load()
         |> put_flash(:info, "Added to the list.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(:form, form_from_params(params))
         |> assign(:form_errors, errors_on(changeset))}

      {:error, :name_required} ->
        {:noreply,
         socket
         |> assign(:form, form_from_params(params))
         |> assign(:form_errors, ["Enter an item name."])}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not add that item.")}
    end
  end

  defp move_dragged_item(socket, user, %{"item_id" => item_id, "category_id" => category}) do
    category = to_string(category)

    if category in Enum.map(socket.assigns.categories, &to_string/1) do
      case ShoppingList.get_item(parse_id(item_id)) do
        nil ->
          {:noreply, socket |> load() |> put_flash(:error, "That item no longer exists.")}

        %{source: :plan_generated} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "Plan items follow the approved plan category. Edit or unapprove the plan to change it."
           )}

        item ->
          update_category(socket, user, item, category)
      end
    else
      {:noreply, put_flash(socket, :error, "Unknown category.")}
    end
  end

  defp move_dragged_item(socket, _user, _params) do
    {:noreply, put_flash(socket, :error, "Could not move that item.")}
  end

  defp move_dragged_master_item(socket, user, %{"item_id" => item_id, "category_id" => category}) do
    category = to_string(category)

    if category in Enum.map(socket.assigns.categories, &to_string/1) do
      case ShoppingList.move_master_item(parse_id(item_id), category, user) do
        {:ok, _master} ->
          {:noreply, load(socket)}

        {:error, :not_found} ->
          {:noreply, socket |> load() |> put_flash(:error, "That master item no longer exists.")}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply, put_flash(socket, :error, errors_on(changeset) |> Enum.join(", "))}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, "Could not move that master item.")}
      end
    else
      {:noreply, put_flash(socket, :error, "Unknown category.")}
    end
  end

  defp move_dragged_master_item(socket, _user, _params) do
    {:noreply, put_flash(socket, :error, "Could not move that master item.")}
  end

  defp update_category(socket, user, item, category) do
    case ShoppingList.update_item(item, %{category: category}, user) do
      {:ok, _item} ->
        {:noreply, load(socket)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, put_flash(socket, :error, errors_on(changeset) |> Enum.join(", "))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not move that item.")}
    end
  end

  # Bulk clear is optimistic: bought rows disappear immediately, then reconcile
  # with the server result.
  defp clear_bought(socket, user) do
    previous = socket.assigns.items
    optimistic = Enum.reject(previous, & &1.checked)
    socket = assign_items(socket, optimistic)

    case ShoppingList.clear_bought(user) do
      {:ok, count} ->
        {:noreply,
         socket
         |> load()
         |> put_flash(:info, "Cleared #{count} bought item(s).")}

      {:error, _reason} ->
        {:noreply,
         socket
         |> assign_items(previous)
         |> put_flash(:error, "Could not clear bought items.")}
    end
  end

  defp delete_item(socket, user, id) do
    case ShoppingList.get_item(id) do
      nil ->
        {:noreply, socket |> load() |> put_flash(:error, "That item no longer exists.")}

      item ->
        case ShoppingList.delete_item(item, user) do
          {:ok, _deleted} ->
            {:noreply, socket |> load() |> put_flash(:info, "Item removed.")}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, "Could not remove that item.")}
        end
    end
  end

  defp toggle_master(socket, user, id) do
    case ShoppingList.toggle_master_item(id, user) do
      {:ok, :added, _item} ->
        {:noreply, socket |> load() |> put_flash(:info, "Added to the list.")}

      {:ok, :removed, _count} ->
        {:noreply, socket |> load() |> put_flash(:info, "Removed from the list.")}

      {:error, :plan_generated_item} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "That item comes from an approved plan. Edit or unapprove the plan to remove it."
         )}

      {:error, :not_found} ->
        {:noreply, socket |> load() |> put_flash(:error, "That master item no longer exists.")}

      {:error, _reason} ->
        {:noreply, socket |> load() |> put_flash(:error, "Could not update the list.")}
    end
  end

  defp set_master_default(socket, user, params) do
    attrs = %{default_quantity: params["quantity"], unit: params["unit"]}

    case ShoppingList.update_master_item(parse_id(params["id"]), attrs, user) do
      {:ok, _item} ->
        {:noreply, load(socket)}

      {:error, %Ecto.Changeset{}} ->
        {:noreply,
         socket
         |> load()
         |> put_flash(:error, "Enter a valid default quantity.")}

      {:error, _reason} ->
        {:noreply, socket |> load() |> put_flash(:error, "Could not save that default.")}
    end
  end

  # ---------------------------------------------------------------------------
  # Offline replay
  # ---------------------------------------------------------------------------

  defp replay_outbox(socket, user, operations) do
    case ShoppingList.replay_batch(operations, user) do
      {:ok, results} ->
        payload = %{
          results: Enum.map(results, &replay_result_payload/1),
          applied: Enum.count(results, &(&1.status == :applied)),
          rejected: Enum.count(results, &(&1.status in [:rejected, :forbidden]))
        }

        {:reply, payload, socket |> load() |> replay_flash(payload)}

      {:error, :batch_too_large} ->
        {:reply, too_many_payload(),
         put_flash(socket, :error, "Too many queued changes; sync in smaller batches.")}

      {:error, _reason} ->
        {:reply, error_payload(operations, "forbidden", "forbidden"),
         put_flash(socket, :error, "Sign in to sync queued changes.")}
    end
  end

  defp replay_flash(socket, %{rejected: rejected}) when rejected > 0 do
    put_flash(socket, :error, "#{rejected} queued change(s) were rejected and dropped.")
  end

  defp replay_flash(socket, _payload), do: socket

  defp replay_result_payload(result) do
    %{
      index: result.index,
      op: encode_atom(result.op),
      uuid: result.uuid,
      status: encode_atom(result.status),
      reason: encode_atom(result.reason)
    }
  end

  defp error_payload(operations, status, reason) do
    results =
      operations
      |> Enum.with_index()
      |> Enum.map(fn {_operation, index} ->
        %{index: index, op: nil, uuid: nil, status: status, reason: reason}
      end)

    %{
      results: results,
      applied: 0,
      rejected: length(operations),
      error: reason
    }
  end

  defp too_many_payload do
    %{results: [], applied: 0, rejected: 0, error: "batch_too_large"}
  end

  defp encode_atom(nil), do: nil
  defp encode_atom(value) when is_atom(value), do: Atom.to_string(value)
  defp encode_atom(value), do: to_string(value)

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp empty_form, do: %{name: "", quantity: "", unit: "", category: ""}

  defp form_from_params(params) do
    %{
      name: params["name"] || "",
      quantity: params["quantity"] || "",
      unit: params["unit"] || "",
      category: params["category"] || ""
    }
  end

  defp errors_on(%Ecto.Changeset{} = changeset) do
    Enum.map(changeset.errors, fn {field, {message, _opts}} -> "#{field} #{message}" end)
  end

  defp format_quantity(%Decimal{} = quantity) do
    quantity
    |> Decimal.normalize()
    |> Decimal.to_string(:normal)
  end

  defp format_quantity(other), do: to_string(other)

  defp category_label(category) do
    category |> Categories.label() |> String.capitalize()
  end

  @max_id 9_007_199_254_740_991

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {value, ""} when value >= 0 and value <= @max_id -> value
      _ -> -1
    end
  end

  defp parse_id(id) when is_integer(id) and id >= 0 and id <= @max_id, do: id
  defp parse_id(_id), do: -1

  defp unauthenticated(socket) do
    {:noreply, put_flash(socket, :error, "Sign in to continue.")}
  end
end

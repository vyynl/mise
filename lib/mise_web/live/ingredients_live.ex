defmodule MiseWeb.IngredientsLive do
  @moduledoc """
  Ingredient catalog: search, manual creation, and review of generic stubs
  created by recipe imports.

  Any signed-in household member may curate the catalog; there is no separate
  ingredient-admin role. Reviewing a `:generic_pending_review` record promotes
  it to a manual record.
  """

  use MiseWeb, :live_view

  alias Mise.Ingredients
  alias Mise.Ingredients.{Categories, Ingredient, NutritionLabel}

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Pantry")
      |> assign(:query, "")
      |> assign(:category, "")
      |> assign(:filter_unit, nil)
      |> assign(:filter_perishable, nil)
      |> assign(:filter_source, nil)
      |> assign(:unit_options, [])
      |> assign(:editing, nil)
      |> assign(:editor_open, false)
      |> assign(:editor_nonce, 0)
      |> assign(:form_category, "produce")
      |> assign(:form_unit, "")
      |> assign(:show_spice_nutrition, false)
      |> assign(:merge_source, nil)
      |> assign(:merge_targets, [])
      |> assign(:merge_open, false)
      |> assign(:merge_nonce, 0)
      |> assign(:actions_ingredient, nil)
      |> assign(:form_errors, [])
      |> assign(:show_nutrition, socket.assigns.current_user.show_nutrition)
      |> assign(:ingredients, [])
      |> assign(:pending_count, 0)
      |> assign(:selected_ids, MapSet.new())
      |> assign(:review_queue, [])
      |> assign(:review_queue_index, 0)

    if connected?(socket) do
      Mise.Planning.subscribe(socket.assigns.current_user.id)
      {:ok, load(socket)}
    else
      {:ok, socket}
    end
  end

  @impl true
  def handle_info(:nutrition_changed, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} ->
        {:noreply,
         socket
         |> assign(:current_user, user)
         |> assign(:show_nutrition, user.show_nutrition)
         |> load()}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("search", params, socket) do
    socket =
      socket
      |> assign(:query, params["query"] || "")
      |> load()

    {:noreply, socket}
  end

  def handle_event("filter_changed", %{"filter" => params}, socket) do
    socket =
      socket
      |> maybe_assign_filter(:filter_unit, params["unit"])
      |> maybe_assign_filter(:filter_perishable, params["perishable"])
      |> maybe_assign_filter(:filter_source, params["source"])
      |> maybe_assign_filter(:category, params["category"])
      |> load()

    {:noreply, socket}
  end

  def handle_event("clear_filters", _params, socket) do
    {:noreply,
     socket
     |> assign(:category, "")
     |> assign(:filter_unit, nil)
     |> assign(:filter_perishable, nil)
     |> assign(:filter_source, nil)
     |> load()}
  end

  def handle_event("review_pending", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} ->
        case Ingredients.list_pending_review() do
          [] ->
            {:noreply, put_flash(socket, :info, "No ingredients need review right now.")}

          pending ->
            ids = Enum.map(pending, & &1.id)

            {:noreply,
             socket
             |> assign(:filter_source, "pending")
             |> load()
             |> start_review_queue(ids)}
        end

      {:error, _reason} ->
        unauthenticated(socket)
    end
  end

  def handle_event("toggle_select", %{"id" => id}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} ->
        id = parse_id(id)
        selected = socket.assigns.selected_ids

        selected =
          if MapSet.member?(selected, id) do
            MapSet.delete(selected, id)
          else
            MapSet.put(selected, id)
          end

        {:noreply, assign(socket, :selected_ids, selected)}

      {:error, _reason} ->
        unauthenticated(socket)
    end
  end

  def handle_event("toggle_select_all", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} ->
        visible_ids = MapSet.new(Enum.map(socket.assigns.ingredients, & &1.id))
        selected = socket.assigns.selected_ids

        selected =
          if MapSet.size(visible_ids) > 0 and MapSet.subset?(visible_ids, selected) do
            MapSet.difference(selected, visible_ids)
          else
            MapSet.union(selected, visible_ids)
          end

        {:noreply, assign(socket, :selected_ids, selected)}

      {:error, _reason} ->
        unauthenticated(socket)
    end
  end

  def handle_event("clear_selection", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> {:noreply, assign(socket, :selected_ids, MapSet.new())}
      {:error, _reason} -> unauthenticated(socket)
    end
  end

  def handle_event("review_selected", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} ->
        ids =
          socket.assigns.ingredients
          |> Enum.filter(&MapSet.member?(socket.assigns.selected_ids, &1.id))
          |> Enum.map(& &1.id)

        if ids == [] do
          {:noreply, put_flash(socket, :error, "Select at least one ingredient to review.")}
        else
          {:noreply, socket |> load() |> start_review_queue(ids)}
        end

      {:error, _reason} ->
        unauthenticated(socket)
    end
  end

  def handle_event("delete_selected", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> delete_selected_ingredients(socket)
      {:error, _reason} -> unauthenticated(socket)
    end
  end

  def handle_event("skip_queue", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} ->
        if socket.assigns.review_queue == [] do
          {:noreply, socket}
        else
          {:noreply, socket |> load() |> continue_or_finish_queue("Review queue complete.")}
        end

      {:error, _reason} ->
        unauthenticated(socket)
    end
  end

  def handle_event("create", %{"ingredient" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> create_ingredient(socket, params)
      _ -> unauthenticated(socket)
    end
  end

  def handle_event("open_new_ingredient", _params, socket) do
    {:noreply,
     socket
     |> assign(:editing, nil)
     |> assign(:editor_open, true)
     |> assign(:editor_nonce, socket.assigns.editor_nonce + 1)
     |> assign(:form_category, "produce")
     |> assign(:form_unit, "")
     |> assign(:show_spice_nutrition, false)
     |> assign(:form_errors, [])
     |> assign(:review_queue, [])
     |> assign(:review_queue_index, 0)}
  end

  def handle_event("category_changed", %{"ingredient" => %{"category" => category}}, socket) do
    {:noreply,
     socket
     |> assign(:form_category, category)
     |> assign(:show_spice_nutrition, false)}
  end

  def handle_event("unit_changed", %{"ingredient" => %{"default_unit" => unit}}, socket) do
    {:noreply, assign(socket, :form_unit, unit || "")}
  end

  def handle_event("toggle_spice_nutrition", _params, socket) do
    {:noreply, assign(socket, :show_spice_nutrition, not socket.assigns.show_spice_nutrition)}
  end

  def handle_event("edit", %{"id" => id}, socket) do
    case {MiseWeb.LiveAuth.authorize(socket), Ingredients.get_ingredient(parse_id(id))} do
      {{:ok, _user}, %Ingredient{} = ingredient} ->
        {:noreply,
         socket
         |> assign(:review_queue, [])
         |> assign(:review_queue_index, 0)
         |> open_ingredient_editor(ingredient, true)}

      {{:ok, _user}, nil} ->
        {:noreply, put_flash(socket, :error, "Ingredient not found.")}

      {{:error, _reason}, _ingredient} ->
        unauthenticated(socket)
    end
  end

  def handle_event("open_actions", %{"id" => id}, socket) do
    case {MiseWeb.LiveAuth.authorize(socket), Ingredients.get_ingredient(parse_id(id))} do
      {{:ok, _user}, %Ingredient{} = ingredient} ->
        {:noreply, assign(socket, :actions_ingredient, ingredient)}

      {{:ok, _user}, nil} ->
        {:noreply, put_flash(socket, :error, "Ingredient not found.")}

      {{:error, _reason}, _ingredient} ->
        unauthenticated(socket)
    end
  end

  def handle_event("toggle_perishable", %{"id" => id}, socket) do
    with {:ok, _user} <- MiseWeb.LiveAuth.authorize(socket),
         %Ingredient{} = ingredient <- Ingredients.get_ingredient(parse_id(id)) do
      perishable = not ingredient.is_perishable

      case Ingredients.update_ingredient(ingredient, %{
             is_perishable: perishable,
             waste_tracked: perishable
           }) do
        {:ok, _updated} ->
          {:noreply, load(socket)}

        {:error, %Ecto.Changeset{}} ->
          {:noreply,
           socket
           |> load()
           |> put_flash(:error, "Could not update that ingredient.")}
      end
    else
      nil -> {:noreply, put_flash(socket, :error, "Ingredient not found.")}
      {:error, _reason} -> unauthenticated(socket)
    end
  end

  def handle_event("open_merge", %{"id" => id}, socket) do
    case {MiseWeb.LiveAuth.authorize(socket), Ingredients.get_ingredient(parse_id(id))} do
      {{:ok, _user}, %Ingredient{} = ingredient} ->
        targets =
          Ingredients.list_ingredients()
          |> Enum.reject(&(&1.id == ingredient.id))

        {:noreply,
         socket
         |> assign(:merge_source, ingredient)
         |> assign(:merge_targets, targets)
         |> assign(:merge_open, true)
         |> assign(:merge_nonce, socket.assigns.merge_nonce + 1)
         |> assign(:form_errors, [])}

      {{:ok, _user}, nil} ->
        {:noreply, put_flash(socket, :error, "Ingredient not found.")}

      {{:error, _reason}, _ingredient} ->
        unauthenticated(socket)
    end
  end

  def handle_event("cancel_merge", _params, socket) do
    {:noreply,
     socket
     |> assign(:merge_source, nil)
     |> assign(:merge_targets, [])
     |> assign(:merge_open, false)}
  end

  def handle_event("merge", %{"merge" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> merge_ingredient(socket, params)
      _ -> unauthenticated(socket)
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> delete_ingredient(socket, id)
      _ -> unauthenticated(socket)
    end
  end

  def handle_event("cancel_edit", _params, socket) do
    {:noreply,
     socket
     |> assign(:editing, nil)
     |> assign(:editor_open, false)
     |> assign(:review_queue, [])
     |> assign(:review_queue_index, 0)
     |> push_event("slot-saved", %{})}
  end

  def handle_event("update", %{"ingredient" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> update_ingredient(socket, params)
      _ -> unauthenticated(socket)
    end
  end

  defp create_ingredient(socket, params) do
    case Ingredients.create_ingredient(attrs(params, socket.assigns.show_nutrition)) do
      {:ok, ingredient} ->
        {:noreply,
         socket
         |> load()
         |> assign(:editor_open, false)
         |> assign(:form_errors, [])
         |> push_event("slot-saved", %{})
         |> put_flash(:info, "Added #{ingredient.canonical_name}.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(:editor_nonce, socket.assigns.editor_nonce + 1)
         |> assign(:form_errors, error_messages(changeset))}
    end
  end

  defp update_ingredient(socket, params) do
    case socket.assigns.editing do
      %Ingredient{} = ingredient -> persist_ingredient(socket, ingredient, params)
      _ -> {:noreply, put_flash(socket, :error, "Choose an ingredient to edit first.")}
    end
  end

  defp persist_ingredient(socket, ingredient, params) do
    case Ingredients.confirm_ingredient(ingredient, attrs(params, socket.assigns.show_nutrition)) do
      {:ok, updated} ->
        had_queue = socket.assigns.review_queue != []

        finish_flash =
          if had_queue,
            do: "Updated #{updated.canonical_name}. Review queue complete.",
            else: "Updated #{updated.canonical_name}."

        {:noreply,
         socket
         |> assign(:form_errors, [])
         |> load()
         |> continue_or_finish_queue(finish_flash)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(:editor_nonce, socket.assigns.editor_nonce + 1)
         |> assign(:form_errors, error_messages(changeset))}
    end
  end

  defp start_review_queue(socket, ids) do
    case next_queue_entry(ids, 0) do
      {ingredient, index} ->
        socket
        |> assign(:review_queue, ids)
        |> assign(:review_queue_index, index)
        |> open_ingredient_editor(ingredient, true)

      nil ->
        socket
        |> assign(:review_queue, [])
        |> assign(:review_queue_index, 0)
        |> put_flash(:error, "Those ingredients no longer exist.")
    end
  end

  defp open_ingredient_editor(socket, ingredient, reopen?) do
    socket =
      socket
      |> assign(:editing, ingredient)
      |> assign(:editor_open, true)
      |> assign(:form_category, Atom.to_string(ingredient.category))
      |> assign(:form_unit, ingredient.default_unit || "")
      |> assign(:show_spice_nutrition, false)
      |> assign(:form_errors, [])

    if reopen? do
      assign(socket, :editor_nonce, socket.assigns.editor_nonce + 1)
    else
      socket
    end
  end

  defp continue_or_finish_queue(socket, finish_flash) do
    next_index = socket.assigns.review_queue_index + 1

    case next_queue_entry(socket.assigns.review_queue, next_index) do
      {ingredient, index} ->
        socket
        |> assign(:review_queue_index, index)
        |> open_ingredient_editor(ingredient, false)

      nil ->
        socket
        |> assign(:editing, nil)
        |> assign(:editor_open, false)
        |> assign(:review_queue, [])
        |> assign(:review_queue_index, 0)
        |> push_event("slot-saved", %{})
        |> put_flash(:info, finish_flash)
    end
  end

  defp next_queue_entry(queue, index) when index < length(queue) do
    case Ingredients.get_ingredient(Enum.at(queue, index)) do
      %Ingredient{} = ingredient -> {ingredient, index}
      nil -> next_queue_entry(queue, index + 1)
    end
  end

  defp next_queue_entry(_queue, _index), do: nil

  defp merge_ingredient(socket, params) do
    source = Ingredients.get_ingredient(parse_id(params["source_id"]))
    target = Ingredients.get_ingredient(parse_id(params["target_id"]))

    case Ingredients.merge_ingredients(source, target) do
      {:ok, merged} ->
        {:noreply,
         socket
         |> assign(:merge_source, nil)
         |> assign(:merge_targets, [])
         |> assign(:merge_open, false)
         |> assign(:form_errors, [])
         |> load()
         |> put_flash(:info, "Merged into #{merged.canonical_name}.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(:merge_nonce, socket.assigns.merge_nonce + 1)
         |> assign(:form_errors, error_messages(changeset))}

      {:error, :same_ingredient} ->
        {:noreply, put_flash(socket, :error, "Choose a different ingredient to merge into.")}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "That ingredient no longer exists.")}
    end
  end

  defp delete_ingredient(socket, id) do
    case Ingredients.get_ingredient(parse_id(id)) do
      nil ->
        {:noreply, put_flash(socket, :error, "That ingredient no longer exists.")}

      ingredient ->
        case Ingredients.delete_ingredient(ingredient) do
          {:ok, deleted} ->
            {:noreply,
             socket
             |> assign(:actions_ingredient, nil)
             |> load()
             |> put_flash(:info, "Deleted #{deleted.canonical_name}.")}

          {:error, %Ecto.Changeset{} = changeset} ->
            {:noreply,
             socket
             |> assign(:form_errors, error_messages(changeset))
             |> put_flash(:error, "Could not delete that ingredient.")}
        end
    end
  end

  defp delete_selected_ingredients(socket) do
    ids = MapSet.to_list(socket.assigns.selected_ids)
    {deleted, failed} = Ingredients.delete_ingredients(ids)

    socket =
      socket
      |> assign(:selected_ids, MapSet.new())
      |> load()

    socket =
      cond do
        deleted != [] and failed == [] ->
          count = length(deleted)
          noun = if count == 1, do: "ingredient", else: "ingredients"
          put_flash(socket, :info, "Deleted #{count} #{noun}.")

        deleted != [] ->
          put_flash(
            socket,
            :error,
            "Deleted #{length(deleted)}; could not delete #{length(failed)} ingredients."
          )

        failed != [] ->
          put_flash(socket, :error, "Could not delete the selected ingredients.")

        true ->
          put_flash(socket, :info, "Nothing was selected.")
      end

    {:noreply, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={:ingredients}>
      <.page_header>
        Pantry
        <:subtitle>
          Pantry ingredients and per-100g records. Herbs and spices are zeroed.
        </:subtitle>
        <:meta>
          <span>{length(@ingredients)} shown</span>
        </:meta>
        <:actions>
          <.link navigate={~p"/ingredients/scan"} class="btn btn-outline btn-sm">
            <.icon name="hero-camera" class="size-4" /> Scan barcode
          </.link>
          <button
            type="button"
            class="btn btn-primary btn-sm"
            phx-click={JS.push("open_new_ingredient") |> open_drawer("ingredient-editor")}
            aria-controls="ingredient-editor"
          >
            <.icon name="hero-plus" class="size-4" /> Add ingredient
          </button>
        </:actions>
      </.page_header>

      <section
        :if={@pending_count > 0}
        class="mt-4 flex flex-wrap items-center justify-between gap-3 rounded-field border border-warning/50 bg-warning/10 p-3 text-sm"
      >
        <p>
          <span class="font-semibold">{@pending_count}</span>
          {if @pending_count == 1, do: "ingredient needs", else: "ingredients need"} review.
          They were generic-seeded by recipe imports. Add purchase details or scan the package.
        </p>
        <button type="button" class="btn btn-warning btn-sm" phx-click="review_pending">
          <.icon name="hero-clipboard-document-check" class="size-4" /> Review now
        </button>
      </section>

      <.section_card class="mt-4">
        <.toolbar label="Filter pantry">
          <form
            id="ingredient-search"
            phx-change="search"
            phx-submit="search"
            phx-debounce="200"
            class="flex min-w-0 flex-1 flex-wrap gap-2"
          >
            <.field for="ingredient-query" label="Search" class="min-w-0 flex-1">
              <input
                id="ingredient-query"
                type="search"
                name="query"
                value={@query}
                placeholder="Search ingredients…"
                class="input input-bordered input-sm w-full"
              />
            </.field>
          </form>
        </.toolbar>
      </.section_card>

      <.section_card class="mt-4">
        <div
          :if={MapSet.size(@selected_ids) > 0}
          id="pantry-selection-bar"
          class="mb-3 flex flex-wrap items-center justify-between gap-2 rounded-field border border-primary/30 bg-primary/5 p-2"
        >
          <p class="text-sm font-medium" aria-live="polite">
            {MapSet.size(@selected_ids)} selected
          </p>
          <div class="flex flex-wrap items-center gap-2">
            <button type="button" class="btn btn-outline btn-sm" phx-click="review_selected">
              <.icon name="hero-clipboard-document-check" class="size-4" /> Review selected
            </button>
            <button
              type="button"
              class="btn btn-error btn-outline btn-sm"
              phx-click="delete_selected"
              data-confirm={delete_selected_confirm(MapSet.size(@selected_ids))}
            >
              <.icon name="hero-trash" class="size-4" /> Delete selected
            </button>
            <button type="button" class="btn btn-ghost btn-sm" phx-click="clear_selection">
              Clear
            </button>
          </div>
        </div>

        <div class="table-wrap">
          <div
            :if={@category != "" || @filter_unit || @filter_perishable || @filter_source}
            class="mb-2 flex flex-wrap items-center gap-2 text-xs"
          >
            <span class="eyebrow">Active filters</span>
            <.badge :if={@category != ""} tone={:muted}>
              category: {category_filter_label(@category)}
            </.badge>
            <.badge :if={@filter_unit} tone={:muted}>unit: {@filter_unit}</.badge>
            <.badge :if={@filter_perishable} tone={:muted}>
              perishable: {@filter_perishable}
            </.badge>
            <.badge :if={@filter_source} tone={:muted}>
              source: {source_label_filter(@filter_source)}
            </.badge>
            <button type="button" class="btn btn-ghost btn-xs" phx-click="clear_filters">
              Clear
            </button>
          </div>
          <table class="table table-sm pantry-table">
            <caption class="sr-only">Ingredient catalog</caption>
            <thead>
              <tr>
                <th scope="col" class="pantry-select-cell align-middle text-center">
                  <input
                    type="checkbox"
                    class="checkbox checkbox-sm"
                    checked={all_shown_selected?(@ingredients, @selected_ids)}
                    disabled={@ingredients == []}
                    phx-click="toggle_select_all"
                    aria-label="Select all shown ingredients"
                    title="Select all shown ingredients"
                  />
                </th>
                <th scope="col" class="align-top text-center">
                  <span class="block">Ingredient</span>
                </th>
                <th scope="col" class="min-w-32 align-top text-center">
                  <span class="block">Category</span>
                  <select
                    name="filter[category]"
                    phx-change="filter_changed"
                    class="select select-ghost select-xs mt-1 w-full text-center"
                    aria-label="Filter by category"
                  >
                    <option value="" selected={@category == ""}>All</option>
                    <option
                      :for={category <- Ingredient.categories()}
                      value={category}
                      selected={@category == Atom.to_string(category)}
                    >
                      {category_label(category)}
                    </option>
                  </select>
                </th>
                <th scope="col" class="min-w-32 align-top text-center">
                  <span class="block">Purchase unit</span>
                  <select
                    name="filter[unit]"
                    phx-change="filter_changed"
                    class="select select-ghost select-xs mt-1 w-full text-center"
                    aria-label="Filter by purchase unit"
                  >
                    <option value="" selected={is_nil(@filter_unit)}>All</option>
                    <option value="missing" selected={@filter_unit == "missing"}>
                      Missing (null)
                    </option>
                    <option value="set" selected={@filter_unit == "set"}>Has unit</option>
                    <option
                      :for={unit <- @unit_options}
                      value={unit}
                      selected={@filter_unit == unit}
                    >
                      {unit}
                    </option>
                  </select>
                </th>
                <th scope="col" class="align-top text-center">
                  <span class="block">Servings / container</span>
                </th>
                <th scope="col" class="align-top text-center">
                  <span class="block">Purchase weight</span>
                </th>
                <th scope="col" class="min-w-32 align-top text-center">
                  <span class="block">Perishable</span>
                  <select
                    name="filter[perishable]"
                    phx-change="filter_changed"
                    class="select select-ghost select-xs mt-1 w-full text-center"
                    aria-label="Filter by perishable"
                  >
                    <option value="" selected={is_nil(@filter_perishable)}>All</option>
                    <option value="yes" selected={@filter_perishable == "yes"}>Perishable</option>
                    <option value="no" selected={@filter_perishable == "no"}>Shelf-stable</option>
                  </select>
                </th>
                <th scope="col" class="min-w-32 align-top text-center">
                  <span class="block">Source</span>
                  <select
                    name="filter[source]"
                    phx-change="filter_changed"
                    class="select select-ghost select-xs mt-1 w-full text-center"
                    aria-label="Filter by ingredient source"
                  >
                    <option value="" selected={is_nil(@filter_source)}>All</option>
                    <option value="pending" selected={@filter_source == "pending"}>
                      Needs review
                    </option>
                    <option value="manual" selected={@filter_source == "manual"}>Manual</option>
                    <option value="usda" selected={@filter_source == "usda"}>USDA</option>
                    <option value="off" selected={@filter_source == "off"}>Open Food Facts</option>
                    <option value="manual_over_off" selected={@filter_source == "manual_over_off"}>
                      Manual (from OFF)
                    </option>
                  </select>
                </th>
                <th scope="col" class="align-top text-center">
                  <span class="sr-only">Actions</span>
                </th>
              </tr>
            </thead>
            <tbody>
              <tr :for={ingredient <- @ingredients}>
                <td class="pantry-select-cell align-middle text-center">
                  <input
                    type="checkbox"
                    class="checkbox checkbox-sm"
                    checked={MapSet.member?(@selected_ids, ingredient.id)}
                    phx-click="toggle_select"
                    phx-value-id={ingredient.id}
                    aria-label={"Select #{ingredient.canonical_name}"}
                  />
                </td>
                <td
                  class="pantry-cell-link align-middle text-center"
                  phx-click={
                    JS.push("edit", value: %{"id" => ingredient.id})
                    |> open_drawer("ingredient-editor")
                  }
                >
                  <p class="font-medium">{ingredient.canonical_name}</p>
                </td>
                <td
                  class="pantry-cell-link align-middle text-center"
                  phx-click={
                    JS.push("edit", value: %{"id" => ingredient.id})
                    |> open_drawer("ingredient-editor")
                  }
                >
                  {category_label(ingredient.category)}
                </td>
                <td
                  class="pantry-cell-link align-middle text-center"
                  phx-click={
                    JS.push("edit", value: %{"id" => ingredient.id})
                    |> open_drawer("ingredient-editor")
                  }
                >
                  {ingredient.default_unit || "-"}
                </td>
                <td
                  class="pantry-cell-link align-middle text-center"
                  phx-click={
                    JS.push("edit", value: %{"id" => ingredient.id})
                    |> open_drawer("ingredient-editor")
                  }
                >
                  {servings_per_container(ingredient)}
                </td>
                <td
                  class="pantry-cell-link align-middle text-center"
                  phx-click={
                    JS.push("edit", value: %{"id" => ingredient.id})
                    |> open_drawer("ingredient-editor")
                  }
                >
                  {grams_per_unit(ingredient)}
                </td>
                <td class="align-middle text-center">
                  <input
                    type="checkbox"
                    class="checkbox checkbox-sm"
                    checked={ingredient.is_perishable}
                    phx-click="toggle_perishable"
                    phx-value-id={ingredient.id}
                    aria-label={"Toggle perishable for #{ingredient.canonical_name}"}
                  />
                </td>
                <td
                  class="pantry-cell-link align-middle text-center text-xs"
                  phx-click={
                    JS.push("edit", value: %{"id" => ingredient.id})
                    |> open_drawer("ingredient-editor")
                  }
                >
                  {source_label(ingredient.source)}
                </td>
                <td class="align-middle text-center">
                  <div class="hidden items-center justify-center gap-1 sm:flex">
                    <button
                      type="button"
                      class="btn btn-ghost btn-sm"
                      phx-click={
                        JS.push("edit", value: %{"id" => ingredient.id})
                        |> open_drawer("ingredient-editor")
                      }
                      aria-label={"Preview #{ingredient.canonical_name}"}
                    >
                      Preview
                    </button>
                    <button
                      type="button"
                      class="btn btn-ghost btn-sm"
                      phx-click={
                        JS.push("open_merge", value: %{"id" => ingredient.id})
                        |> open_drawer("ingredient-merge")
                      }
                      aria-label={"Merge #{ingredient.canonical_name} into another ingredient"}
                    >
                      Merge
                    </button>
                    <button
                      type="button"
                      class="btn btn-ghost btn-sm text-error"
                      phx-click="delete"
                      phx-value-id={ingredient.id}
                      data-confirm={
                        "Delete #{ingredient.canonical_name}? Recipe lines keep their raw text but lose the catalog link."
                      }
                      aria-label={"Delete #{ingredient.canonical_name}"}
                    >
                      Delete
                    </button>
                  </div>

                  <button
                    type="button"
                    class="btn btn-ghost btn-sm btn-circle sm:hidden"
                    phx-click={
                      JS.push("open_actions", value: %{"id" => ingredient.id})
                      |> open_drawer("ingredient-actions")
                    }
                    aria-label={"Actions for #{ingredient.canonical_name}"}
                  >
                    <.icon name="hero-ellipsis-horizontal" class="size-5" />
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>

        <.empty_state
          :if={@ingredients == []}
          icon="hero-archive-box"
          title="No pantry items match"
        >
          Add one, or scan a barcode to start from a package.
          <:action>
            <button
              type="button"
              class="btn btn-primary btn-sm"
              phx-click={JS.push("open_new_ingredient") |> open_drawer("ingredient-editor")}
            >
              Add ingredient
            </button>
          </:action>
        </.empty_state>
      </.section_card>

      <.drawer
        id="ingredient-editor"
        title={editor_title(@editing, @show_nutrition, @form_category, @show_spice_nutrition)}
      >
        <div
          :if={@editor_open}
          id={"ingredient-editor-open-#{@editor_nonce}"}
          phx-mounted={open_drawer("ingredient-editor")}
        >
        </div>

        <div
          :if={@review_queue != []}
          id="ingredient-review-queue-progress"
          class="mb-3 flex items-center justify-between gap-2 rounded-field border border-base-300 bg-base-200/50 px-3 py-2 text-xs"
        >
          <span class="font-medium">Review queue</span>
          <span>{@review_queue_index + 1} of {length(@review_queue)}</span>
        </div>

        <p
          :for={message <- @form_errors}
          class="mb-3 rounded-field bg-error/10 p-2 text-sm text-error"
        >
          {message}
        </p>

        <div
          :if={@editing && @editing.source == :generic_pending_review}
          class="mb-4 space-y-2 rounded-field border border-warning/40 bg-warning/10 p-3 text-sm"
        >
          <p>
            This ingredient came from a recipe import. Confirm its category, purchase unit and
            grams per unit, or scan the package barcode to start from the label.
          </p>
          <.link navigate={~p"/ingredients/scan"} class="btn btn-outline btn-sm">
            <.icon name="hero-camera" class="size-4" /> Scan barcode
          </.link>
        </div>

        <form
          id="ingredient-form"
          phx-submit={if @editing, do: "update", else: "create"}
          class="grid grid-cols-1 gap-3 sm:grid-cols-2"
        >
          <.ingredient_fields
            ingredient={@editing}
            show_nutrition={@show_nutrition}
            form_category={@form_category}
            form_unit={@form_unit}
            show_spice_nutrition={@show_spice_nutrition}
          />
        </form>
        <:footer>
          <div class="flex flex-wrap items-center justify-end gap-2">
            <button
              :if={@review_queue != []}
              type="button"
              phx-click="skip_queue"
              class="btn btn-ghost btn-sm"
            >
              Skip
            </button>
            <button
              :if={@editing}
              type="button"
              phx-click="cancel_edit"
              class="btn btn-ghost btn-sm"
            >
              {if @review_queue != [], do: "Close queue", else: "Cancel"}
            </button>
            <button type="submit" form="ingredient-form" class="btn btn-primary btn-sm">
              {editor_submit_label(@editing, @review_queue, @review_queue_index)}
            </button>
          </div>
        </:footer>
      </.drawer>

      <.drawer
        id="ingredient-merge"
        title={
          if @merge_source, do: "Merge #{@merge_source.canonical_name}", else: "Merge ingredient"
        }
      >
        <div
          :if={@merge_open}
          id={"ingredient-merge-open-#{@merge_nonce}"}
          phx-mounted={open_drawer("ingredient-merge")}
        >
        </div>

        <p
          :for={message <- @form_errors}
          class="mb-3 rounded-field bg-error/10 p-2 text-sm text-error"
        >
          {message}
        </p>

        <p class="mb-4 text-sm muted">
          Recipe lines, shopping rows and recommendation links move to the target.
          The source record is deleted, and its name becomes an alias on the target.
        </p>

        <form id="ingredient-merge-form" phx-submit="merge" class="space-y-3">
          <input
            type="hidden"
            name="merge[source_id]"
            value={@merge_source && @merge_source.id}
          />
          <.field for="merge-target" label="Merge into">
            <select
              id="merge-target"
              name="merge[target_id]"
              required
              class="select select-bordered w-full"
            >
              <option value="">Choose an ingredient…</option>
              <option :for={target <- @merge_targets} value={target.id}>
                {target.canonical_name} · {category_label(target.category)}
              </option>
            </select>
          </.field>
        </form>
        <:footer>
          <div class="flex justify-end gap-2">
            <button
              type="button"
              phx-click="cancel_merge"
              class="btn btn-ghost btn-sm"
            >
              Cancel
            </button>
            <button
              type="submit"
              form="ingredient-merge-form"
              class="btn btn-primary btn-sm"
              data-confirm="Merge this ingredient into the selected target? This cannot be undone."
            >
              Merge and delete source
            </button>
          </div>
        </:footer>
      </.drawer>

      <.drawer
        id="ingredient-actions"
        title={
          if @actions_ingredient,
            do: "Actions for #{@actions_ingredient.canonical_name}",
            else: "Ingredient actions"
        }
      >
        <div :if={@actions_ingredient} class="grid gap-2">
          <button
            type="button"
            class="btn btn-outline justify-start"
            phx-click={
              JS.push("edit", value: %{"id" => @actions_ingredient.id})
              |> close_drawer("ingredient-actions")
              |> open_drawer("ingredient-editor")
            }
          >
            <.icon name="hero-eye" class="size-4" /> Preview
          </button>
          <button
            type="button"
            class="btn btn-outline justify-start"
            phx-click={
              JS.push("open_merge", value: %{"id" => @actions_ingredient.id})
              |> close_drawer("ingredient-actions")
              |> open_drawer("ingredient-merge")
            }
          >
            <.icon name="hero-arrows-right-left" class="size-4" /> Merge
          </button>
          <button
            type="button"
            class="btn btn-outline justify-start text-error"
            phx-click={
              JS.push("delete", value: %{"id" => @actions_ingredient.id})
              |> close_drawer("ingredient-actions")
            }
            data-confirm={
              "Delete #{@actions_ingredient.canonical_name}? Recipe lines keep their raw text but lose the catalog link."
            }
          >
            <.icon name="hero-trash" class="size-4" /> Delete
          </button>
        </div>
      </.drawer>
    </Layouts.app>
    """
  end

  attr :ingredient, :any, default: nil
  attr :show_nutrition, :boolean, default: false
  attr :form_category, :string, required: true
  attr :form_unit, :string, default: ""
  attr :show_spice_nutrition, :boolean, default: false

  defp ingredient_fields(assigns) do
    ~H"""
    <h3 class="eyebrow sm:col-span-2">Ingredient details</h3>

    <label class="form-control">
      <span class="label-text">Name</span>
      <input
        type="text"
        name="ingredient[canonical_name]"
        value={@ingredient && @ingredient.canonical_name}
        required
        class="input input-bordered"
      />
    </label>
    <label class="form-control">
      <span class="label-text">Category</span>
      <select
        name="ingredient[category]"
        phx-change="category_changed"
        class="select select-bordered"
      >
        <option
          :for={category <- Ingredient.categories()}
          value={category}
          selected={Atom.to_string(category) == @form_category}
        >
          {category_label(category)}
        </option>
      </select>
    </label>
    <label class="form-control">
      <span class="label-text">Default unit</span>
      <input
        type="text"
        name="ingredient[default_unit]"
        value={@ingredient && @ingredient.default_unit}
        phx-change="unit_changed"
        placeholder="each, head, bunch…"
        class="input input-bordered"
      />
    </label>
    <label
      :if={
        Ingredient.count_packaging?(@form_unit, @ingredient && @ingredient.count_per_purchase_unit)
      }
      class="form-control"
    >
      <span class="label-text">Count units per package</span>
      <input
        type="number"
        step="1"
        min="0"
        inputmode="numeric"
        name="ingredient[count_per_purchase_unit]"
        value={count_per_package(@ingredient)}
        placeholder="12"
        class="input input-bordered"
      />
      <span class="label-text-alt">
        Physical items in one package, for example 12 eggs per carton. Leave blank for one.
      </span>
    </label>
    <div class="flex flex-wrap items-center gap-x-5 gap-y-1 sm:col-span-2">
      <label class="label min-w-0 cursor-pointer justify-start gap-2 py-1">
        <input
          type="checkbox"
          name="ingredient[is_perishable]"
          value="true"
          checked={@ingredient && @ingredient.is_perishable}
          class="checkbox checkbox-sm"
        />
        <span class="label-text min-w-0 whitespace-normal">
          Perishable
          <span class="block text-xs muted">
            Perishables count toward planning waste; shelf-stable items do not.
          </span>
        </span>
      </label>
    </div>

    <%= if @show_nutrition do %>
      <%= if nutrition_hidden_for_spice?(@form_category, @show_spice_nutrition) do %>
        <div class="mt-2 space-y-2 rounded-field border border-base-300 bg-base-200/50 p-3 text-sm sm:col-span-2">
          <p>
            Herbs and spices are zeroed for planner math, so Nutrition Facts is hidden by default.
          </p>
          <button
            type="button"
            class="btn btn-ghost btn-xs"
            phx-click="toggle_spice_nutrition"
          >
            Show nutrition fields
          </button>
        </div>
      <% else %>
        <.nutrition_facts
          values={NutritionLabel.values(@ingredient)}
          default_unit={@ingredient && @ingredient.default_unit}
          class="mt-2 sm:col-span-2"
        />
        <button
          :if={@form_category == "spices"}
          type="button"
          class="btn btn-ghost btn-xs sm:col-span-2"
          phx-click="toggle_spice_nutrition"
        >
          Hide nutrition fields
        </button>
      <% end %>
    <% else %>
      <p class="text-xs opacity-60 sm:col-span-2">
        Nutrition fields are hidden because "show nutrition" is off for your account.
      </p>
    <% end %>
    """
  end

  defp nutrition_hidden_for_spice?("spices", false), do: true
  defp nutrition_hidden_for_spice?(_category, _show), do: false

  defp unauthenticated(socket) do
    {:noreply, put_flash(socket, :error, "Sign in to continue.")}
  end

  defp editor_title(nil, false, _category, _show_spice_nutrition), do: "Add an ingredient"

  defp editor_title(%Ingredient{canonical_name: name}, false, _category, _show_spice_nutrition),
    do: "Edit #{name}"

  defp editor_title(nil, true, "spices", false), do: "Add an ingredient"

  defp editor_title(nil, true, _category, _show_spice_nutrition), do: "Nutrition Facts"

  defp editor_title(%Ingredient{canonical_name: name}, true, "spices", false),
    do: "Edit #{name}"

  defp editor_title(%Ingredient{canonical_name: name}, true, _category, _show_spice_nutrition),
    do: "#{name} Nutrition Facts"

  defp maybe_assign_filter(socket, key, value) do
    if is_nil(value) do
      socket
    else
      assign(socket, key, blank_to_nil(value))
    end
  end

  defp load(socket) do
    ingredients =
      Ingredients.list_ingredients(query: socket.assigns.query, category: socket.assigns.category)
      |> filter_rows(
        socket.assigns.filter_unit,
        socket.assigns.filter_perishable,
        socket.assigns.filter_source
      )

    unit_options =
      Ingredients.list_ingredients()
      |> Enum.map(& &1.default_unit)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.sort()

    visible_ids = MapSet.new(Enum.map(ingredients, & &1.id))

    socket
    |> assign(:ingredients, ingredients)
    |> assign(:selected_ids, MapSet.intersection(socket.assigns.selected_ids, visible_ids))
    |> assign(:unit_options, unit_options)
    |> assign(:pending_count, length(Ingredients.list_pending_review()))
  end

  defp all_shown_selected?([], _selected_ids), do: false

  defp all_shown_selected?(ingredients, selected_ids) do
    Enum.all?(ingredients, &MapSet.member?(selected_ids, &1.id))
  end

  defp editor_submit_label(nil, _queue, _index), do: "Add ingredient"

  defp editor_submit_label(_editing, queue, index) do
    if queue != [] and index < length(queue) - 1, do: "Save & next", else: "Save changes"
  end

  defp delete_selected_confirm(1) do
    "Delete the selected ingredient? Recipe lines keep their raw text but lose the catalog link."
  end

  defp delete_selected_confirm(count) do
    "Delete #{count} selected ingredients? Recipe lines keep their raw text but lose the catalog link."
  end

  defp filter_rows(ingredients, unit, perishable, source) do
    ingredients
    |> filter_unit(unit)
    |> filter_perishable(perishable)
    |> filter_source(source)
  end

  defp filter_unit(ingredients, nil), do: ingredients
  defp filter_unit(ingredients, ""), do: ingredients
  defp filter_unit(ingredients, "missing"), do: Enum.filter(ingredients, &is_nil(&1.default_unit))

  defp filter_unit(ingredients, "set"),
    do: Enum.filter(ingredients, &(not is_nil(&1.default_unit)))

  defp filter_unit(ingredients, unit),
    do: Enum.filter(ingredients, &(&1.default_unit == unit))

  defp filter_perishable(ingredients, nil), do: ingredients
  defp filter_perishable(ingredients, ""), do: ingredients
  defp filter_perishable(ingredients, "yes"), do: Enum.filter(ingredients, & &1.is_perishable)
  defp filter_perishable(ingredients, "no"), do: Enum.reject(ingredients, & &1.is_perishable)
  defp filter_perishable(ingredients, _value), do: ingredients

  defp filter_source(ingredients, nil), do: ingredients
  defp filter_source(ingredients, ""), do: ingredients

  defp filter_source(ingredients, "pending"),
    do: Enum.filter(ingredients, &(&1.source == :generic_pending_review))

  defp filter_source(ingredients, "manual"), do: Enum.filter(ingredients, &(&1.source == :manual))

  defp filter_source(ingredients, "manual_over_off"),
    do: Enum.filter(ingredients, &(&1.source == :manual_over_off))

  defp filter_source(ingredients, "usda"), do: Enum.filter(ingredients, &(&1.source == :usda))
  defp filter_source(ingredients, "off"), do: Enum.filter(ingredients, &(&1.source == :off))
  defp filter_source(ingredients, _value), do: ingredients

  defp attrs(params, show_nutrition) do
    base = %{
      canonical_name: params["canonical_name"],
      category: params["category"],
      is_perishable: params["is_perishable"] == "true",
      waste_tracked: params["is_perishable"] == "true",
      default_unit: blank_to_nil(params["default_unit"])
    }

    base = maybe_put_count_packaging(base, params)

    if show_nutrition and NutritionLabel.params?(params) do
      base
      |> Map.merge(NutritionLabel.attrs(params))
      |> NutritionLabel.with_purchase_weight()
    else
      base
    end
  end

  defp maybe_put_count_packaging(attrs, params) do
    if Map.has_key?(params, "count_per_purchase_unit") do
      Map.put(attrs, :count_per_purchase_unit, blank_to_nil(params["count_per_purchase_unit"]))
    else
      attrs
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp grams_per_unit(%{default_grams_per_unit: nil}), do: "-"

  defp grams_per_unit(%{default_grams_per_unit: grams}),
    do: "#{Decimal.round(grams, 1)} g"

  defp servings_per_container(%{servings_per_container: nil}), do: "-"

  defp servings_per_container(%{servings_per_container: value}),
    do: value |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp count_per_package(nil), do: nil

  defp count_per_package(%{count_per_purchase_unit: nil}), do: nil

  defp count_per_package(%{count_per_purchase_unit: value}),
    do: value |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp source_label(:generic_pending_review), do: "needs review"
  defp source_label(:manual_over_off), do: "manual (from OFF)"
  defp source_label(:off), do: "Open Food Facts"
  defp source_label(:usda), do: "USDA"
  defp source_label(:manual), do: "manual"

  defp category_filter_label(value) do
    Ingredient.categories()
    |> Enum.find(fn category -> Atom.to_string(category) == value end)
    |> case do
      nil -> value
      category -> category_label(category)
    end
  end

  defp source_label_filter("pending"), do: "needs review"
  defp source_label_filter("manual_over_off"), do: "manual (from OFF)"
  defp source_label_filter("off"), do: "Open Food Facts"
  defp source_label_filter("usda"), do: "USDA"
  defp source_label_filter("manual"), do: "manual"
  defp source_label_filter(value), do: value

  defp category_label(category), do: Categories.label(category)

  defp error_messages(%Ecto.Changeset{} = changeset) do
    Enum.map(changeset.errors, fn {field, {message, _opts}} -> "#{field} #{message}" end)
  end

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {value, ""} -> value
      _ -> -1
    end
  end

  defp parse_id(id) when is_integer(id), do: id
  defp parse_id(_), do: -1
end

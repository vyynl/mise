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
  alias Mise.Ingredients.Ingredient

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Ingredients")
      |> assign(:query, "")
      |> assign(:category, "")
      |> assign(:filter_unit, nil)
      |> assign(:filter_waste, nil)
      |> assign(:filter_source, nil)
      |> assign(:unit_options, [])
      |> assign(:editing, nil)
      |> assign(:editor_open, false)
      |> assign(:editor_nonce, 0)
      |> assign(:merge_source, nil)
      |> assign(:merge_targets, [])
      |> assign(:merge_open, false)
      |> assign(:merge_nonce, 0)
      |> assign(:form_errors, [])
      |> assign(:show_nutrition, socket.assigns.current_user.show_nutrition)
      |> assign(:ingredients, [])
      |> assign(:pending_count, 0)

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
      |> assign(:category, params["category"] || "")
      |> load()

    {:noreply, socket}
  end

  def handle_event("filter_changed", %{"filter" => params}, socket) do
    socket =
      socket
      |> maybe_assign_filter(:filter_unit, params["unit"])
      |> maybe_assign_filter(:filter_waste, params["waste"])
      |> maybe_assign_filter(:filter_source, params["source"])
      |> load()

    {:noreply, socket}
  end

  def handle_event("clear_filters", _params, socket) do
    {:noreply,
     socket
     |> assign(:filter_unit, nil)
     |> assign(:filter_waste, nil)
     |> assign(:filter_source, nil)
     |> load()}
  end

  def handle_event("review_pending", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} ->
        case Ingredients.list_pending_review() do
          [] ->
            {:noreply, put_flash(socket, :info, "No ingredients need review right now.")}

          [first | _] ->
            {:noreply,
             socket
             |> assign(:filter_source, "pending")
             |> assign(:editing, first)
             |> assign(:editor_open, true)
             |> assign(:editor_nonce, socket.assigns.editor_nonce + 1)
             |> assign(:form_errors, [])
             |> load()}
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
     |> assign(:form_errors, [])}
  end

  def handle_event("edit", %{"id" => id}, socket) do
    case Ingredients.get_ingredient(parse_id(id)) do
      nil ->
        {:noreply, put_flash(socket, :error, "Ingredient not found.")}

      ingredient ->
        {:noreply,
         socket
         |> assign(:editing, ingredient)
         |> assign(:editor_open, true)
         |> assign(:editor_nonce, socket.assigns.editor_nonce + 1)}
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
        {:noreply,
         socket
         |> assign(:editing, nil)
         |> assign(:editor_open, false)
         |> assign(:form_errors, [])
         |> load()
         |> push_event("slot-saved", %{})
         |> put_flash(:info, "Updated #{updated.canonical_name}.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(:editor_nonce, socket.assigns.editor_nonce + 1)
         |> assign(:form_errors, error_messages(changeset))}
    end
  end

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

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={:ingredients}>
      <.page_header>
        Ingredients
        <:subtitle>
          Per-100g records are the source of nutrition math. Spices are zeroed.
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
        <.toolbar label="Filter ingredients">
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
            <.field for="ingredient-category-filter" label="Category">
              <select
                id="ingredient-category-filter"
                name="category"
                class="select select-bordered select-sm"
              >
                <option value="">All categories</option>
                <option
                  :for={category <- Ingredient.categories()}
                  value={category}
                  selected={@category == Atom.to_string(category)}
                >
                  {category_label(category)}
                </option>
              </select>
            </.field>
          </form>
        </.toolbar>
      </.section_card>

      <.section_card class="mt-4">
        <div class="table-wrap">
          <div
            :if={@filter_unit || @filter_waste || @filter_source}
            class="mb-2 flex flex-wrap items-center gap-2 text-xs"
          >
            <span class="eyebrow">Active filters</span>
            <.badge :if={@filter_unit} tone={:muted}>unit: {@filter_unit}</.badge>
            <.badge :if={@filter_waste} tone={:muted}>waste: {@filter_waste}</.badge>
            <.badge :if={@filter_source} tone={:muted}>
              source: {source_label_filter(@filter_source)}
            </.badge>
            <button type="button" class="btn btn-ghost btn-xs" phx-click="clear_filters">
              Clear
            </button>
          </div>
          <table class="table table-sm">
            <caption class="sr-only">Ingredient catalog</caption>
            <thead>
              <tr>
                <th scope="col">Ingredient</th>
                <th scope="col">Category</th>
                <th scope="col" class="min-w-40">
                  <span class="block">Purchase unit</span>
                  <select
                    name="filter[unit]"
                    phx-change="filter_changed"
                    class="select select-ghost select-xs mt-1 w-full"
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
                <th scope="col">Grams / unit</th>
                <th scope="col" class="min-w-32">
                  <span class="block">Waste</span>
                  <select
                    name="filter[waste]"
                    phx-change="filter_changed"
                    class="select select-ghost select-xs mt-1 w-full"
                    aria-label="Filter by waste tracking"
                  >
                    <option value="" selected={is_nil(@filter_waste)}>All</option>
                    <option value="tracked" selected={@filter_waste == "tracked"}>Tracked</option>
                    <option value="staple" selected={@filter_waste == "staple"}>Staple</option>
                  </select>
                </th>
                <th scope="col">Nutrition</th>
                <th scope="col" class="min-w-36">
                  <span class="block">Source</span>
                  <select
                    name="filter[source]"
                    phx-change="filter_changed"
                    class="select select-ghost select-xs mt-1 w-full"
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
                <th scope="col"><span class="sr-only">Actions</span></th>
              </tr>
            </thead>
            <tbody>
              <tr :for={ingredient <- @ingredients}>
                <td>
                  <p class="font-medium">{ingredient.canonical_name}</p>
                  <p class="text-xs muted">{source_label(ingredient.source)}</p>
                </td>
                <td>{category_label(ingredient.category)}</td>
                <td>{ingredient.default_unit || "—"}</td>
                <td>{grams_per_unit(ingredient)}</td>
                <td>
                  <.badge tone={if ingredient.waste_tracked, do: :muted, else: :success}>
                    {if ingredient.waste_tracked, do: "tracked", else: "staple"}
                  </.badge>
                </td>
                <td class="max-w-48 text-xs">{macros_summary(ingredient, @show_nutrition)}</td>
                <td class="text-right">
                  <div class="hidden items-center justify-end gap-1 sm:flex">
                    <button
                      type="button"
                      class="btn btn-ghost btn-sm"
                      phx-click={
                        JS.push("edit", value: %{"id" => ingredient.id})
                        |> open_drawer("ingredient-editor")
                      }
                      aria-label={"Edit #{ingredient.canonical_name}"}
                    >
                      Edit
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

                  <details class="dropdown dropdown-end sm:hidden">
                    <summary
                      class="btn btn-ghost btn-sm btn-circle"
                      aria-label={"Actions for #{ingredient.canonical_name}"}
                    >
                      <.icon name="hero-ellipsis-horizontal" class="size-5" />
                    </summary>
                    <ul class="dropdown-content menu z-50 max-h-[min(70dvh,24rem)] w-52 max-w-[calc(100vw_-_2rem)] overflow-y-auto overscroll-contain rounded-box bg-base-100 p-2 shadow">
                      <li>
                        <button
                          type="button"
                          phx-click={
                            JS.push("edit", value: %{"id" => ingredient.id})
                            |> open_drawer("ingredient-editor")
                          }
                        >
                          Edit
                        </button>
                      </li>
                      <li>
                        <button
                          type="button"
                          phx-click={
                            JS.push("open_merge", value: %{"id" => ingredient.id})
                            |> open_drawer("ingredient-merge")
                          }
                        >
                          Merge
                        </button>
                      </li>
                      <li>
                        <button
                          type="button"
                          class="text-error"
                          phx-click="delete"
                          phx-value-id={ingredient.id}
                          data-confirm={
                            "Delete #{ingredient.canonical_name}? Recipe lines keep their raw text but lose the catalog link."
                          }
                        >
                          Delete
                        </button>
                      </li>
                    </ul>
                  </details>
                </td>
              </tr>
            </tbody>
          </table>
        </div>

        <.empty_state
          :if={@ingredients == []}
          icon="hero-beaker"
          title="No ingredients match"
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
        title={if @editing, do: "Edit #{@editing.canonical_name}", else: "Add an ingredient"}
      >
        <div
          :if={@editor_open}
          id={"ingredient-editor-open-#{@editor_nonce}"}
          phx-mounted={open_drawer("ingredient-editor")}
        >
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
          class="grid gap-3 sm:grid-cols-2"
        >
          <.ingredient_fields ingredient={@editing} show_nutrition={@show_nutrition} />
        </form>
        <:footer>
          <div class="flex justify-end gap-2">
            <button
              :if={@editing}
              type="button"
              phx-click="cancel_edit"
              class="btn btn-ghost btn-sm"
            >
              Cancel
            </button>
            <button type="submit" form="ingredient-form" class="btn btn-primary btn-sm">
              {if @editing, do: "Save changes", else: "Add ingredient"}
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
    </Layouts.app>
    """
  end

  attr :ingredient, :any, default: nil
  attr :show_nutrition, :boolean, default: false

  defp ingredient_fields(assigns) do
    ~H"""
    <label class="form-control sm:col-span-2">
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
      <select name="ingredient[category]" class="select select-bordered">
        <option
          :for={category <- Ingredient.categories()}
          value={category}
          selected={@ingredient && @ingredient.category == category}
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
        placeholder="each, head, bunch…"
        class="input input-bordered"
      />
    </label>
    <label class="form-control">
      <span class="label-text">Grams per unit</span>
      <input
        type="number"
        step="0.1"
        min="0"
        name="ingredient[default_grams_per_unit]"
        value={@ingredient && decimal_input(@ingredient.default_grams_per_unit)}
        class="input input-bordered"
      />
    </label>
    <label class="label cursor-pointer justify-start gap-2">
      <input
        type="checkbox"
        name="ingredient[is_perishable]"
        value="true"
        checked={@ingredient && @ingredient.is_perishable}
        class="checkbox"
      />
      <span class="label-text">Perishable</span>
    </label>
    <label class="label cursor-pointer justify-start gap-2">
      <input
        type="checkbox"
        name="ingredient[waste_tracked]"
        value="true"
        checked={is_nil(@ingredient) or @ingredient.waste_tracked}
        class="checkbox"
      />
      <span class="label-text">
        Count as planning waste
        <span class="block text-xs muted">
          Turn off for pantry staples like garlic; leftovers stop blocking approval.
        </span>
      </span>
    </label>
    <%= if @show_nutrition do %>
      <fieldset class="rounded-box border border-base-300 p-4 sm:col-span-2">
        <legend class="px-1 font-display text-base font-semibold">Nutrition Facts</legend>
        <p class="mb-3 text-xs opacity-60">
          Copy the serving size and per-serving values from the panel. Mise stores
          per-100g values underneath so planner math stays consistent.
        </p>
        <div class="grid gap-3 sm:grid-cols-2">
          <label class="form-control">
            <span class="label-text">Units per serving</span>
            <input
              type="number"
              step="0.1"
              min="0"
              name="ingredient[serving_units]"
              value={@ingredient && decimal_input(@ingredient.serving_units)}
              placeholder="e.g. 2"
              class="input input-bordered"
            />
            <span class="mt-1 text-xs opacity-60">
              How many default units make one label serving.
            </span>
          </label>
          <label class="form-control">
            <span class="label-text">Serving size (g)</span>
            <input
              type="number"
              step="0.1"
              min="0"
              name="ingredient[serving_size_g]"
              value={serving_size_input(@ingredient)}
              placeholder="e.g. 56"
              class="input input-bordered"
            />
            <span class="mt-1 text-xs opacity-60">
              Optional. Leave blank for a count-only serving; per-serving macros need grams.
            </span>
          </label>
          <label class="form-control">
            <span class="label-text">Calories per serving</span>
            <input
              type="number"
              step="0.1"
              min="0"
              name="ingredient[kcal_per_serving]"
              value={per_serving_input(@ingredient, :kcal)}
              class="input input-bordered"
            />
          </label>
          <label class="form-control">
            <span class="label-text">Protein (g) per serving</span>
            <input
              type="number"
              step="0.1"
              min="0"
              name="ingredient[protein_g_per_serving]"
              value={per_serving_input(@ingredient, :protein_g)}
              class="input input-bordered"
            />
          </label>
          <label class="form-control">
            <span class="label-text">Carbs (g) per serving</span>
            <input
              type="number"
              step="0.1"
              min="0"
              name="ingredient[carbs_g_per_serving]"
              value={per_serving_input(@ingredient, :carbs_g)}
              class="input input-bordered"
            />
          </label>
          <label class="form-control">
            <span class="label-text">Fat (g) per serving</span>
            <input
              type="number"
              step="0.1"
              min="0"
              name="ingredient[fat_g_per_serving]"
              value={per_serving_input(@ingredient, :fat_g)}
              class="input input-bordered"
            />
          </label>
        </div>
      </fieldset>
    <% else %>
      <p class="text-xs opacity-60 sm:col-span-2">
        Nutrition fields are hidden because "show nutrition" is off for your account.
      </p>
    <% end %>
    """
  end

  defp unauthenticated(socket) do
    {:noreply, put_flash(socket, :error, "Sign in to continue.")}
  end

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
        socket.assigns.filter_waste,
        socket.assigns.filter_source
      )

    unit_options =
      Ingredients.list_ingredients()
      |> Enum.map(& &1.default_unit)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.sort()

    socket
    |> assign(:ingredients, ingredients)
    |> assign(:unit_options, unit_options)
    |> assign(:pending_count, length(Ingredients.list_pending_review()))
  end

  defp filter_rows(ingredients, unit, waste, source) do
    ingredients
    |> filter_unit(unit)
    |> filter_waste(waste)
    |> filter_source(source)
  end

  defp filter_unit(ingredients, nil), do: ingredients
  defp filter_unit(ingredients, ""), do: ingredients
  defp filter_unit(ingredients, "missing"), do: Enum.filter(ingredients, &is_nil(&1.default_unit))

  defp filter_unit(ingredients, "set"),
    do: Enum.filter(ingredients, &(not is_nil(&1.default_unit)))

  defp filter_unit(ingredients, unit),
    do: Enum.filter(ingredients, &(&1.default_unit == unit))

  defp filter_waste(ingredients, nil), do: ingredients
  defp filter_waste(ingredients, ""), do: ingredients
  defp filter_waste(ingredients, "tracked"), do: Enum.filter(ingredients, & &1.waste_tracked)
  defp filter_waste(ingredients, "staple"), do: Enum.reject(ingredients, & &1.waste_tracked)
  defp filter_waste(ingredients, _value), do: ingredients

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
      waste_tracked: params["waste_tracked"] == "true",
      default_unit: blank_to_nil(params["default_unit"]),
      default_grams_per_unit: decimal(params["default_grams_per_unit"])
    }

    if show_nutrition do
      Map.merge(base, nutrition_attrs(params))
    else
      base
    end
  end

  defp nutrition_attrs(params) do
    serving = parse_decimal(params["serving_size_g"])
    units = parse_decimal(params["serving_units"])

    macros =
      if serving do
        %{
          kcal: per_100g(params["kcal_per_serving"], serving),
          protein_g: per_100g(params["protein_g_per_serving"], serving),
          carbs_g: per_100g(params["carbs_g_per_serving"], serving),
          fat_g: per_100g(params["fat_g_per_serving"], serving)
        }
      else
        %{kcal: nil, protein_g: nil, carbs_g: nil, fat_g: nil}
      end

    Map.merge(%{serving_size_g: serving, serving_units: units}, macros)
  end

  defp per_100g(nil, _serving), do: nil

  defp per_100g(value, serving) do
    case parse_decimal(value) do
      nil ->
        nil

      decimal ->
        if Decimal.compare(serving, Decimal.new(0)) == :gt do
          decimal
          |> Decimal.mult(Decimal.div(Decimal.new(100), serving))
          |> Decimal.round(3)
        end
    end
  end

  defp serving_size_input(nil), do: ""

  defp serving_size_input(%Ingredient{serving_size_g: nil} = ingredient) do
    if Enum.any?(
         [ingredient.kcal, ingredient.protein_g, ingredient.carbs_g, ingredient.fat_g],
         & &1
       ) do
      "100"
    else
      ""
    end
  end

  defp serving_size_input(%Ingredient{serving_size_g: serving}),
    do: decimal_input(serving)

  defp per_serving_input(nil, _field), do: nil

  defp per_serving_input(%Ingredient{} = ingredient, field) do
    serving = ingredient.serving_size_g || Decimal.new(100)
    value = Map.get(ingredient, field)

    if value && Decimal.compare(serving, Decimal.new(0)) == :gt do
      value
      |> Decimal.mult(serving)
      |> Decimal.div(Decimal.new(100))
      |> Decimal.round(2)
      |> decimal_input()
    end
  end

  defp parse_decimal(nil), do: nil
  defp parse_decimal(""), do: nil

  defp parse_decimal(value) do
    case Decimal.parse(to_string(value)) do
      {decimal, _rest} -> decimal
      :error -> nil
    end
  end

  defp decimal(""), do: nil
  defp decimal(nil), do: nil
  defp decimal(value), do: value

  defp decimal_input(nil), do: nil

  defp decimal_input(decimal) do
    decimal
    |> Decimal.normalize()
    |> Decimal.to_string(:normal)
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp macros_summary(_ingredient, false), do: "nutrition hidden"

  defp macros_summary(%{category: :spices}, true), do: "macros zeroed for planning"

  defp macros_summary(ingredient, true) do
    case Ingredient.planner_macros(ingredient) do
      {:ok, macros} ->
        serving = ingredient.serving_size_g || Decimal.new(100)

        kcal =
          macros.kcal
          |> Decimal.mult(serving)
          |> Decimal.div(Decimal.new(100))

        protein =
          macros.protein_g
          |> Decimal.mult(serving)
          |> Decimal.div(Decimal.new(100))

        "#{Decimal.round(kcal, 0)} kcal · #{Decimal.round(protein, 1)}g protein " <>
          "per #{Decimal.round(serving, 1)} g"

      :unknown ->
        "macros unknown"
    end
  end

  defp grams_per_unit(%{default_grams_per_unit: nil}), do: "—"

  defp grams_per_unit(%{default_grams_per_unit: grams}),
    do: "#{Decimal.round(grams, 1)} g"

  defp source_label(:generic_pending_review), do: "needs review"
  defp source_label(:manual_over_off), do: "manual (from OFF)"
  defp source_label(:off), do: "Open Food Facts"
  defp source_label(:usda), do: "USDA"
  defp source_label(:manual), do: "manual"

  defp source_label_filter("pending"), do: "needs review"
  defp source_label_filter("manual_over_off"), do: "manual (from OFF)"
  defp source_label_filter("off"), do: "Open Food Facts"
  defp source_label_filter("usda"), do: "USDA"
  defp source_label_filter("manual"), do: "manual"
  defp source_label_filter(value), do: value

  defp category_label(category), do: category |> Atom.to_string() |> String.replace("_", " ")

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

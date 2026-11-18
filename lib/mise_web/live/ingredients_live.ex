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
    {:ok,
     socket
     |> assign(:page_title, "Ingredients")
     |> assign(:query, "")
     |> assign(:category, "")
     |> assign(:editing, nil)
     |> assign(:form_errors, [])
     |> assign(:show_nutrition, socket.assigns.current_user.show_nutrition)
     |> load()}
  end

  @impl true
  def handle_event("search", params, socket) do
    socket =
      socket
      |> assign(:query, params["query"] || "")
      |> assign(:category, params["category"] || "")
      |> load()

    {:noreply, socket}
  end

  def handle_event("create", %{"ingredient" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> create_ingredient(socket, params)
      _ -> unauthenticated(socket)
    end
  end

  def handle_event("edit", %{"id" => id}, socket) do
    case Ingredients.get_ingredient(parse_id(id)) do
      nil -> {:noreply, put_flash(socket, :error, "Ingredient not found.")}
      ingredient -> {:noreply, assign(socket, :editing, ingredient)}
    end
  end

  def handle_event("cancel_edit", _params, socket) do
    {:noreply, assign(socket, :editing, nil)}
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
         |> assign(:form_errors, [])
         |> put_flash(:info, "Added #{ingredient.canonical_name}.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form_errors, error_messages(changeset))}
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
         |> assign(:form_errors, [])
         |> load()
         |> put_flash(:info, "Updated #{updated.canonical_name}.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form_errors, error_messages(changeset))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user}>
      <div class="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 class="text-2xl font-semibold">Ingredients</h1>
          <p class="text-sm opacity-70">
            Per-100g records are the source of nutrition math. Spices are zeroed.
          </p>
        </div>
        <.link navigate={~p"/ingredients/scan"} class="btn btn-primary">Scan barcode</.link>
      </div>

      <section :if={@pending_count > 0} class="card border border-warning/50 bg-warning/10 p-4">
        <p class="text-sm">
          <span class="font-semibold">{@pending_count}</span>
          ingredient(s) were generic-seeded by recipe imports and need review.
        </p>
      </section>

      <section class="card border border-base-300 bg-base-100 p-4">
        <form
          id="ingredient-search"
          phx-change="search"
          phx-debounce="200"
          class="flex flex-wrap gap-2"
        >
          <input
            type="search"
            name="query"
            value={@query}
            placeholder="Search ingredients…"
            class="input input-bordered flex-1"
          />
          <select name="category" class="select select-bordered">
            <option value="">All categories</option>
            <option
              :for={category <- Ingredient.categories()}
              value={category}
              selected={@category == Atom.to_string(category)}
            >
              {category_label(category)}
            </option>
          </select>
        </form>
      </section>

      <section class="card border border-base-300 bg-base-100 p-4 space-y-3">
        <h2 class="font-semibold">
          {if @editing, do: "Edit #{@editing.canonical_name}", else: "Add an ingredient"}
        </h2>

        <p :for={message <- @form_errors} class="text-sm text-error">{message}</p>

        <form
          id="ingredient-form"
          phx-submit={if @editing, do: "update", else: "create"}
          class="grid gap-3 sm:grid-cols-3"
        >
          <.ingredient_fields ingredient={@editing} show_nutrition={@show_nutrition} />
          <div class="sm:col-span-3 flex gap-2">
            <button type="submit" class="btn btn-primary">
              {if @editing, do: "Save changes", else: "Add ingredient"}
            </button>
            <button :if={@editing} type="button" phx-click="cancel_edit" class="btn btn-ghost">
              Cancel
            </button>
          </div>
        </form>
      </section>

      <section class="card border border-base-300 bg-base-100 p-4">
        <ul class="divide-y divide-base-200">
          <li
            :for={ingredient <- @ingredients}
            class="flex flex-wrap items-center justify-between gap-2 py-3"
          >
            <div class="min-w-0">
              <p class="font-medium">
                {ingredient.canonical_name}
                <span :if={ingredient.category == :spices} class="badge badge-sm badge-ghost">zeroed</span>
              </p>
              <p class="text-xs opacity-60">
                {category_label(ingredient.category)} · {source_label(ingredient.source)} · {macros_summary(
                  ingredient,
                  @show_nutrition
                )} · {unit_summary(ingredient)}
              </p>
            </div>
            <button
              type="button"
              class="btn btn-ghost btn-sm"
              phx-click="edit"
              phx-value-id={ingredient.id}
            >
              Edit
            </button>
          </li>
          <li :if={@ingredients == []} class="py-3 text-sm opacity-70">
            No ingredients match. Add one or scan a barcode.
          </li>
        </ul>
      </section>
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
    <%= if @show_nutrition do %>
      <label class="form-control">
        <span class="label-text">kcal / 100g</span>
        <input
          type="number"
          step="0.1"
          min="0"
          name="ingredient[kcal]"
          value={@ingredient && decimal_input(@ingredient.kcal)}
          class="input input-bordered"
        />
      </label>
      <label class="form-control">
        <span class="label-text">Protein g / 100g</span>
        <input
          type="number"
          step="0.1"
          min="0"
          name="ingredient[protein_g]"
          value={@ingredient && decimal_input(@ingredient.protein_g)}
          class="input input-bordered"
        />
      </label>
      <label class="form-control">
        <span class="label-text">Carbs g / 100g</span>
        <input
          type="number"
          step="0.1"
          min="0"
          name="ingredient[carbs_g]"
          value={@ingredient && decimal_input(@ingredient.carbs_g)}
          class="input input-bordered"
        />
      </label>
      <label class="form-control">
        <span class="label-text">Fat g / 100g</span>
        <input
          type="number"
          step="0.1"
          min="0"
          name="ingredient[fat_g]"
          value={@ingredient && decimal_input(@ingredient.fat_g)}
          class="input input-bordered"
        />
      </label>
    <% else %>
      <p class="sm:col-span-3 text-xs opacity-60">
        Nutrition fields are hidden because "show nutrition" is off for your account.
      </p>
    <% end %>
    """
  end

  defp unauthenticated(socket) do
    {:noreply, put_flash(socket, :error, "Sign in to continue.")}
  end

  defp load(socket) do
    ingredients =
      Ingredients.list_ingredients(query: socket.assigns.query, category: socket.assigns.category)

    socket
    |> assign(:ingredients, ingredients)
    |> assign(:pending_count, length(Ingredients.list_pending_review()))
  end

  defp attrs(params, show_nutrition) do
    base = %{
      canonical_name: params["canonical_name"],
      category: params["category"],
      is_perishable: params["is_perishable"] == "true",
      default_unit: blank_to_nil(params["default_unit"]),
      default_grams_per_unit: decimal(params["default_grams_per_unit"])
    }

    if show_nutrition do
      Map.merge(base, %{
        kcal: decimal(params["kcal"]),
        protein_g: decimal(params["protein_g"]),
        carbs_g: decimal(params["carbs_g"]),
        fat_g: decimal(params["fat_g"])
      })
    else
      base
    end
  end

  defp decimal(""), do: nil
  defp decimal(nil), do: nil
  defp decimal(value), do: value

  defp decimal_input(nil), do: nil
  defp decimal_input(decimal), do: Decimal.to_string(decimal, :normal)

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp macros_summary(_ingredient, false), do: "nutrition hidden"

  defp macros_summary(%{category: :spices}, true), do: "macros zeroed for planning"

  defp macros_summary(ingredient, true) do
    case Ingredient.planner_macros(ingredient) do
      {:ok, macros} ->
        "#{Decimal.round(macros.kcal, 0)} kcal · #{Decimal.round(macros.protein_g, 1)}g protein"

      :unknown ->
        "macros unknown"
    end
  end

  defp unit_summary(%{default_unit: nil}), do: "no purchase unit"
  defp unit_summary(%{default_unit: unit, default_grams_per_unit: nil}), do: "per #{unit}"

  defp unit_summary(%{default_unit: unit, default_grams_per_unit: grams}),
    do: "per #{unit} (#{Decimal.round(grams, 0)}g)"

  defp source_label(:generic_pending_review), do: "needs review"
  defp source_label(:manual_over_off), do: "manual (from OFF)"
  defp source_label(:off), do: "Open Food Facts"
  defp source_label(:usda), do: "USDA"
  defp source_label(:manual), do: "manual"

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

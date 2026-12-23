defmodule MiseWeb.RecipesLive do
  @moduledoc """
  Recipe catalog.

  Signed-in users see every household recipe with filters and management
  actions. Anonymous visitors see only published recipes in the public layout,
  matching the public home and `/r/:slug` read-only surface.
  """

  use MiseWeb, :live_view

  import MiseWeb.RecipeComponents

  alias Mise.Recipes
  alias Mise.Recipes.Recipe

  on_mount {MiseWeb.Auth, :current_user}

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user

    socket =
      socket
      |> assign(:page_title, "Recipes")
      |> assign(:active, :recipes)
      |> assign(:query, "")
      |> assign(:role, "")
      |> assign(:meal_tag, "")
      |> assign(:cuisine, "")
      |> assign(:view, if(user, do: "list", else: "grid"))

    {:ok,
     assign_async(socket, :recipes, fn ->
       {:ok, %{recipes: list(user, "", "", "", "")}}
     end)}
  end

  @impl true
  def handle_event("search", params, socket) do
    {:noreply,
     apply_filters(socket, %{
       query: params["query"] || "",
       role: params["role"] || "",
       meal_tag: params["meal_tag"] || "",
       cuisine: params["cuisine"] || socket.assigns.cuisine
     })}
  end

  def handle_event("filter_meal", %{"meal" => meal}, socket) do
    meal = if meal in ~w(breakfast lunch dinner snacks), do: meal, else: ""
    value = if meal != "" and socket.assigns.meal_tag == meal, do: "", else: meal
    {:noreply, apply_filters(socket, %{meal_tag: value})}
  end

  def handle_event("filter_role", %{"role" => role}, socket) do
    value =
      case Enum.find(Recipe.roles(), &(Atom.to_string(&1) == role)) do
        nil -> ""
        found -> Atom.to_string(found)
      end

    value = if value != "" and socket.assigns.role == value, do: "", else: value
    {:noreply, apply_filters(socket, %{role: value})}
  end

  def handle_event("filter_cuisine", %{"cuisine" => cuisine}, socket) do
    cuisine = cuisine |> to_string() |> String.trim()
    current = socket.assigns.cuisine

    value =
      if cuisine == "" or
           (current != "" and String.downcase(current) == String.downcase(cuisine)) do
        ""
      else
        cuisine
      end

    {:noreply, apply_filters(socket, %{cuisine: value})}
  end

  def handle_event("clear_filters", _params, socket) do
    {:noreply, apply_filters(socket, %{query: "", role: "", meal_tag: "", cuisine: ""})}
  end

  def handle_event("set_view", %{"view" => view}, socket) when view in ["list", "grid"] do
    {:noreply, assign(socket, :view, view)}
  end

  def handle_event("set_view", _params, socket), do: {:noreply, socket}

  defp apply_filters(socket, changes) do
    filters = %{
      query: Map.get(changes, :query, socket.assigns.query),
      role: Map.get(changes, :role, socket.assigns.role),
      meal_tag: Map.get(changes, :meal_tag, socket.assigns.meal_tag),
      cuisine: Map.get(changes, :cuisine, socket.assigns.cuisine)
    }

    user = socket.assigns.current_user

    socket
    |> assign(:query, filters.query)
    |> assign(:role, filters.role)
    |> assign(:meal_tag, filters.meal_tag)
    |> assign(:cuisine, filters.cuisine)
    |> assign_async(:recipes, fn ->
      {:ok,
       %{
         recipes: list(user, filters.query, filters.role, filters.meal_tag, filters.cuisine)
       }}
    end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <%= if @current_user do %>
      <Layouts.app flash={@flash} current_user={@current_user} active={@active}>
        <.page_header>
          Recipes
          <:subtitle>
            Everything the household cooks. Marked recipes are published publicly.
          </:subtitle>
          <:meta>
            <span>{if @recipes.ok?, do: length(@recipes.result), else: "…"} recipe(s)</span>
          </:meta>
          <:actions>
            <.link navigate={~p"/cookbooks"} class="btn btn-ghost btn-sm">
              <.icon name="hero-rectangle-stack" class="size-4" /> Cookbooks
            </.link>
            <.link navigate={~p"/recipes/import"} class="btn btn-outline btn-sm">
              <.icon name="hero-arrow-down-tray" class="size-4" /> Import
            </.link>
            <.link navigate={~p"/recipes/new"} class="btn btn-primary btn-sm">
              <.icon name="hero-plus" class="size-4" /> New recipe
            </.link>
          </:actions>
        </.page_header>

        <.section_card class="mt-6">
          <.toolbar label="Filter recipes">
            <form
              id="recipe-filters"
              phx-change="search"
              phx-submit="search"
              phx-debounce="200"
              class="flex min-w-0 flex-1 flex-wrap items-end gap-2"
            >
              <.recipe_filter_fields
                query={@query}
                role={@role}
                meal_tag={@meal_tag}
                cuisine={@cuisine}
              />
              <div class="flex items-end gap-1">
                <div class="space-y-1">
                  <span class="block text-sm font-medium">View</span>
                  <.view_toggle
                    id="recipe-view-toggle"
                    view={@view}
                    view_key="recipes"
                    label="Recipe layout"
                  />
                </div>
                <button
                  :if={filters_active?(@query, @role, @meal_tag, @cuisine)}
                  type="button"
                  class="btn btn-ghost btn-sm"
                  phx-click="clear_filters"
                >
                  Clear filters
                </button>
              </div>
            </form>
          </.toolbar>
        </.section_card>

        <.section_card class="mt-4" id="recipe-list">
          <div :if={!@recipes.ok?} aria-busy="true" class="space-y-3">
            <div :for={_ <- 1..4} class="skeleton-line w-full"></div>
          </div>

          <div
            :if={@recipes.ok? and @recipes.result != []}
            id="recipe-results"
            data-view={@view}
            data-motion-swap
          >
            <div :if={@view == "list"} class="divide-y divide-base-200">
              <.recipe_card
                :for={recipe <- @recipes.result}
                recipe={recipe}
                layout="list"
                mode={:app}
                show_tags
                meta_cuisine={false}
                meal_tag={@meal_tag}
                role={@role}
                cuisine={@cuisine}
              />
            </div>
            <div :if={@view == "grid"} class="grid gap-4 sm:grid-cols-2 xl:grid-cols-3">
              <.recipe_card
                :for={recipe <- @recipes.result}
                recipe={recipe}
                layout="grid"
                mode={:app}
                show_tags
                meta_cuisine={false}
                meal_tag={@meal_tag}
                role={@role}
                cuisine={@cuisine}
              />
            </div>
          </div>

          <.empty_state
            :if={@recipes.ok? and @recipes.result == []}
            icon="hero-book-open"
            title={
              if filters_active?(@query, @role, @meal_tag, @cuisine),
                do: "No recipes match",
                else: "No recipes yet"
            }
          >
            <%= if filters_active?(@query, @role, @meal_tag, @cuisine) do %>
              Try a different search or clear the filters.
            <% else %>
              Add a recipe by hand, or import one from a URL.
            <% end %>
            <:action>
              <.link navigate={~p"/recipes/new"} class="btn btn-primary btn-sm">New recipe</.link>
            </:action>
          </.empty_state>
        </.section_card>
      </Layouts.app>
    <% else %>
      <Layouts.public flash={@flash} current_user={@current_user}>
        <div class="space-y-6">
          <header class="space-y-1">
            <h1 class="display-xl">Recipes</h1>
            <p class="text-sm opacity-70">
              Published recipes from this household's kitchen. Read-only, no account needed.
            </p>
          </header>

          <div class="flex flex-wrap items-center gap-2">
            <form
              id="recipe-filters"
              phx-change="search"
              phx-submit="search"
              phx-debounce="200"
              class="flex min-w-0 flex-1 flex-wrap items-end gap-2"
            >
              <.recipe_filter_fields
                query={@query}
                role={@role}
                meal_tag={@meal_tag}
                cuisine={@cuisine}
              />
              <div class="flex items-end gap-1">
                <div class="space-y-1">
                  <span class="block text-sm font-medium">View</span>
                  <.view_toggle
                    id="recipe-view-toggle"
                    view={@view}
                    view_key="recipes"
                    label="Recipe layout"
                  />
                </div>
                <button
                  :if={filters_active?(@query, @role, @meal_tag, @cuisine)}
                  type="button"
                  class="btn btn-ghost btn-sm"
                  phx-click="clear_filters"
                >
                  Clear filters
                </button>
              </div>
            </form>
          </div>

          <div
            :if={!@recipes.ok?}
            aria-busy="true"
            class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3"
          >
            <div :for={_ <- 1..3} class="skeleton h-64 rounded-box"></div>
          </div>

          <section
            :if={@recipes.ok? and @recipes.result == []}
            class="index-card p-6"
          >
            <p class="font-medium">
              {if filters_active?(@query, @role, @meal_tag, @cuisine),
                do: "No published recipes match.",
                else: "No published recipes yet."}
            </p>
            <p class="mt-1 text-sm opacity-70">
              Recipes marked for public browse will appear here.
            </p>
          </section>

          <div
            :if={@recipes.ok? and @recipes.result != []}
            id="recipe-results"
            data-view={@view}
            data-motion-swap
          >
            <div :if={@view == "list"} class="divide-y divide-base-200">
              <.recipe_card
                :for={recipe <- @recipes.result}
                recipe={recipe}
                layout="list"
                mode={:public}
                show_tags
                meta_cuisine={false}
                meal_tag={@meal_tag}
                role={@role}
                cuisine={@cuisine}
              />
            </div>
            <div :if={@view == "grid"} class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
              <.recipe_card
                :for={recipe <- @recipes.result}
                recipe={recipe}
                layout="grid"
                mode={:public}
                show_tags
                meta_cuisine={false}
                meal_tag={@meal_tag}
                role={@role}
                cuisine={@cuisine}
              />
            </div>
          </div>
        </div>
      </Layouts.public>
    <% end %>
    """
  end

  attr :query, :string, required: true
  attr :role, :string, required: true
  attr :meal_tag, :string, required: true
  attr :cuisine, :string, required: true

  defp recipe_filter_fields(assigns) do
    ~H"""
    <input type="hidden" name="cuisine" value={@cuisine} />

    <.field for="recipe-query" label="Search" class="min-w-0 flex-1">
      <input
        id="recipe-query"
        type="search"
        name="query"
        value={@query}
        placeholder="Search by title…"
        class="input input-bordered input-sm w-full"
      />
    </.field>

    <.field for="recipe-role-filter" label="Role">
      <select id="recipe-role-filter" name="role" class="select select-bordered select-sm">
        <option value="">All roles</option>
        <option
          :for={role <- Recipe.roles()}
          value={role}
          selected={@role == Atom.to_string(role)}
        >
          {label(role)}
        </option>
      </select>
    </.field>

    <.field for="recipe-meal-filter" label="Meal">
      <select
        id="recipe-meal-filter"
        name="meal_tag"
        class="select select-bordered select-sm"
      >
        <option value="">Any meal</option>
        <option
          :for={{value, option_label} <- meal_tag_options()}
          value={value}
          selected={@meal_tag == value}
        >
          {option_label}
        </option>
      </select>
    </.field>
    """
  end

  defp list(user, query, role, meal_tag, cuisine) do
    if user do
      Recipes.list_recipes(query: query, role: role, meal_tag: meal_tag, cuisine: cuisine)
    else
      Recipes.list_public_recipes(query: query, role: role, meal_tag: meal_tag, cuisine: cuisine)
    end
  end

  defp meal_tag_options do
    [{"breakfast", "Breakfast"}, {"lunch", "Lunch"}, {"dinner", "Dinner"}, {"snacks", "Snacks"}]
  end

  defp filters_active?(query, role, meal_tag, cuisine) do
    String.trim(query) != "" or role != "" or meal_tag != "" or cuisine != ""
  end

  defp label(atom), do: atom |> to_string() |> String.replace("_", " ")
end

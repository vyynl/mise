defmodule MiseWeb.RecipesLive do
  @moduledoc """
  Recipe catalog.

  Signed-in users see every household recipe with filters and management
  actions. Anonymous visitors see only published recipes in the public layout,
  matching the public home and `/r/:slug` read-only surface.
  """

  use MiseWeb, :live_view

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
                  <.view_toggle view={@view} />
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

          <div :if={@recipes.ok? and @recipes.result != []} id="recipe-results" data-view={@view}>
            <div :if={@view == "list"} class="divide-y divide-base-200">
              <.recipe_card
                :for={recipe <- @recipes.result}
                recipe={recipe}
                layout="list"
                mode={:app}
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
                  <.view_toggle view={@view} />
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
            class="card border border-base-300 p-6"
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

          <div :if={@recipes.ok? and @recipes.result != []} id="recipe-results" data-view={@view}>
            <div :if={@view == "list"} class="divide-y divide-base-200">
              <.recipe_card
                :for={recipe <- @recipes.result}
                recipe={recipe}
                layout="list"
                mode={:public}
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

  attr :recipe, :any, required: true
  attr :layout, :string, required: true
  attr :mode, :atom, required: true
  attr :meal_tag, :string, default: ""
  attr :role, :string, default: ""
  attr :cuisine, :string, default: ""

  defp recipe_card(assigns) do
    ~H"""
    <%= if @layout == "list" do %>
      <article class="group relative flex flex-wrap items-center gap-3 rounded-field px-2 py-3 transition hover:bg-base-200/40">
        <%= if @mode == :app do %>
          <.link
            navigate={~p"/recipes/#{@recipe.id}"}
            class="absolute inset-0 z-0 rounded-field"
            aria-label={"Open #{@recipe.title}"}
          >
            <span class="sr-only">Open {@recipe.title}</span>
          </.link>
        <% else %>
          <.link
            href={~p"/r/#{@recipe.slug}"}
            class="absolute inset-0 z-0 rounded-field"
            aria-label={"Open #{@recipe.title}"}
          >
            <span class="sr-only">Open {@recipe.title}</span>
          </.link>
        <% end %>

        <div class="pointer-events-none relative z-10 flex min-w-0 flex-1 items-center gap-3">
          <div class="grid size-14 shrink-0 place-items-center overflow-hidden rounded-field bg-base-200">
            <img
              :if={@recipe.image_url}
              src={@recipe.image_url}
              alt=""
              loading="lazy"
              class="size-full object-cover"
            />
            <.icon
              :if={!@recipe.image_url}
              name="hero-photo"
              class="size-5 text-base-content/30"
            />
          </div>

          <div class="min-w-0 flex-1 space-y-1">
            <div class="flex flex-wrap items-center gap-2">
              <h2 class="font-medium group-hover:underline">{@recipe.title}</h2>
              <.badge :if={@recipe.public and @mode == :app} tone={:success}>public</.badge>
              <.badge :if={meal_tags(@recipe) == []} tone={:warning}>unplanned</.badge>
            </div>
            <p class="text-xs muted">
              {@recipe.servings} servings · {time_summary(@recipe)}
            </p>
            <div class="pointer-events-auto relative z-20 flex flex-wrap gap-1 pt-0.5">
              <.recipe_tag_chips
                recipe={@recipe}
                meal_tag={@meal_tag}
                role={@role}
                cuisine={@cuisine}
              />
            </div>
          </div>
        </div>

        <div class="relative z-20 flex items-center gap-1">
          <a
            :if={@recipe.public}
            href={~p"/r/#{@recipe.slug}"}
            target="_blank"
            rel="noopener"
            class="btn btn-ghost btn-sm"
            aria-label={"Open public page for #{@recipe.title} in a new tab"}
            title="Open public page in a new tab"
          >
            <.icon name="hero-arrow-top-right-on-square" class="size-4" />
          </a>
        </div>
      </article>
    <% else %>
      <article class="group relative flex h-full flex-col overflow-hidden rounded-box border border-base-300 bg-base-100 transition hover:border-primary/50">
        <%= if @mode == :app do %>
          <.link
            navigate={~p"/recipes/#{@recipe.id}"}
            class="absolute inset-0 z-0"
            aria-label={"Open #{@recipe.title}"}
          >
            <span class="sr-only">Open {@recipe.title}</span>
          </.link>
        <% else %>
          <.link
            href={~p"/r/#{@recipe.slug}"}
            class="absolute inset-0 z-0"
            aria-label={"Open #{@recipe.title}"}
          >
            <span class="sr-only">Open {@recipe.title}</span>
          </.link>
        <% end %>

        <div class="pointer-events-none relative z-10 flex h-full flex-col">
          <div class="h-40 bg-base-200">
            <img
              :if={@recipe.image_url}
              src={@recipe.image_url}
              alt=""
              loading="lazy"
              class="h-full w-full object-cover"
            />
          </div>
          <div class="flex flex-1 flex-col gap-2 p-4">
            <div class="flex flex-wrap items-center gap-2">
              <h2 class="font-display text-lg font-semibold group-hover:underline">
                {@recipe.title}
              </h2>
              <.badge :if={@recipe.public and @mode == :app} tone={:success}>public</.badge>
              <.badge :if={meal_tags(@recipe) == []} tone={:warning}>unplanned</.badge>
            </div>
            <p :if={@recipe.notes} class="line-clamp-2 text-sm opacity-70">{@recipe.notes}</p>
            <p class="text-xs muted">{@recipe.servings} servings · {time_summary(@recipe)}</p>
            <div class="pointer-events-auto relative z-20 mt-auto flex flex-wrap gap-1 pt-1">
              <.recipe_tag_chips
                recipe={@recipe}
                meal_tag={@meal_tag}
                role={@role}
                cuisine={@cuisine}
              />
            </div>
          </div>
        </div>

        <a
          :if={@recipe.public}
          href={~p"/r/#{@recipe.slug}"}
          target="_blank"
          rel="noopener"
          class="btn btn-ghost btn-xs absolute right-2 top-2 z-20 bg-base-100/90"
          aria-label={"Open public page for #{@recipe.title} in a new tab"}
          title="Open public page in a new tab"
        >
          <.icon name="hero-arrow-top-right-on-square" class="size-3.5" />
        </a>
      </article>
    <% end %>
    """
  end

  attr :recipe, :any, required: true
  attr :meal_tag, :string, default: ""
  attr :role, :string, default: ""
  attr :cuisine, :string, default: ""

  defp recipe_tag_chips(assigns) do
    ~H"""
    <div class="flex flex-wrap gap-1">
      <button
        :for={tag <- meal_tags(@recipe)}
        type="button"
        phx-click="filter_meal"
        phx-value-meal={meal_filter_value(tag)}
        class={tag_chip_class(meal_tag_class(tag), @meal_tag == meal_filter_value(tag))}
        aria-pressed={@meal_tag == meal_filter_value(tag)}
        title={"Filter by #{meal_label(tag)}"}
      >
        {meal_label(tag)}
      </button>
      <button
        type="button"
        phx-click="filter_role"
        phx-value-role={Atom.to_string(@recipe.role)}
        class={tag_chip_class(role_tag_class(), @role == Atom.to_string(@recipe.role))}
        aria-pressed={@role == Atom.to_string(@recipe.role)}
        title={"Filter by #{label(@recipe.role)}"}
      >
        {label(@recipe.role)}
      </button>
      <button
        :if={present?(@recipe.cuisine)}
        type="button"
        phx-click="filter_cuisine"
        phx-value-cuisine={@recipe.cuisine}
        class={tag_chip_class(cuisine_tag_class(), cuisine_active?(@cuisine, @recipe.cuisine))}
        aria-pressed={cuisine_active?(@cuisine, @recipe.cuisine)}
        title={"Filter by #{@recipe.cuisine}"}
      >
        {@recipe.cuisine}
      </button>
    </div>
    """
  end

  attr :view, :string, required: true

  defp view_toggle(assigns) do
    ~H"""
    <div
      id="recipe-view-toggle"
      class="inline-flex h-8 items-center rounded-field border border-base-300 bg-base-200/60 p-0.5"
      role="group"
      aria-label="Recipe layout"
      phx-hook="ViewPreference"
      data-view-key="recipes"
      data-current-view={@view}
    >
      <button
        type="button"
        phx-click="set_view"
        phx-value-view="list"
        data-view-option="list"
        class={["btn btn-ghost btn-xs gap-1", @view == "list" && "bg-base-100 shadow-sm"]}
        aria-pressed={@view == "list"}
        title="List view"
      >
        <.icon name="hero-list-bullet" class="size-3.5" />
        <span class="hidden sm:inline">List</span>
      </button>
      <button
        type="button"
        phx-click="set_view"
        phx-value-view="grid"
        data-view-option="grid"
        class={["btn btn-ghost btn-xs gap-1", @view == "grid" && "bg-base-100 shadow-sm"]}
        aria-pressed={@view == "grid"}
        title="Grid view"
      >
        <.icon name="hero-squares-2x2" class="size-3.5" />
        <span class="hidden sm:inline">Grid</span>
      </button>
    </div>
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

  defp meal_tags(recipe) do
    [
      meal_breakfast: "Breakfast",
      meal_lunch: "Lunch",
      meal_dinner: "Dinner",
      meal_snacks: "Snacks"
    ]
    |> Enum.filter(fn {field, _label} -> Map.get(recipe, field) end)
    |> Enum.map(&elem(&1, 0))
  end

  defp meal_label(:meal_breakfast), do: "Breakfast"
  defp meal_label(:meal_lunch), do: "Lunch"
  defp meal_label(:meal_dinner), do: "Dinner"
  defp meal_label(:meal_snacks), do: "Snacks"
  defp meal_label(other), do: to_string(other)

  defp meal_filter_value(:meal_breakfast), do: "breakfast"
  defp meal_filter_value(:meal_lunch), do: "lunch"
  defp meal_filter_value(:meal_dinner), do: "dinner"
  defp meal_filter_value(:meal_snacks), do: "snacks"

  defp role_tag_class do
    "border-base-300 bg-base-200 text-base-content/80"
  end

  defp cuisine_tag_class do
    "border-violet-200 bg-violet-100 text-violet-900 dark:border-violet-700/60 dark:bg-violet-900/30 dark:text-violet-100"
  end

  defp tag_chip_class(color_class, active?) do
    [
      "badge badge-sm cursor-pointer whitespace-nowrap border capitalize transition hover:brightness-95",
      color_class,
      active? && "ring-2 ring-primary/50 ring-offset-1 ring-offset-base-100"
    ]
  end

  defp cuisine_active?("", _cuisine), do: false

  defp cuisine_active?(left, right) do
    String.downcase(left) == String.downcase(right)
  end

  defp filters_active?(query, role, meal_tag, cuisine) do
    String.trim(query) != "" or role != "" or meal_tag != "" or cuisine != ""
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp time_summary(recipe) do
    total = Recipe.elapsed_minutes(recipe)
    if total > 0, do: "#{total} min", else: "time unknown"
  end

  defp label(atom), do: atom |> to_string() |> String.replace("_", " ")
end

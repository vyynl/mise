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

    {:ok,
     assign_async(socket, :recipes, fn ->
       {:ok, %{recipes: list(user, "", "", "")}}
     end)}
  end

  @impl true
  def handle_event("search", params, socket) do
    query = params["query"] || ""
    role = params["role"] || ""
    meal_tag = params["meal_tag"] || ""
    user = socket.assigns.current_user

    {:noreply,
     socket
     |> assign(:query, query)
     |> assign(:role, role)
     |> assign(:meal_tag, meal_tag)
     |> assign_async(:recipes, fn -> {:ok, %{recipes: list(user, query, role, meal_tag)}} end)}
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
              class="flex min-w-0 flex-1 flex-wrap gap-2"
            >
              <.recipe_filter_fields query={@query} role={@role} meal_tag={@meal_tag} />
            </form>
          </.toolbar>
        </.section_card>

        <.section_card class="mt-4" id="recipe-list">
          <div :if={!@recipes.ok?} aria-busy="true" class="space-y-3">
            <div :for={_ <- 1..4} class="skeleton-line w-full"></div>
          </div>

          <ul :if={@recipes.ok? and @recipes.result != []} class="divide-y divide-base-200">
            <li :for={recipe <- @recipes.result} class="flex flex-wrap items-center gap-3 py-3">
              <div class="grid size-14 shrink-0 place-items-center overflow-hidden rounded-field bg-base-200">
                <img
                  :if={recipe.image_url}
                  src={recipe.image_url}
                  alt=""
                  loading="lazy"
                  class="size-full object-cover"
                />
                <.icon
                  :if={!recipe.image_url}
                  name="hero-photo"
                  class="size-5 text-base-content/30"
                />
              </div>

              <div class="min-w-0 flex-1">
                <p class="flex flex-wrap items-center gap-2 font-medium">
                  <.link navigate={~p"/recipes/#{recipe.id}"} class="link link-hover">
                    {recipe.title}
                  </.link>
                  <.badge :if={recipe.public} tone={:success}>public</.badge>
                  <.badge :if={meal_tags(recipe) == []} tone={:warning}>unplanned</.badge>
                </p>
                <p class="mt-0.5 flex flex-wrap items-center gap-x-2 gap-y-1 text-xs muted">
                  <span class="capitalize">{label(recipe.role)}</span>
                  <span :if={recipe.cuisine}>· {recipe.cuisine}</span>
                  <span>· {recipe.servings} servings</span>
                  <span>· {time_summary(recipe)}</span>
                </p>
                <div :if={meal_tags(recipe) != []} class="mt-1 flex flex-wrap gap-1">
                  <.badge
                    :for={tag <- meal_tags(recipe)}
                    tone={:none}
                    class={["border", meal_tag_class(tag)]}
                  >
                    {meal_label(tag)}
                  </.badge>
                </div>
              </div>

              <div class="flex items-center gap-1">
                <.link navigate={~p"/recipes/#{recipe.id}"} class="btn btn-ghost btn-sm">Open</.link>
                <a
                  :if={recipe.public}
                  href={~p"/r/#{recipe.slug}"}
                  target="_blank"
                  class="btn btn-ghost btn-sm"
                  aria-label={"Open public page for #{recipe.title}"}
                >
                  <.icon name="hero-arrow-top-right-on-square" class="size-4" />
                </a>
              </div>
            </li>
          </ul>

          <.empty_state
            :if={@recipes.ok? and @recipes.result == []}
            icon="hero-book-open"
            title={
              if @query != "" or @role != "" or @meal_tag != "",
                do: "No recipes match",
                else: "No recipes yet"
            }
          >
            <%= if @query != "" or @role != "" or @meal_tag != "" do %>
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

          <form
            id="recipe-filters"
            phx-change="search"
            phx-submit="search"
            phx-debounce="200"
            class="flex flex-wrap gap-2"
          >
            <.recipe_filter_fields query={@query} role={@role} meal_tag={@meal_tag} />
          </form>

          <div :if={!@recipes.ok?} aria-busy="true" class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
            <div :for={_ <- 1..3} class="skeleton h-64 rounded-box"></div>
          </div>

          <section
            :if={@recipes.ok? and @recipes.result == []}
            class="card border border-base-300 p-6"
          >
            <p class="font-medium">
              {if @query != "" or @role != "" or @meal_tag != "",
                do: "No published recipes match.",
                else: "No published recipes yet."}
            </p>
            <p class="mt-1 text-sm opacity-70">
              Recipes marked for public browse will appear here.
            </p>
          </section>

          <section
            :if={@recipes.ok? and @recipes.result != []}
            class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3"
          >
            <article
              :for={recipe <- @recipes.result}
              class="card overflow-hidden border border-base-300 bg-base-100"
            >
              <div class="h-44 bg-base-200">
                <img
                  :if={recipe.image_url}
                  src={recipe.image_url}
                  alt={recipe.title}
                  loading="lazy"
                  class="h-full w-full object-cover"
                />
              </div>
              <div class="space-y-2 p-4">
                <h2 class="font-display text-xl font-semibold">
                  <.link href={~p"/r/#{recipe.slug}"} class="link link-hover">{recipe.title}</.link>
                </h2>
                <p :if={recipe.notes} class="line-clamp-3 text-sm opacity-70">{recipe.notes}</p>
                <p class="text-xs opacity-70">
                  {label(recipe.role)} · {recipe.servings} servings · {time_summary(recipe)}
                  <span :if={recipe.cuisine}> · {recipe.cuisine}</span>
                </p>
                <div :if={meal_tags(recipe) != []} class="flex flex-wrap gap-1 pt-1">
                  <.badge
                    :for={tag <- meal_tags(recipe)}
                    tone={:none}
                    class={["border", meal_tag_class(tag)]}
                  >
                    {meal_label(tag)}
                  </.badge>
                </div>
              </div>
            </article>
          </section>
        </div>
      </Layouts.public>
    <% end %>
    """
  end

  attr :query, :string, required: true
  attr :role, :string, required: true
  attr :meal_tag, :string, required: true

  defp recipe_filter_fields(assigns) do
    ~H"""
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

  defp list(user, query, role, meal_tag) do
    if user do
      Recipes.list_recipes(query: query, role: role, meal_tag: meal_tag)
    else
      Recipes.list_public_recipes(query: query, role: role, meal_tag: meal_tag)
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

  defp time_summary(recipe) do
    total = Recipe.elapsed_minutes(recipe)
    if total > 0, do: "#{total} min", else: "time unknown"
  end

  defp label(atom), do: atom |> to_string() |> String.replace("_", " ")
end

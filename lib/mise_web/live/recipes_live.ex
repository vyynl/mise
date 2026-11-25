defmodule MiseWeb.RecipesLive do
  @moduledoc """
  Signed-in recipe catalog.

  The list is a clean index; creation lives at `/recipes/new` and the signed-in
  detail page at `/recipes/:id`. Public links point at `/r/:slug`, which is
  served without authentication.
  """

  use MiseWeb, :live_view

  alias Mise.Recipes
  alias Mise.Recipes.Recipe

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Recipes")
     |> assign(:active, :recipes)
     |> assign(:query, "")
     |> assign(:role, "")
     |> assign(:meal_tag, "")
     |> assign_async(:recipes, fn -> {:ok, %{recipes: list("", "", "")}} end)}
  end

  @impl true
  def handle_event("search", params, socket) do
    query = params["query"] || ""
    role = params["role"] || ""
    meal_tag = params["meal_tag"] || ""

    {:noreply,
     socket
     |> assign(:query, query)
     |> assign(:role, role)
     |> assign(:meal_tag, meal_tag)
     |> assign_async(:recipes, fn -> {:ok, %{recipes: list(query, role, meal_tag)}} end)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={@active}>
      <.page_header>
        Recipes
        <:subtitle>
          Everything the household cooks. Public recipes also appear at /browse.
        </:subtitle>
        <:meta>
          <span>{if @recipes.ok?, do: length(@recipes.result), else: "…"} recipe(s)</span>
        </:meta>
        <:actions>
          <a href={~p"/browse"} class="btn btn-ghost btn-sm" target="_blank" rel="noopener">
            <.icon name="hero-globe-alt" class="size-4" /> Browse
          </a>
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
                  :for={role <- Mise.Recipes.Recipe.roles()}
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
                <.badge :for={tag <- meal_tags(recipe)} tone={:muted}>{meal_label(tag)}</.badge>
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
    """
  end

  defp list(query, role, meal_tag) do
    Recipes.list_recipes(query: query, role: role, meal_tag: meal_tag)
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

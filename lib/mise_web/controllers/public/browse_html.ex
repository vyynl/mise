defmodule MiseWeb.Public.BrowseHTML do
  @moduledoc "Public browse dashboard."
  use MiseWeb, :html

  def index(assigns) do
    ~H"""
    <Layouts.public flash={@flash} current_user={assigns[:current_user]}>
      <div class="space-y-6">
        <header class="space-y-1">
          <h1 class="display-xl">Browse recipes</h1>
          <p class="text-sm opacity-70">
            Public recipes from this household's kitchen. Read-only, no account needed.
          </p>
        </header>

        <form action={~p"/browse"} method="get" class="flex flex-wrap gap-2">
          <input
            type="search"
            name="q"
            aria-label="Search recipes"
            value={@filters.query}
            placeholder="Search recipes…"
            class="input input-bordered flex-1"
          />
          <select name="cuisine" aria-label="Filter by cuisine" class="select select-bordered">
            <option value="">All cuisines</option>
            <option :for={cuisine <- @cuisines} value={cuisine} selected={@filters.cuisine == cuisine}>
              {cuisine}
            </option>
          </select>
          <select name="role" aria-label="Filter by role" class="select select-bordered">
            <option value="">All roles</option>
            <option
              :for={role <- Mise.Recipes.Recipe.roles()}
              value={role}
              selected={@filters.role == Atom.to_string(role)}
            >
              {label(role)}
            </option>
          </select>
          <button type="submit" class="btn btn-primary">Filter</button>
        </form>

        <section
          :if={@recipes == []}
          class="index-card p-6 text-sm muted"
        >
          No public recipes match.
        </section>

        <section class="grid gap-4 sm:grid-cols-2">
          <article
            :for={recipe <- @recipes}
            class="index-card recipe-card hl group relative overflow-hidden"
          >
            <.link
              href={~p"/r/#{recipe.slug}"}
              class="absolute inset-0 z-0"
              aria-label={"Open #{recipe.title}"}
            >
              <span class="sr-only">Open {recipe.title}</span>
            </.link>
            <div class="pointer-events-none relative z-10 flex h-full flex-col">
              <img
                :if={recipe.image_url}
                src={recipe.image_url}
                alt={recipe.title}
                class="h-40 w-full object-cover"
              />
              <div class="p-4 space-y-1">
                <h2 class="font-display text-lg font-semibold transition-colors group-hover:text-primary">
                  {recipe.title}
                </h2>
                <p class="text-xs opacity-70">
                  {label(recipe.role)} · {recipe.cuisine || "no cuisine"} · {recipe.servings} servings
                </p>
                <div
                  :if={Mise.Recipes.Recipe.meal_tags(recipe) != []}
                  class="flex flex-wrap gap-1 pt-1"
                >
                  <.badge
                    :for={tag <- Mise.Recipes.Recipe.meal_tags(recipe)}
                    tone={:none}
                    class={["border", meal_tag_class(tag)]}
                  >
                    {meal_label(tag)}
                  </.badge>
                </div>
              </div>
            </div>
          </article>
        </section>
      </div>
    </Layouts.public>
    """
  end

  defp label(atom), do: atom |> Atom.to_string() |> String.replace("_", " ")

  defp meal_label(:meal_breakfast), do: "Breakfast"
  defp meal_label(:meal_lunch), do: "Lunch"
  defp meal_label(:meal_dinner), do: "Dinner"
  defp meal_label(:meal_snacks), do: "Snacks"
  defp meal_label(other), do: to_string(other)
end

defmodule MiseWeb.Public.BrowseHTML do
  @moduledoc "Public browse dashboard."
  use MiseWeb, :html

  def index(assigns) do
    ~H"""
    <div class="mx-auto max-w-4xl space-y-6">
      <header class="space-y-1">
        <h1 class="text-3xl font-semibold">Browse recipes</h1>
        <p class="text-sm opacity-70">
          Public recipes from this household's kitchen. Read-only, no account needed.
        </p>
      </header>

      <form action={~p"/browse"} method="get" class="flex flex-wrap gap-2">
        <input
          type="search"
          name="q"
          value={@filters.query}
          placeholder="Search recipes…"
          class="input input-bordered flex-1"
        />
        <select name="cuisine" class="select select-bordered">
          <option value="">All cuisines</option>
          <option :for={cuisine <- @cuisines} value={cuisine} selected={@filters.cuisine == cuisine}>
            {cuisine}
          </option>
        </select>
        <select name="role" class="select select-bordered">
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
        class="card border border-base-300 bg-base-100 p-6 text-sm opacity-70"
      >
        No public recipes match.
      </section>

      <section class="grid gap-4 sm:grid-cols-2">
        <article
          :for={recipe <- @recipes}
          class="card border border-base-300 bg-base-100 overflow-hidden"
        >
          <img
            :if={recipe.image_url}
            src={recipe.image_url}
            alt={recipe.title}
            class="h-40 w-full object-cover"
          />
          <div class="p-4 space-y-1">
            <h2 class="font-semibold">
              <.link href={~p"/r/#{recipe.slug}"} class="link link-hover">{recipe.title}</.link>
            </h2>
            <p class="text-xs opacity-70">
              {label(recipe.role)} · {recipe.cuisine || "no cuisine"} · {recipe.servings} servings
            </p>
          </div>
        </article>
      </section>
    </div>
    """
  end

  defp label(atom), do: atom |> Atom.to_string() |> String.replace("_", " ")
end

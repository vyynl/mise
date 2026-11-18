defmodule MiseWeb.RecipesLive do
  @moduledoc """
  Signed-in recipe catalog: search, manual creation, and editing.

  Public links point at `/r/:slug`, which is served without authentication.
  Imports have their own screen (`/recipes/import`).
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
     |> assign(:query, "")
     |> assign(:role, "")
     |> assign(:editing, nil)
     |> assign(:form_errors, [])
     |> load()}
  end

  @impl true
  def handle_event("search", params, socket) do
    {:noreply,
     socket
     |> assign(:query, params["query"] || "")
     |> assign(:role, params["role"] || "")
     |> load()}
  end

  def handle_event("create", %{"recipe" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> create_recipe(socket, user, params)
      _ -> unauthenticated(socket)
    end
  end

  def handle_event("edit", %{"id" => id}, socket) do
    case Recipes.get_recipe(parse_id(id)) do
      nil -> {:noreply, put_flash(socket, :error, "Recipe not found.")}
      recipe -> {:noreply, assign(socket, :editing, recipe)}
    end
  end

  def handle_event("cancel_edit", _params, socket) do
    {:noreply, assign(socket, :editing, nil)}
  end

  def handle_event("update", %{"recipe" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> update_recipe(socket, params)
      _ -> unauthenticated(socket)
    end
  end

  defp create_recipe(socket, user, params) do
    case Recipes.create_recipe(recipe_attrs(params), user) do
      {:ok, recipe} ->
        {:noreply,
         socket
         |> load()
         |> assign(:form_errors, [])
         |> put_flash(:info, "Added #{recipe.title}.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form_errors, error_messages(changeset))}
    end
  end

  defp update_recipe(socket, params) do
    case socket.assigns.editing do
      %Recipe{} = recipe -> persist_recipe(socket, recipe, params)
      _ -> {:noreply, put_flash(socket, :error, "Choose a recipe to edit first.")}
    end
  end

  defp persist_recipe(socket, recipe, params) do
    case Recipes.update_recipe(recipe, recipe_attrs(params)) do
      {:ok, updated} ->
        {:noreply,
         socket
         |> assign(:editing, nil)
         |> load()
         |> put_flash(:info, "Updated #{updated.title}.")}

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
          <h1 class="text-2xl font-semibold">Recipes</h1>
          <p class="text-sm opacity-70">
            Every recipe has a public URL. Only public recipes appear in the browse catalog.
          </p>
        </div>
        <div class="flex gap-2">
          <.link navigate={~p"/browse"} class="btn btn-ghost">Browse</.link>
          <.link navigate={~p"/recipes/import"} class="btn btn-primary">Import from URL</.link>
        </div>
      </div>

      <section class="card border border-base-300 bg-base-100 p-4">
        <form id="recipe-search" phx-change="search" phx-debounce="200" class="flex flex-wrap gap-2">
          <input
            type="search"
            name="query"
            value={@query}
            placeholder="Search recipes…"
            class="input input-bordered flex-1"
          />
          <select name="role" class="select select-bordered">
            <option value="">All roles</option>
            <option
              :for={role <- Recipe.roles()}
              value={role}
              selected={@role == Atom.to_string(role)}
            >
              {label(role)}
            </option>
          </select>
        </form>
      </section>

      <section class="card border border-base-300 bg-base-100 p-4 space-y-3">
        <h2 class="font-semibold">
          {if @editing, do: "Edit #{@editing.title}", else: "Add a recipe"}
        </h2>

        <p :for={message <- @form_errors} class="text-sm text-error">{message}</p>

        <form
          id="recipe-form"
          phx-submit={if @editing, do: "update", else: "create"}
          class="grid gap-3 sm:grid-cols-3"
        >
          <.recipe_fields recipe={@editing} />
          <div class="sm:col-span-3 flex gap-2">
            <button type="submit" class="btn btn-primary">
              {if @editing, do: "Save changes", else: "Add recipe"}
            </button>
            <button :if={@editing} type="button" phx-click="cancel_edit" class="btn btn-ghost">Cancel</button>
          </div>
        </form>
      </section>

      <section class="card border border-base-300 bg-base-100 p-4">
        <ul class="divide-y divide-base-200">
          <li :for={recipe <- @recipes} class="flex flex-wrap items-center justify-between gap-2 py-3">
            <div class="min-w-0">
              <p class="font-medium">
                <.link href={~p"/r/#{recipe.slug}"} target="_blank" class="link link-hover">
                  {recipe.title}
                </.link>
                <span :if={recipe.public} class="badge badge-sm badge-success">public</span>
              </p>
              <p class="text-xs opacity-60">
                {label(recipe.role)} · {recipe.cuisine || "no cuisine"} · {recipe.servings} servings · {time_summary(
                  recipe
                )}
              </p>
            </div>
            <button
              type="button"
              class="btn btn-ghost btn-sm"
              phx-click="edit"
              phx-value-id={recipe.id}
            >
              Edit
            </button>
          </li>
          <li :if={@recipes == []} class="py-3 text-sm opacity-70">
            No recipes yet. Add one or import from a URL.
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  attr :recipe, :any, default: nil

  defp recipe_fields(assigns) do
    ~H"""
    <label class="form-control sm:col-span-2">
      <span class="label-text">Title</span>
      <input
        type="text"
        name="recipe[title]"
        value={@recipe && @recipe.title}
        required
        class="input input-bordered"
      />
    </label>
    <label class="form-control">
      <span class="label-text">Role</span>
      <select name="recipe[role]" class="select select-bordered">
        <option :for={role <- Recipe.roles()} value={role} selected={@recipe && @recipe.role == role}>
          {label(role)}
        </option>
      </select>
    </label>
    <label class="form-control">
      <span class="label-text">Cuisine</span>
      <input
        type="text"
        name="recipe[cuisine]"
        value={@recipe && @recipe.cuisine}
        class="input input-bordered"
      />
    </label>
    <label class="form-control">
      <span class="label-text">Chef / origin</span>
      <input
        type="text"
        name="recipe[chef_or_origin]"
        value={@recipe && @recipe.chef_or_origin}
        class="input input-bordered"
      />
    </label>
    <label class="form-control">
      <span class="label-text">Servings</span>
      <input
        type="number"
        min="1"
        name="recipe[servings]"
        value={(@recipe && @recipe.servings) || 2}
        class="input input-bordered"
      />
    </label>
    <label class="form-control">
      <span class="label-text">Prep minutes</span>
      <input
        type="number"
        min="0"
        name="recipe[prep_minutes]"
        value={@recipe && @recipe.prep_minutes}
        class="input input-bordered"
      />
    </label>
    <label class="form-control">
      <span class="label-text">Cook minutes</span>
      <input
        type="number"
        min="0"
        name="recipe[cook_minutes]"
        value={@recipe && @recipe.cook_minutes}
        class="input input-bordered"
      />
    </label>
    <label class="form-control sm:col-span-2">
      <span class="label-text">Image URL</span>
      <input
        type="url"
        name="recipe[image_url]"
        value={@recipe && @recipe.image_url}
        class="input input-bordered"
      />
    </label>
    <label class="label cursor-pointer justify-start gap-2">
      <input
        type="checkbox"
        name="recipe[public]"
        value="true"
        checked={@recipe && @recipe.public}
        class="checkbox"
      />
      <span class="label-text">List in public browse</span>
    </label>
    <label class="form-control sm:col-span-3">
      <span class="label-text">Ingredients (one per line)</span>
      <textarea name="recipe[raw_ingredients]" rows="5" class="textarea textarea-bordered">{(@recipe && Enum.join(@recipe.raw_ingredients, "\n")) || ""}</textarea>
    </label>
    <label class="form-control sm:col-span-3">
      <span class="label-text">Instructions</span>
      <textarea name="recipe[instructions]" rows="8" class="textarea textarea-bordered">{(@recipe && @recipe.instructions) || ""}</textarea>
    </label>
    """
  end

  defp unauthenticated(socket) do
    {:noreply, put_flash(socket, :error, "Sign in to continue.")}
  end

  defp load(socket) do
    assign(
      socket,
      :recipes,
      Recipes.list_recipes(query: socket.assigns.query, role: socket.assigns.role)
    )
  end

  defp recipe_attrs(params) do
    %{
      title: params["title"],
      role: params["role"],
      cuisine: blank_to_nil(params["cuisine"]),
      chef_or_origin: blank_to_nil(params["chef_or_origin"]),
      servings: integer(params["servings"]) || 2,
      prep_minutes: integer(params["prep_minutes"]),
      cook_minutes: integer(params["cook_minutes"]),
      image_url: blank_to_nil(params["image_url"]),
      public: params["public"] == "true",
      raw_ingredients: params["raw_ingredients"] || "",
      instructions: blank_to_nil(params["instructions"])
    }
  end

  defp integer(nil), do: nil
  defp integer(""), do: nil

  defp integer(value) do
    case Integer.parse(to_string(value)) do
      {number, ""} -> number
      _ -> nil
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp time_summary(recipe) do
    total = (recipe.prep_minutes || 0) + (recipe.cook_minutes || 0)
    if total > 0, do: "#{total} min", else: "time unknown"
  end

  defp label(atom), do: atom |> Atom.to_string() |> String.replace("_", " ")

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

defmodule MiseWeb.RecipeImportLive do
  @moduledoc """
  URL import confirmation screen.

  Nothing is written until the user submits the reviewed proposal. A component
  split is only offered when the importer found named sections, and it is
  opt-in.
  """

  use MiseWeb, :live_view

  alias Mise.Recipes
  alias Mise.Recipes.{Importer, Recipe}

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Import recipe")
     |> assign(:url, "")
     |> assign(:proposal, nil)
     |> assign(:error, nil)
     |> assign(:form_errors, [])
     |> assign(:include_components, false)}
  end

  @impl true
  def handle_event("preview", %{"url" => url}, socket) do
    case Importer.fetch(url) do
      {:ok, proposal} ->
        {:noreply,
         socket
         |> assign(:url, url)
         |> assign(:proposal, proposal)
         |> assign(:error, nil)
         |> assign(:form_errors, [])
         |> assign(:include_components, proposal.components != [])}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:url, url)
         |> assign(:proposal, nil)
         |> assign(:error, error_message(reason))}
    end
  end

  def handle_event("commit", %{"import" => params}, socket) do
    case socket.assigns.proposal do
      nil ->
        {:noreply, put_flash(socket, :error, "Preview a URL before importing.")}

      proposal ->
        merged = Map.merge(proposal, overrides(params))
        components = if params["include_components"] == "true", do: proposal.components, else: []

        case Recipes.commit_import(merged, socket.assigns.current_user,
               components: components,
               public: params["public"] == "true"
             ) do
          {:ok, recipe} ->
            {:noreply,
             socket
             |> put_flash(:info, "Imported #{recipe.title}.")
             |> push_navigate(to: ~p"/recipes")}

          {:error, %Ecto.Changeset{} = changeset} ->
            {:noreply, assign(socket, :form_errors, error_messages(changeset))}

          {:error, _reason} ->
            {:noreply,
             put_flash(socket, :error, "Import failed. Review the fields and try again.")}
        end
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user}>
      <h1 class="text-2xl font-semibold">Import a recipe</h1>
      <p class="text-sm opacity-70">
        JSON-LD first, then a heuristic fallback. You confirm every field before it is saved.
      </p>

      <section class="card border border-base-300 bg-base-100 p-4 space-y-2">
        <form id="import-url" phx-submit="preview" class="flex flex-wrap gap-2">
          <input
            type="url"
            name="url"
            value={@url}
            placeholder="https://example.com/recipe"
            required
            class="input input-bordered flex-1"
          />
          <button type="submit" class="btn btn-primary">Preview</button>
        </form>
        <p :if={@error} class="text-sm text-error">{@error}</p>
      </section>

      <section :if={@proposal} class="card border border-base-300 bg-base-100 p-4 space-y-3">
        <div class="flex flex-wrap items-center gap-2">
          <h2 class="font-semibold">Review</h2>
          <span class="badge badge-ghost">{length(@proposal.raw_ingredients)} ingredients</span>
          <span :if={@proposal.components != []} class="badge badge-info">
            {length(@proposal.components)} component(s) proposed
          </span>
        </div>

        <p :for={warning <- @proposal.warnings} class="text-sm text-warning">{warning}</p>
        <p :for={message <- @form_errors} class="text-sm text-error">{message}</p>

        <form id="import-commit" phx-submit="commit" class="grid gap-3 sm:grid-cols-3">
          <label class="form-control sm:col-span-2">
            <span class="label-text">Title</span>
            <input
              type="text"
              name="import[title]"
              value={@proposal.title}
              required
              class="input input-bordered"
            />
          </label>
          <label class="form-control">
            <span class="label-text">Role</span>
            <select name="import[role]" class="select select-bordered">
              <option :for={role <- Recipe.roles()} value={role} selected={@proposal.role == role}>
                {label(role)}
              </option>
            </select>
          </label>
          <label class="form-control">
            <span class="label-text">Cuisine</span>
            <input
              type="text"
              name="import[cuisine]"
              value={@proposal.cuisine}
              class="input input-bordered"
            />
          </label>
          <label class="form-control">
            <span class="label-text">Servings</span>
            <input
              type="number"
              min="1"
              name="import[servings]"
              value={@proposal.servings}
              class="input input-bordered"
            />
          </label>
          <label class="form-control">
            <span class="label-text">Prep minutes</span>
            <input
              type="number"
              min="0"
              name="import[prep_minutes]"
              value={@proposal.prep_minutes}
              class="input input-bordered"
            />
          </label>
          <label class="form-control">
            <span class="label-text">Cook minutes</span>
            <input
              type="number"
              min="0"
              name="import[cook_minutes]"
              value={@proposal.cook_minutes}
              class="input input-bordered"
            />
          </label>
          <label class="form-control sm:col-span-3">
            <span class="label-text">Ingredients (one per line)</span>
            <textarea name="import[raw_ingredients]" rows="8" class="textarea textarea-bordered">{Enum.join(@proposal.raw_ingredients, "\n")}</textarea>
          </label>
          <label class="form-control sm:col-span-3">
            <span class="label-text">Instructions</span>
            <textarea name="import[instructions]" rows="10" class="textarea textarea-bordered">{@proposal.instructions}</textarea>
          </label>

          <label
            :if={@proposal.components != []}
            class="label cursor-pointer justify-start gap-2 sm:col-span-2"
          >
            <input
              type="checkbox"
              name="import[include_components]"
              value="true"
              checked={@include_components}
              class="checkbox"
            />
            <span class="label-text">
              Create {length(@proposal.components)} component recipe(s): {Enum.map_join(
                @proposal.components,
                ", ",
                & &1.title
              )}
            </span>
          </label>

          <label class="label cursor-pointer justify-start gap-2">
            <input type="checkbox" name="import[public]" value="true" class="checkbox" />
            <span class="label-text">List in public browse</span>
          </label>

          <div class="sm:col-span-3">
            <button type="submit" class="btn btn-primary">Import recipe</button>
          </div>
        </form>
      </section>
    </Layouts.app>
    """
  end

  defp overrides(params) do
    %{
      title: params["title"],
      role: role_atom(params["role"]),
      cuisine: blank_to_nil(params["cuisine"]),
      servings: integer(params["servings"]) || 2,
      prep_minutes: integer(params["prep_minutes"]),
      cook_minutes: integer(params["cook_minutes"]),
      instructions: blank_to_nil(params["instructions"]),
      raw_ingredients: split_lines(params["raw_ingredients"])
    }
  end

  defp role_atom(role) when is_binary(role) do
    Enum.find(Recipe.roles(), &(Atom.to_string(&1) == role)) || :entree
  end

  defp role_atom(_), do: :entree

  defp split_lines(nil), do: []

  defp split_lines(text) do
    text |> String.split("\n", trim: true) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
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

  defp label(atom), do: atom |> Atom.to_string() |> String.replace("_", " ")

  defp error_message(:invalid_scheme), do: "Only http(s) URLs can be imported."
  defp error_message(:invalid_url), do: "That URL is not valid."
  defp error_message(:private_host), do: "Private and loopback hosts are not importable."
  defp error_message(:request_failed), do: "Could not fetch that page."
  defp error_message(:invalid_html), do: "That page could not be parsed."
  defp error_message({:http_status, status}), do: "The site returned HTTP #{status}."
  defp error_message(_reason), do: "Import failed. Try another URL."

  defp error_messages(%Ecto.Changeset{} = changeset) do
    Enum.map(changeset.errors, fn {field, {message, _opts}} -> "#{field} #{message}" end)
  end
end

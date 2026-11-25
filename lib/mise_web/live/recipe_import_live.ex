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
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> preview(socket, url)
      {:error, _reason} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_event("commit", %{"import" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> commit(socket, user, params)
      {:error, _reason} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_event("role_changed", %{"import" => %{"role" => role}}, socket) do
    case socket.assigns.proposal do
      nil ->
        {:noreply, socket}

      proposal ->
        {:noreply, assign(socket, :proposal, Map.put(proposal, :role, role_atom(role)))}
    end
  end

  defp preview(socket, url) do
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

  defp commit(socket, user, params) do
    case socket.assigns.proposal do
      nil ->
        {:noreply, put_flash(socket, :error, "Preview a URL before importing.")}

      proposal ->
        merged = Map.merge(proposal, overrides(params))
        components = if params["include_components"] == "true", do: proposal.components, else: []

        case Recipes.commit_import(merged, user,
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
    <Layouts.app flash={@flash} current_user={@current_user} active={:recipes}>
      <.page_header>
        Import a recipe
        <:subtitle>
          JSON-LD first, then a heuristic fallback. You review every field before
          anything is written.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/recipes"} class="btn btn-ghost btn-sm">Back to recipes</.link>
        </:actions>
      </.page_header>

      <div class="mx-auto mt-6 max-w-3xl space-y-4">
        <.section_card title="Recipe URL">
          <form id="import-url" phx-submit="preview" class="space-y-3">
            <.field for="import-url-field" label="Recipe URL" hint="Public http(s) pages only.">
              <input
                id="import-url-field"
                type="url"
                name="url"
                value={@url}
                placeholder="https://example.com/recipe"
                required
                class="input input-bordered w-full"
              />
            </.field>
            <div class="flex items-center gap-3">
              <button type="submit" class="btn btn-primary" phx-disable-with="Fetching…">
                Preview
              </button>
              <span class="hidden items-center gap-2 text-sm muted phx-submit-loading:flex">
                <span class="loading loading-spinner loading-sm" aria-hidden="true"></span>
                Fetching and parsing…
              </span>
            </div>
            <p :if={@error} class="rounded-field bg-error/10 p-2 text-sm text-error" role="alert">
              {@error}
            </p>
          </form>
        </.section_card>

        <section :if={@proposal} class="space-y-4" aria-labelledby="import-review-heading">
          <.section_card title="Review before saving" id="import-review">
            <div class="mb-3 flex flex-wrap items-center gap-2">
              <.badge tone={:muted}>{length(@proposal.raw_ingredients)} ingredients</.badge>
              <.badge :if={@proposal.components != []} tone={:info}>
                {length(@proposal.components)} component(s) proposed
              </.badge>
            </div>

            <p :for={warning <- @proposal.warnings} class="text-sm text-warning">{warning}</p>
            <p :for={message <- @form_errors} class="text-sm text-error">{message}</p>

            <form id="import-commit" phx-submit="commit" class="mt-3 space-y-5">
              <fieldset class="space-y-3">
                <legend class="eyebrow mb-2">Basics</legend>
                <.field for="import-title" label="Title">
                  <input
                    id="import-title"
                    type="text"
                    name="import[title]"
                    value={@proposal.title}
                    required
                    class="input input-bordered w-full"
                  />
                </.field>
                <div class="grid gap-3 sm:grid-cols-2">
                  <.field for="import-role" label="Culinary role">
                    <select
                      id="import-role"
                      name="import[role]"
                      phx-change="role_changed"
                      class="select select-bordered w-full"
                    >
                      <option
                        :for={role <- Recipe.roles()}
                        value={role}
                        selected={@proposal.role == role}
                      >
                        {label(role)}
                      </option>
                    </select>
                  </.field>
                  <.field for="import-cuisine" label="Cuisine">
                    <input
                      id="import-cuisine"
                      type="text"
                      name="import[cuisine]"
                      value={@proposal.cuisine}
                      class="input input-bordered w-full"
                    />
                  </.field>
                  <.field for="import-servings" label="Servings">
                    <input
                      id="import-servings"
                      type="number"
                      min="1"
                      name="import[servings]"
                      value={@proposal.servings}
                      class="input input-bordered w-full"
                    />
                  </.field>
                </div>
                <div class="grid gap-3 sm:grid-cols-3">
                  <.field for="import-prep" label="Prep minutes (elapsed)">
                    <input
                      id="import-prep"
                      type="number"
                      min="0"
                      name="import[prep_minutes]"
                      value={@proposal.prep_minutes}
                      class="input input-bordered w-full"
                    />
                  </.field>
                  <.field for="import-cook" label="Cook minutes (elapsed)">
                    <input
                      id="import-cook"
                      type="number"
                      min="0"
                      name="import[cook_minutes]"
                      value={@proposal.cook_minutes}
                      class="input input-bordered w-full"
                    />
                  </.field>
                  <.field for="import-active" label="Hands-on minutes">
                    <input
                      id="import-active"
                      type="number"
                      min="0"
                      name="import[active_minutes]"
                      value={@proposal.active_minutes}
                      class="input input-bordered w-full"
                    />
                  </.field>
                </div>
              </fieldset>

              <fieldset class="space-y-1 border-t border-base-200 pt-4">
                <legend class="eyebrow mb-2">Meal tags</legend>
                <div class="grid gap-1 sm:grid-cols-2">
                  <.checkbox_field
                    :for={{field, label} <- import_tag_options()}
                    id={"import-#{field}"}
                    name={"import[#{field}]"}
                    label={label}
                    checked={Map.get(Recipe.default_meal_tags(@proposal.role), field, false)}
                  />
                </div>
              </fieldset>

              <fieldset class="space-y-3 border-t border-base-200 pt-4">
                <legend class="eyebrow mb-2">Content</legend>
                <.field for="import-ingredients" label="Ingredients (one per line)">
                  <textarea
                    id="import-ingredients"
                    name="import[raw_ingredients]"
                    rows="8"
                    class="textarea textarea-bordered w-full"
                  >{Enum.join(@proposal.raw_ingredients, "\n")}</textarea>
                </.field>
                <.field for="import-instructions" label="Instructions">
                  <textarea
                    id="import-instructions"
                    name="import[instructions]"
                    rows="10"
                    class="textarea textarea-bordered w-full"
                  >{@proposal.instructions}</textarea>
                </.field>
              </fieldset>

              <fieldset class="space-y-2 border-t border-base-200 pt-4">
                <legend class="eyebrow mb-2">Publishing</legend>
                <.checkbox_field
                  :if={@proposal.components != []}
                  id="import-components"
                  name="import[include_components]"
                  label={"Create #{length(@proposal.components)} component recipe(s): #{Enum.map_join(@proposal.components, ", ", & &1.title)}"}
                  checked={@include_components}
                />
                <.checkbox_field
                  id="import-public"
                  name="import[public]"
                  label="List in public browse"
                />
              </fieldset>

              <div class="flex justify-end gap-2 border-t border-base-200 pt-4">
                <button type="submit" class="btn btn-primary" phx-disable-with="Saving…">
                  Import recipe
                </button>
              </div>
            </form>
          </.section_card>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp import_tag_options do
    [
      {:meal_breakfast, "Breakfast"},
      {:meal_lunch, "Lunch"},
      {:meal_dinner, "Dinner"},
      {:meal_snacks, "Snacks"}
    ]
  end

  defp overrides(params) do
    tag_fields = [:meal_breakfast, :meal_lunch, :meal_dinner, :meal_snacks]

    tag_attrs =
      for field <- tag_fields,
          Map.has_key?(params, Atom.to_string(field)),
          into: %{} do
        {field, params[Atom.to_string(field)] == "true"}
      end

    %{
      title: params["title"],
      role: role_atom(params["role"]),
      cuisine: blank_to_nil(params["cuisine"]),
      servings: integer(params["servings"]) || 2,
      prep_minutes: integer(params["prep_minutes"]),
      cook_minutes: integer(params["cook_minutes"]),
      active_minutes: integer(params["active_minutes"]),
      instructions: blank_to_nil(params["instructions"]),
      raw_ingredients: split_lines(params["raw_ingredients"])
    }
    |> Map.merge(tag_attrs)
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

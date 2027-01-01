defmodule MiseWeb.RecipeImportLive do
  @moduledoc """
  URL import confirmation screen.

  Nothing is written until the user submits the reviewed proposal. The review
  is structured (group, quantity, measure, ingredient, notes, match) with the
  raw line kept visible for auditing. A component split is only offered when the
  importer found a section that owns ingredients, and it is opt-in.
  """

  use MiseWeb, :live_view

  alias Mise.Ingredients.Matcher
  alias Mise.Measurement
  alias Mise.Recipes
  alias Mise.Recipes.{Importer, Instructions, PhotoImport, Recipe}

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Import recipe")
     |> assign(:url, "")
     |> assign(:proposal, nil)
     |> assign(:proposals, [])
     |> assign(:active_index, 0)
     |> assign(:selected, [])
     |> assign(:error, nil)
     |> assign(:photo_error, nil)
     |> assign(:form_errors, [])
     |> assign(:include_components, false)
     |> allow_upload(:photo,
       accept: ~w(.jpg .jpeg .png .webp image/jpeg image/png image/webp),
       max_entries: PhotoImport.max_images(),
       max_file_size: 10_000_000
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    url = params["url"]

    if is_binary(url) and url != "" and connected?(socket) and socket.assigns.url != url do
      case MiseWeb.LiveAuth.authorize(socket) do
        {:ok, _user} -> preview(socket, url)
        {:error, _reason} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
      end
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("preview", %{"url" => url}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> preview(socket, url)
      {:error, _reason} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_event("commit", %{"import" => params} = event, socket) do
    authorize_event(socket, fn user -> commit(socket, user, params, event) end)
  end

  def handle_event("toggle_selection", %{"index" => index}, socket) do
    authorize_event(socket, fn _user ->
      {:noreply, assign(socket, :selected, toggle_selected(socket, index))}
    end)
  end

  def handle_event("select_recipes", %{"selected" => selected}, socket) do
    authorize_event(socket, fn _user ->
      indices = parse_selected_indices(selected, length(socket.assigns.proposals))
      {:noreply, assign(socket, :selected, indices)}
    end)
  end

  def handle_event(event, %{"index" => index}, socket)
      when event in ["review_proposal", "select_proposal", "choose_proposal"] do
    authorize_event(socket, fn _user -> {:noreply, review_proposal(socket, index)} end)
  end

  def handle_event("validate_photo", _params, socket), do: {:noreply, socket}

  def handle_event("photo_preview", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> photo_preview(socket, user)
      {:error, _reason} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_event("preview_changed", %{"import" => params}, socket) do
    case {MiseWeb.LiveAuth.authorize(socket), socket.assigns.proposal} do
      {{:ok, _user}, %{} = proposal} ->
        {:noreply, update_active_proposal(socket, proposal, &apply_preview_changes(&1, params))}

      {{:ok, _user}, nil} ->
        {:noreply, socket}

      {{:error, _reason}, _proposal} ->
        {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_event("remove_ingredient", %{"index" => index}, socket) do
    index = parse_index(index)
    update_ingredient_rows(socket, fn rows -> remove_row(rows, index) end)
  end

  def handle_event("reorder_ingredient", %{"from" => from, "to" => to}, socket) do
    from = parse_index(from)
    to = parse_index(to)
    update_ingredient_rows(socket, fn rows -> move_row(rows, from, to) end)
  end

  defp authorize_event(socket, fun) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> fun.(user)
      {:error, _reason} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  defp toggle_selected(socket, index) do
    count = length(socket.assigns.proposals)

    case parse_index(index) do
      position when is_integer(position) and position >= 0 and position < count ->
        toggle_selected_position(socket.assigns.selected, position)

      _position ->
        socket.assigns.selected
    end
  end

  defp toggle_selected_position(selected, position) do
    if position in selected do
      List.delete(selected, position)
    else
      Enum.sort([position | selected])
    end
  end

  defp review_proposal(socket, index) do
    count = length(socket.assigns.proposals)

    case parse_index(index) do
      position when is_integer(position) and position >= 0 and position < count ->
        case Enum.at(socket.assigns.proposals, position) do
          nil -> socket
          proposal -> activate_proposal(socket, position, proposal)
        end

      _position ->
        socket
    end
  end

  defp activate_proposal(socket, position, proposal) do
    selected =
      if socket.assigns.selected == [socket.assigns.active_index] do
        [position]
      else
        socket.assigns.selected
      end

    socket
    |> assign(:active_index, position)
    |> assign(:proposal, proposal)
    |> assign(:selected, selected)
    |> assign(:form_errors, [])
    |> assign(:include_components, proposal.components != [])
  end

  defp update_ingredient_rows(socket, update) do
    case {MiseWeb.LiveAuth.authorize(socket), socket.assigns.proposal} do
      {{:ok, _user}, %{ingredients: rows} = proposal} ->
        {:noreply,
         update_active_proposal(socket, proposal, fn active ->
           %{active | ingredients: update.(rows)}
         end)}

      {{:ok, _user}, _proposal} ->
        {:noreply, socket}

      {{:error, _reason}, _proposal} ->
        {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  defp update_active_proposal(socket, _proposal, update) do
    updated = update.(socket.assigns.proposal)
    proposals = List.replace_at(socket.assigns.proposals, socket.assigns.active_index, updated)
    assign(socket, proposal: updated, proposals: proposals)
  end

  defp remove_row(rows, nil), do: rows
  defp remove_row(rows, index) when index < 0 or index >= length(rows), do: rows
  defp remove_row(rows, index), do: List.delete_at(rows, index)

  defp move_row(rows, from, to)
       when is_integer(from) and is_integer(to) and from != to and
              from >= 0 and from < length(rows) and to >= 0 and to < length(rows) do
    {row, rest} = List.pop_at(rows, from)
    List.insert_at(rest, to, row)
  end

  defp move_row(rows, _from, _to), do: rows

  defp parse_index(index) when is_integer(index), do: index

  defp parse_index(index) when is_binary(index) do
    case Integer.parse(index) do
      {value, _} -> value
      :error -> nil
    end
  end

  defp parse_index(_index), do: nil

  defp preview(socket, url) do
    case Importer.fetch_many(url) do
      {:ok, [proposal | _rest] = proposals} ->
        {:noreply,
         socket
         |> assign(:url, url)
         |> assign(:proposals, proposals)
         |> assign(:proposal, proposal)
         |> assign(:active_index, 0)
         |> assign(:selected, [0])
         |> assign(:error, nil)
         |> assign(:form_errors, [])
         |> assign(:include_components, proposal.components != [])}

      {:ok, []} ->
        {:noreply,
         socket
         |> assign(:url, url)
         |> assign(:proposals, [])
         |> assign(:proposal, nil)
         |> assign(:active_index, 0)
         |> assign(:selected, [])
         |> assign(:error, "No recipes found on that page.")}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:url, url)
         |> assign(:proposals, [])
         |> assign(:proposal, nil)
         |> assign(:active_index, 0)
         |> assign(:selected, [])
         |> assign(:error, error_message(reason))}
    end
  end

  defp photo_preview(socket, user) do
    images =
      consume_uploaded_entries(socket, :photo, fn %{path: path}, entry ->
        {:ok, {File.read!(path), entry.client_type}}
      end)

    case images do
      [] ->
        {:noreply, assign(socket, :photo_error, "Choose at least one photo.")}

      photos ->
        case PhotoImport.propose_many(photos, show_nutrition: user.show_nutrition) do
          {:ok, attrs} ->
            proposal = Importer.from_text(attrs)

            {:noreply,
             socket
             |> assign(:url, "")
             |> assign(:proposals, [proposal])
             |> assign(:proposal, proposal)
             |> assign(:active_index, 0)
             |> assign(:selected, [0])
             |> assign(:error, nil)
             |> assign(:photo_error, nil)
             |> assign(:form_errors, [])
             |> assign(:include_components, false)}

          {:error, reason} ->
            {:noreply, assign(socket, :photo_error, photo_error(reason))}
        end
    end
  end

  defp photo_error(:vision_unavailable) do
    "Photo reading needs a vision model. Set LLM_API_KEY or LLM_VISION_API_KEY, or enter the recipe manually."
  end

  defp photo_error(:no_images), do: "Choose at least one photo."
  defp photo_error(:invalid_image), do: "Choose at least one valid photo."

  defp photo_error(:too_many_images),
    do: "Use up to #{PhotoImport.max_images()} photos for one recipe."

  defp photo_error(:unsupported_image_type), do: "Use JPEG, PNG or WebP photos."

  defp photo_error({:nutrition_blocked, _reason}) do
    "That page contains nutrition details, which are hidden under your settings. " <>
      "Enter the recipe without those details."
  end

  defp photo_error(:invalid_output) do
    "I couldn't read that page. Try a clearer photo, or enter the recipe manually."
  end

  defp photo_error({:http_status, status}) do
    "The vision service returned HTTP #{status}. Try again, or enter the recipe manually."
  end

  defp photo_error(_reason) do
    "I couldn't read that photo. Try again, or enter the recipe manually."
  end

  defp commit(socket, user, params, event_params) do
    case socket.assigns.proposals do
      [] ->
        {:noreply, put_flash(socket, :error, "Preview a URL before importing.")}

      proposals ->
        commit_selected(socket, user, proposals, params, event_params)
    end
  end

  defp commit_selected(socket, user, proposals, params, event_params) do
    case selected_indices(event_params, params, socket) do
      {:error, :none} ->
        {:noreply, put_flash(socket, :error, "Choose at least one recipe to import.")}

      {:ok, indices} ->
        finish_commit(socket, user, proposals, indices, params)
    end
  end

  defp finish_commit(socket, user, proposals, indices, params) do
    case commit_proposals(socket, user, proposals, indices, params) do
      {:ok, [recipe]} ->
        {:noreply,
         socket
         |> put_flash(:info, "Imported #{recipe.title}.")
         |> push_navigate(to: ~p"/recipes")}

      {:ok, recipes} ->
        {:noreply,
         socket
         |> put_flash(:info, "Imported #{length(recipes)} recipes.")
         |> push_navigate(to: ~p"/recipes")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form_errors, error_messages(changeset))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Import failed. Review the fields and try again.")}
    end
  end

  defp commit_proposals(socket, user, proposals, [index], params) do
    proposal = Enum.at(proposals, index)
    public = params["public"] == "true"

    result =
      if index == socket.assigns.active_index do
        proposal = active_commit_proposal(proposal, params)
        Recipes.commit_import(proposal, user, public: public)
      else
        Recipes.commit_import(proposal, user, public: public)
      end

    case result do
      {:ok, recipe} -> {:ok, [recipe]}
      {:error, reason} -> {:error, reason}
    end
  end

  defp commit_proposals(socket, user, proposals, indices, params) do
    selected =
      Enum.map(indices, fn index ->
        proposal = Enum.at(proposals, index)
        active_commit_proposal(proposal, index, socket, params)
      end)

    Recipes.commit_import_many(selected, user, public: params["public"] == "true")
  end

  defp active_commit_proposal(proposal, index, socket, params) do
    if index == socket.assigns.active_index do
      active_commit_proposal(proposal, params)
    else
      proposal
    end
  end

  defp active_commit_proposal(proposal, params) do
    updated = apply_preview_changes(proposal, params)

    updated =
      if Map.has_key?(params, "title"),
        do: Map.put(updated, :title, params["title"]),
        else: updated

    tag_attrs = meal_tag_overrides(params)
    components = if params["include_components"] == "true", do: proposal.components, else: []

    updated
    |> Map.merge(tag_attrs)
    |> Map.put(:components, components)
  end

  defp meal_tag_overrides(params) do
    for field <- [:meal_breakfast, :meal_lunch, :meal_dinner, :meal_snacks],
        Map.has_key?(params, Atom.to_string(field)),
        into: %{} do
      {field, params[Atom.to_string(field)] == "true"}
    end
  end

  defp selected_indices(event_params, params, socket) do
    count = length(socket.assigns.proposals)

    case selection_param(event_params, params) do
      :none -> socket_selected_indices(socket, count)
      raw -> selected_result(parse_selected_indices(raw, count))
    end
  end

  defp selection_param(event_params, params) do
    candidates = [
      {event_params, "selected"},
      {event_params, "selected[]"},
      {params, "selected"},
      {params, "selected[]"}
    ]

    case Enum.find(candidates, fn {map, key} -> Map.has_key?(map, key) end) do
      nil -> :none
      {map, key} -> Map.get(map, key)
    end
  end

  defp socket_selected_indices(socket, count) do
    selected = socket.assigns.selected
    indices = if selected == [], do: [socket.assigns.active_index], else: selected
    indices = Enum.filter(indices, &valid_index?(&1, count))
    selected_result(indices)
  end

  defp selected_result([]), do: {:error, :none}
  defp selected_result(indices), do: {:ok, indices}

  defp parse_selected_indices(raw, count) do
    raw
    |> parse_selection_values()
    |> Enum.filter(&valid_index?(&1, count))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp parse_selection_values(nil), do: []

  defp parse_selection_values(map) when is_map(map) do
    Enum.flat_map(map, fn {key, value} ->
      if value in ["true", "on", "1", true, 1], do: [parse_index(key)], else: []
    end)
  end

  defp parse_selection_values(list) when is_list(list) do
    Enum.flat_map(list, &parse_selection_values/1)
  end

  defp parse_selection_values(value) when is_binary(value) or is_integer(value) do
    [parse_index(value)]
  end

  defp parse_selection_values(_value), do: []

  defp valid_index?(index, count), do: is_integer(index) and index >= 0 and index < count

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={:recipes}>
      <.page_header>
        Import a recipe
        <:subtitle>
          Import from a URL or a cookbook photo. You review every ingredient and
          time before anything is written.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/recipes"} class="btn btn-ghost btn-sm">Back to recipes</.link>
        </:actions>
      </.page_header>

      <div class="mx-auto mt-6 max-w-4xl space-y-4">
        <.section_card title="Cookbook photos" id="photo">
          <form
            id="photo-import"
            phx-submit="photo_preview"
            phx-change="validate_photo"
            class="space-y-3"
          >
            <label class="block w-full">
              <span class="sr-only">Cookbook photo files</span>
              <.live_file_input
                upload={@uploads.photo}
                class="file-input file-input-bordered w-full"
              />
            </label>
            <p class="text-xs muted">
              JPEG, PNG or WebP, up to {PhotoImport.max_images()} photos for one recipe. On a
              phone, choose the camera or your photo library; on a computer, select one or more
              files. Photos are read by the configured vision model and are not stored.
              Everything still goes through the review below.
            </p>
            <ul :if={@uploads.photo.entries != []} class="space-y-0.5 text-sm">
              <li :for={entry <- @uploads.photo.entries}>
                {entry.client_name} · {entry.client_size} bytes
              </li>
            </ul>
            <p :for={error <- upload_errors(@uploads.photo)} class="text-sm text-error">
              {upload_error_message(error)}
            </p>
            <button
              type="submit"
              class="btn btn-primary"
              disabled={@uploads.photo.entries == []}
              phx-disable-with="Reading…"
            >
              {if length(@uploads.photo.entries) > 1, do: "Read photos", else: "Read photo"}
            </button>
            <p :if={@photo_error} class="text-sm text-error" role="alert">{@photo_error}</p>
          </form>
        </.section_card>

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

        <section
          :if={length(@proposals) > 1}
          id="import-chooser"
          class="space-y-4"
          aria-labelledby="import-chooser-heading"
        >
          <.section_card title={"#{length(@proposals)} recipes found"} id="import-chooser-card">
            <p class="text-sm muted">
              Select the recipes to import. Each becomes a separate recipe; review the
              active recipe below before saving.
            </p>
            <div class="mt-3 space-y-3">
              <article
                :for={{candidate, index} <- Enum.with_index(@proposals)}
                id={"import-candidate-#{index}"}
                data-proposal-index={index}
                class="index-card-flat p-3"
              >
                <div class="flex flex-wrap items-start justify-between gap-3">
                  <label class="flex min-w-0 items-center gap-2">
                    <input
                      type="checkbox"
                      name={"selected[#{index}]"}
                      value="true"
                      checked={index in @selected}
                      phx-click="toggle_selection"
                      phx-value-index={index}
                      class="checkbox checkbox-sm"
                      aria-label={"Select #{candidate.title}"}
                    />
                    <span class="font-semibold">{candidate.title}</span>
                  </label>
                  <button
                    type="button"
                    class={[
                      "btn btn-xs",
                      if(index == @active_index, do: "btn-primary", else: "btn-outline")
                    ]}
                    phx-click="review_proposal"
                    phx-value-index={index}
                  >
                    Review
                  </button>
                </div>
                <div class="mt-2 flex flex-wrap items-center gap-2">
                  <img
                    :if={candidate.image_url}
                    src={candidate.image_url}
                    alt=""
                    class="size-12 rounded object-cover"
                  />
                  <.badge tone={:muted}>{length(candidate.ingredients)} ingredients</.badge>
                  <.badge :if={candidate.components != []} tone={:info}>
                    {length(candidate.components)} component(s) proposed
                  </.badge>
                  <.badge :if={candidate.warnings != []} tone={:warning}>
                    {length(candidate.warnings)} warning(s)
                  </.badge>
                </div>
                <p
                  :for={warning <- Enum.take(candidate.warnings, 2)}
                  class="mt-1 flex items-start gap-1.5 text-xs text-warning"
                >
                  <.icon name="hero-exclamation-triangle" class="mt-0.5 size-3.5 shrink-0" />
                  <span>{warning}</span>
                </p>
              </article>
            </div>
          </.section_card>
        </section>

        <section :if={@proposal} class="space-y-4" aria-labelledby="import-review-heading">
          <.section_card title="Review before saving" id="import-review">
            <div class="mb-3 flex flex-wrap items-center gap-2">
              <.badge tone={:muted}>{length(@proposal.ingredients)} ingredients</.badge>
              <.badge :if={@proposal.components != []} tone={:info}>
                {length(@proposal.components)} component(s) proposed
              </.badge>
            </div>

            <div class="mb-3 flex flex-wrap gap-2">
              <.source_badge label="title" source={@proposal.field_sources.title} />
              <.source_badge label="ingredients" source={@proposal.field_sources.ingredients} />
              <.source_badge label="instructions" source={@proposal.field_sources.instructions} />
              <.source_badge label="prep" source={@proposal.field_sources.prep_minutes} />
              <.source_badge label="cook" source={@proposal.field_sources.cook_minutes} />
            </div>

            <p
              :for={warning <- @proposal.warnings}
              class="flex items-start gap-2 text-sm text-warning"
            >
              <.icon name="hero-exclamation-triangle" class="mt-0.5 size-4 shrink-0" />
              <span>{warning}</span>
            </p>
            <p :for={message <- @form_errors} class="text-sm text-error">{message}</p>

            <form
              id="import-commit"
              phx-submit="commit"
              phx-change="preview_changed"
              class="mt-3 space-y-5"
            >
              <input
                :for={index <- @selected}
                type="hidden"
                name="selected[]"
                value={index}
              />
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
                <.field for="import-notes" label="Description">
                  <.markdown_textarea
                    id="import-notes"
                    name="import[notes]"
                    value={@proposal.notes}
                    rows={3}
                  />
                </.field>
                <div class="grid gap-3 sm:grid-cols-2">
                  <.field for="import-role" label="Culinary role">
                    <select
                      id="import-role"
                      name="import[role]"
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
                  <.field for="import-main-protein" label="Main protein">
                    <input
                      id="import-main-protein"
                      type="text"
                      name="import[main_protein]"
                      value={Map.get(@proposal, :main_protein)}
                      placeholder="chicken, tofu, legumes…"
                      class="input input-bordered w-full"
                    />
                  </.field>
                  <.field for="import-skill" label="Skill level (1 easiest – 5 hardest)">
                    <select
                      id="import-skill"
                      name="import[skill_level]"
                      class="select select-bordered w-full"
                    >
                      <option value="" selected={is_nil(Map.get(@proposal, :skill_level))}>
                        Unknown
                      </option>
                      <option
                        :for={level <- 1..5}
                        value={level}
                        selected={Map.get(@proposal, :skill_level) == level}
                      >
                        {level}
                      </option>
                    </select>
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
                  <.field for="import-prep" label="Prep minutes (hands-on)">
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
                <p :if={@proposal.passive_note} class="text-sm muted">
                  Inactive time: {@proposal.passive_note}
                </p>
              </fieldset>

              <fieldset class="space-y-1 border-t border-base-200 pt-4">
                <legend class="eyebrow mb-2">Meal tags</legend>
                <div class="grid gap-1 sm:grid-cols-2">
                  <.checkbox_field
                    :for={{field, label} <- import_tag_options()}
                    id={"import-#{field}"}
                    name={"import[#{field}]"}
                    label={label}
                    checked={
                      Map.get(@proposal, field) ||
                        Map.get(Recipe.default_meal_tags(@proposal.role), field, false)
                    }
                  />
                </div>
              </fieldset>

              <fieldset class="space-y-3 border-t border-base-200 pt-4">
                <legend class="eyebrow mb-2">Ingredients and steps</legend>
                <p class="text-sm muted">
                  Each section keeps its ingredients and steps together. Edit a section title
                  once to rename both sides; raw ingredient lines stay visible for auditing.
                </p>
                <div
                  id="ingredient-rows"
                  class="space-y-4"
                  phx-hook="IngredientReorder"
                  data-reorder-scope
                >
                  <section
                    :for={{section, section_index} <- Enum.with_index(review_sections(@proposal))}
                    id={"import-section-#{section_index}"}
                    class="index-card-flat space-y-3 p-3 sm:p-4"
                  >
                    <.field for={"import-section-#{section_index}-title"} label="Section title">
                      <input
                        id={"import-section-#{section_index}-title"}
                        type="text"
                        name={"import[sections][#{section_index}][title]"}
                        value={section.title}
                        placeholder="Section title (optional)"
                        class="input input-bordered w-full font-semibold"
                      />
                    </.field>

                    <div class="space-y-2 border-t border-base-200 pt-3">
                      <h3 class="text-base font-semibold">
                        Ingredients
                        <span class="ml-1 text-xs font-normal muted">
                          {length(section.ingredients)} {if length(section.ingredients) == 1,
                            do: "line",
                            else: "lines"}
                        </span>
                      </h3>
                      <div :if={section.ingredients != []} class="overflow-x-auto">
                        <table class="table table-sm">
                          <thead>
                            <tr>
                              <th scope="col">Reorder</th>
                              <th scope="col">Quantity</th>
                              <th scope="col">Measure</th>
                              <th scope="col">Ingredient</th>
                              <th scope="col">Notes</th>
                              <th scope="col">Match</th>
                            </tr>
                          </thead>
                          <tbody>
                            <tr
                              :for={row <- section.ingredients}
                              data-ingredient-row
                              data-ingredient-index={row.index}
                              draggable="true"
                            >
                              <td class="w-20">
                                <div class="flex items-center gap-0.5">
                                  <span
                                    class="drag-handle-hit"
                                    draggable="true"
                                    data-drag-handle
                                    role="button"
                                    tabindex="0"
                                    aria-label={"Drag ingredient #{row.index + 1} to reorder"}
                                    title="Drag to reorder"
                                  ></span>
                                  <button
                                    type="button"
                                    class="btn btn-ghost btn-xs text-error"
                                    phx-click="remove_ingredient"
                                    phx-value-index={row.index}
                                    aria-label={"Remove ingredient #{row.index + 1}"}
                                    title="Remove"
                                  >
                                    <.icon name="hero-trash" class="size-3.5" />
                                  </button>
                                </div>
                              </td>
                              <td class="min-w-20">
                                <input
                                  type="hidden"
                                  name={"import[ingredients][#{row.index}][section_index]"}
                                  value={section_index}
                                />
                                <input
                                  type="hidden"
                                  name={"import[ingredients][#{row.index}][group_name]"}
                                  value={section.title}
                                />
                                <input
                                  type="text"
                                  name={"import[ingredients][#{row.index}][quantity]"}
                                  value={decimal(row.quantity)}
                                  placeholder="-"
                                  class="input input-bordered input-xs w-full"
                                  aria-label={"Quantity #{row.index + 1}"}
                                />
                              </td>
                              <td class="min-w-20">
                                <input
                                  type="text"
                                  name={"import[ingredients][#{row.index}][unit]"}
                                  value={row.unit}
                                  placeholder="each"
                                  class="input input-bordered input-xs w-full"
                                  aria-label={"Measure #{row.index + 1}"}
                                />
                              </td>
                              <td class="min-w-36">
                                <input
                                  type="text"
                                  name={"import[ingredients][#{row.index}][name]"}
                                  value={row.name}
                                  class="input input-bordered input-xs w-full"
                                  aria-label={"Ingredient #{row.index + 1}"}
                                />
                              </td>
                              <td class="min-w-36">
                                <input
                                  type="text"
                                  name={"import[ingredients][#{row.index}][notes]"}
                                  value={row.notes}
                                  placeholder="-"
                                  class="input input-bordered input-xs w-full"
                                  aria-label={"Notes #{row.index + 1}"}
                                />
                              </td>
                              <td class="min-w-48">
                                <select
                                  name={"import[ingredients][#{row.index}][match_id]"}
                                  class="select select-bordered select-xs w-full"
                                  aria-label={"Ingredient match #{row.index + 1}"}
                                >
                                  <option value="new" selected={is_nil(match_id(row))}>
                                    Create new ingredient
                                  </option>
                                  <option
                                    :for={candidate <- match_candidates(row)}
                                    value={candidate.ingredient_id}
                                    selected={match_id(row) == candidate.ingredient_id}
                                  >
                                    {candidate.name} · {percent(candidate.score)}
                                  </option>
                                </select>
                                <p class="mt-1 text-xs muted">{match_hint(row)}</p>
                              </td>
                              <td class="hidden">
                                <input
                                  type="hidden"
                                  name={"import[ingredients][#{row.index}][raw]"}
                                  value={row.raw}
                                />
                                <input
                                  type="hidden"
                                  name={"import[ingredients][#{row.index}][original_name]"}
                                  value={row.name}
                                />
                                <input
                                  type="hidden"
                                  name={"import[ingredients][#{row.index}][original_quantity]"}
                                  value={decimal(row.quantity)}
                                />
                                <input
                                  type="hidden"
                                  name={"import[ingredients][#{row.index}][original_unit]"}
                                  value={row.unit}
                                />
                                <input
                                  type="hidden"
                                  name={"import[ingredients][#{row.index}][original_notes]"}
                                  value={row.notes}
                                />
                                <input
                                  type="hidden"
                                  name={"import[ingredients][#{row.index}][amount_dimension]"}
                                  value={row.amount_dimension}
                                />
                                <input
                                  type="hidden"
                                  name={"import[ingredients][#{row.index}][measurement_kind]"}
                                  value={row.measurement_kind}
                                />
                                <input
                                  type="hidden"
                                  name={"import[ingredients][#{row.index}][measurement_components]"}
                                  value={Jason.encode!(row.measurement_components || [])}
                                />
                                <input
                                  type="hidden"
                                  name={"import[ingredients][#{row.index}][grams]"}
                                  value={decimal(row.grams)}
                                />
                                <input
                                  type="hidden"
                                  name={"import[ingredients][#{row.index}][conversion_source]"}
                                  value={row.conversion_source}
                                />
                                <input
                                  type="hidden"
                                  name={"import[ingredients][#{row.index}][match_confidence]"}
                                  value={match_confidence(row)}
                                />
                                <input
                                  type="hidden"
                                  name={"import[ingredients][#{row.index}][match_reason]"}
                                  value={match_reason(row)}
                                />
                              </td>
                            </tr>
                            <tr :for={row <- section.ingredients}>
                              <td colspan="7" class="pt-0 text-xs muted">
                                <span class="font-mono">raw:</span> {row.raw}
                                <span :if={row.warnings != []}>
                                  · {Enum.join(row.warnings, "; ")}
                                </span>
                                <span :if={row.amount_dimension == :volume and is_nil(row.grams)}>
                                  · weight unknown (no density or per-unit conversion)
                                </span>
                              </td>
                            </tr>
                          </tbody>
                        </table>
                      </div>
                      <p :if={section.ingredients == []} class="text-xs muted">
                        No ingredients in this section.
                      </p>
                    </div>

                    <div class="space-y-2 border-t border-base-200 pt-3">
                      <h3 class="text-base font-semibold">Steps</h3>
                      <.field
                        for={"import-section-#{section_index}-instructions"}
                        label="Steps"
                      >
                        <.markdown_textarea
                          id={"import-section-#{section_index}-instructions"}
                          name={"import[sections][#{section_index}][instructions]"}
                          value={section.instructions}
                          rows={5}
                          placeholder="No steps in this section."
                          tools={[
                            :bold,
                            :italic,
                            :heading,
                            :bullet_list,
                            :ordered_list,
                            :link,
                            :quote
                          ]}
                        />
                      </.field>
                    </div>
                  </section>
                </div>
                <textarea
                  class="hidden"
                  name="import[instructions]"
                  aria-hidden="true"
                >{@proposal.instructions}</textarea>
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

              <div class="form-actions">
                <button type="submit" class="btn btn-primary" phx-disable-with="Saving…">
                  {if length(@proposals) > 1, do: "Import selected", else: "Import recipe"}
                </button>
              </div>
            </form>
          </.section_card>
        </section>
      </div>
    </Layouts.app>
    """
  end

  attr :label, :string, required: true
  attr :source, :atom, required: true

  defp source_badge(assigns) do
    ~H"""
    <.badge tone={source_tone(@source)}>{@label}: {source_label(@source)}</.badge>
    """
  end

  defp source_tone(:json_ld), do: :success
  defp source_tone(:html), do: :info
  defp source_tone(:photo), do: :info
  defp source_tone(_source), do: :warning

  defp source_label(:json_ld), do: "JSON-LD"
  defp source_label(:html), do: "HTML fallback"
  defp source_label(:photo), do: "photo"
  defp source_label(_source), do: "missing"

  defp upload_error_message(:too_large), do: "That photo is too large. Use one under 10 MB."
  defp upload_error_message(:not_accepted), do: "Use a JPEG, PNG or WebP photo."
  defp upload_error_message(:too_many_files), do: "Choose one photo."
  defp upload_error_message(_error), do: "That photo could not be used."

  defp import_tag_options do
    [
      {:meal_breakfast, "Breakfast"},
      {:meal_lunch, "Lunch"},
      {:meal_dinner, "Dinner"},
      {:meal_snacks, "Snacks"}
    ]
  end

  defp apply_preview_changes(proposal, params) do
    section_titles = section_titles_by_index(params)

    notes =
      if Map.has_key?(params, "notes"), do: blank_to_nil(params["notes"]), else: proposal.notes

    role = preview_role(params["role"], proposal.role)
    meal = preview_meal_tags(params, proposal, role)

    updated =
      proposal
      |> Map.put(:title, blank_to_nil(params["title"]) || proposal.title)
      |> Map.put(:role, role)
      |> Map.put(:cuisine, preview_string(params, "cuisine", proposal.cuisine))
      |> Map.put(
        :main_protein,
        preview_string(params, "main_protein", Map.get(proposal, :main_protein))
      )
      |> Map.put(:skill_level, preview_skill(params, proposal))
      |> Map.put(:notes, notes)
      |> Map.put(:servings, integer(params["servings"]) || proposal.servings)
      |> Map.put(:prep_minutes, integer(params["prep_minutes"]))
      |> Map.put(:cook_minutes, integer(params["cook_minutes"]))
      |> Map.put(:active_minutes, integer(params["active_minutes"]))
      |> Map.put(:instructions, instructions_from_params(proposal, params))
      |> Map.put(
        :ingredients,
        merge_ingredient_rows(proposal.ingredients, params["ingredients"], section_titles)
      )
      |> Map.merge(meal)

    lock_preview_tags(updated)
  end

  defp preview_string(params, key, current) do
    if Map.has_key?(params, key), do: blank_to_nil(params[key]), else: current
  end

  defp preview_skill(params, proposal) do
    if Map.has_key?(params, "skill_level") do
      case integer(params["skill_level"]) do
        level when level in 1..5 -> level
        _ -> nil
      end
    else
      Map.get(proposal, :skill_level)
    end
  end

  defp preview_meal_tags(params, proposal, role) do
    for field <- [:meal_breakfast, :meal_lunch, :meal_dinner, :meal_snacks], into: %{} do
      key = Atom.to_string(field)

      value =
        if Map.has_key?(params, key) do
          params[key] == "true"
        else
          Map.get(proposal, field) || Map.get(Recipe.default_meal_tags(role), field, false)
        end

      {field, value}
    end
  end

  defp lock_preview_tags(proposal) do
    baseline = Map.get(proposal, :tag_baseline, %{})
    locked = Map.get(proposal, :manual_tags, [])

    fields = [
      {:cuisine, "cuisine"},
      {:main_protein, "main_protein"},
      {:skill_level, "skill_level"},
      {:role, "role"},
      {:meal_breakfast, "meal_breakfast"},
      {:meal_lunch, "meal_lunch"},
      {:meal_dinner, "meal_dinner"},
      {:meal_snacks, "meal_snacks"}
    ]

    changed =
      Enum.filter(fields, fn {field, _name} ->
        Map.has_key?(baseline, field) and
          to_string(Map.get(proposal, field)) != to_string(Map.get(baseline, field))
      end)
      |> Enum.map(&elem(&1, 1))

    Map.put(proposal, :manual_tags, Enum.uniq(locked ++ changed))
  end

  defp preview_role(nil, current), do: current
  defp preview_role("", current), do: current
  defp preview_role(role, _current), do: role_atom(role)

  defp review_sections(proposal) do
    indexed =
      proposal.ingredients
      |> Enum.with_index()
      |> Enum.map(fn {row, index} -> Map.put(row, :index, index) end)

    sections = Instructions.sections(proposal.instructions, indexed)
    sections = if sections == [], do: [%Instructions.Section{}], else: sections

    Enum.map(sections, fn section ->
      %{
        title: section.title || "",
        ingredients: section.ingredients,
        instructions: section_instructions_text(section)
      }
    end)
  end

  defp section_instructions_text(section) do
    numbered? = Instructions.numbering?(section)

    section.steps
    |> Enum.with_index(1)
    |> Enum.map_join("\n", fn {step, index} ->
      cond do
        numbered? and step.numbered -> "#{index}. #{step.text}"
        step.numbered -> step.text
        true -> "- #{step.text}"
      end
    end)
  end

  defp section_titles_by_index(params) do
    case params["sections"] do
      sections when is_map(sections) ->
        Map.new(sections, fn {key, value} -> {parse_index(key), section_title(value)} end)

      _other ->
        %{}
    end
  end

  defp section_title(section) when is_map(section), do: blank_to_nil(section["title"])
  defp section_title(_section), do: nil

  defp instructions_from_params(proposal, params) do
    legacy_text =
      if Map.has_key?(params, "instructions"),
        do: Instructions.normalize_text(params["instructions"]),
        else: nil

    current_text = Instructions.normalize_text(proposal.instructions)

    sections_text =
      if is_map(params["sections"]), do: instructions_from_sections(params["sections"]), else: nil

    cond do
      legacy_text != nil and legacy_text != current_text and legacy_text != sections_text ->
        legacy_text

      sections_text != nil ->
        sections_text

      legacy_text != nil ->
        legacy_text

      true ->
        proposal.instructions
    end
  end

  defp instructions_from_sections(sections) do
    sections
    |> Enum.sort_by(fn {key, _section} -> parse_index(key) || 0 end)
    |> Enum.map(fn {_key, section} -> section_instructions_block(section) end)
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
    |> blank_to_nil()
  end

  defp section_instructions_block(section) do
    title = section_title(section)
    body = section_body(section)

    cond do
      is_binary(title) and body != "" -> "#{title}:\n#{body}"
      body != "" -> body
      true -> nil
    end
  end

  defp section_body(section) when is_map(section),
    do: Instructions.normalize_text(section["instructions"]) || ""

  defp section_body(_section), do: ""

  defp merge_ingredient_rows(existing, nil, _section_titles), do: existing

  defp merge_ingredient_rows(existing, params, section_titles) do
    params
    |> ingredient_rows(section_titles)
    |> List.wrap()
    |> Enum.with_index()
    |> Enum.map(fn {row, index} -> carry_match(row, Enum.at(existing, index)) end)
  end

  defp carry_match(row, nil), do: Map.put_new(row, :warnings, [])

  defp carry_match(row, old) do
    old_match = Map.get(old, :match) || %{}
    candidates = Map.get(old_match, :candidates, [])
    status = row_match_status(row, candidates)

    match =
      Map.merge(row.match, %{
        candidates: candidates,
        status: status,
        conversions: Map.get(old_match, :conversions)
      })

    row
    |> Map.put(:match, match)
    |> Map.put(:warnings, Map.get(old, :warnings) || [])
  end

  defp row_match_status(%{create_new: true}, _candidates), do: :new

  defp row_match_status(%{match: %{selected_id: selected_id}}, candidates)
       when is_integer(selected_id) do
    case Enum.find(candidates, &(&1.ingredient_id == selected_id)) do
      %{score: score} ->
        if score >= Matcher.auto_threshold(), do: :auto, else: :suggested

      nil ->
        :suggested
    end
  end

  defp row_match_status(_row, _candidates), do: :new

  defp ingredient_rows(params, section_titles) when is_map(params) do
    params
    |> Enum.sort_by(fn {key, _value} ->
      case Integer.parse(to_string(key)) do
        {index, _} -> index
        :error -> 0
      end
    end)
    |> Enum.map(fn {_index, row} ->
      row |> ingredient_row() |> apply_section_title(section_titles)
    end)
    |> Enum.reject(&(&1.name == "" and &1.raw == ""))
  end

  defp ingredient_rows(_params, _section_titles), do: nil

  defp apply_section_title(row, section_titles) do
    section_index = Map.get(row, :section_index)
    row = Map.delete(row, :section_index)

    if is_integer(section_index) and Map.has_key?(section_titles, section_index) do
      Map.put(row, :group_name, Map.get(section_titles, section_index))
    else
      row
    end
  end

  defp ingredient_row(params) do
    original_name = text(params["original_name"])
    name = text(params["name"])
    changed_core = core_changed?(params, name, original_name)

    unit = nil_if_blank(params["unit"])
    quantity = quantity(params["quantity"])
    notes = nil_if_blank(params["notes"])

    {selected_id, create_new, confidence, reason} =
      match_from_params(params, name, original_name, changed_core)

    %{
      raw: ingredient_raw(params, changed_core, name, quantity, unit, notes),
      name: name,
      notes: notes,
      group_name: nil_if_blank(params["group_name"]),
      section_index: parse_index(params["section_index"]),
      quantity: quantity,
      unit: unit,
      amount_dimension: row_dimension(params, changed_core, unit, quantity),
      measurement_components: row_components(params, changed_core, quantity, unit),
      measurement_kind: row_kind(params, changed_core),
      grams: row_grams(params, changed_core),
      conversion_source: row_conversion_source(params, changed_core),
      match: %{
        selected_id: selected_id,
        confidence: confidence,
        reason: reason
      },
      create_new: create_new
    }
  end

  defp core_changed?(params, name, original_name) do
    name != original_name or
      text(params["quantity"]) != text(params["original_quantity"]) or
      text(params["unit"]) != text(params["original_unit"])
  end

  defp ingredient_raw(params, changed_core, name, quantity, unit, notes) do
    notes_changed = (notes || "") != text(params["original_notes"])

    if changed_core or notes_changed do
      rebuild_raw(name, quantity, unit, notes)
    else
      text(params["raw"])
    end
  end

  defp row_dimension(_params, true, unit, quantity), do: infer_dimension(unit, quantity)
  defp row_dimension(params, false, _unit, _quantity), do: atom(params["amount_dimension"])

  defp row_components(_params, true, quantity, unit), do: primary_components(quantity, unit)

  defp row_components(params, false, _quantity, _unit),
    do: decode_components(params["measurement_components"])

  defp row_kind(_params, true), do: :unknown

  defp row_kind(params, false), do: atom(params["measurement_kind"]) || :unknown

  defp row_grams(_params, true), do: nil
  defp row_grams(params, false), do: decimal_or_nil(params["grams"])

  defp row_conversion_source(_params, true), do: :none
  defp row_conversion_source(params, false), do: atom(params["conversion_source"])

  defp rebuild_raw(name, quantity, unit, notes) do
    amount =
      [decimal(quantity), if(unit in [nil, "each"], do: nil, else: unit)]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(" ")

    line =
      [amount, name]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(" ")

    case notes do
      nil -> line
      note -> if(line == "", do: note, else: "#{line} (#{note})")
    end
  end

  defp match_from_params(params, name, _original_name, changed_core) do
    if changed_core or name == "" do
      {nil, false, nil, nil}
    else
      match_choice(text(params["match_id"]), params)
    end
  end

  defp match_choice(choice, _params) when choice in ["new", ""],
    do: {nil, true, nil, :created}

  defp match_choice(choice, params) do
    case Integer.parse(choice) do
      {selected_id, _} ->
        {selected_id, false, float(params["match_confidence"]), atom(params["match_reason"])}

      :error ->
        {nil, true, nil, :created}
    end
  end

  defp primary_components(nil, _unit), do: []

  defp primary_components(quantity, unit) do
    [%{"value" => Decimal.to_string(quantity), "unit" => unit, "role" => "primary"}]
  end

  defp decode_components(nil), do: []
  defp decode_components(""), do: []

  defp decode_components(text) do
    case Jason.decode(text) do
      {:ok, list} when is_list(list) -> list
      _ -> []
    end
  end

  defp infer_dimension(nil, _quantity), do: nil

  defp infer_dimension(unit, quantity) do
    case Measurement.dimension(unit) do
      nil -> if(quantity, do: :count, else: nil)
      dimension -> dimension
    end
  end

  defp quantity(nil), do: nil
  defp quantity(""), do: nil
  defp quantity(value), do: decimal_or_nil(value)

  defp decimal_or_nil(nil), do: nil
  defp decimal_or_nil(""), do: nil

  defp decimal_or_nil(value) do
    case Measurement.number(to_string(value)) do
      {:ok, decimal} -> decimal
      :error -> nil
    end
  end

  defp decimal(nil), do: ""
  defp decimal(%Decimal{} = value), do: Decimal.to_string(value)

  defp integer(nil), do: nil
  defp integer(""), do: nil

  defp integer(value) do
    case Integer.parse(to_string(value)) do
      {number, ""} -> number
      _ -> nil
    end
  end

  defp float(nil), do: nil
  defp float(""), do: nil

  defp float(value) do
    case Float.parse(to_string(value)) do
      {number, _} -> number
      :error -> nil
    end
  end

  defp atom(nil), do: nil
  defp atom(""), do: nil

  defp atom(value) when is_binary(value) do
    String.to_existing_atom(value)
  rescue
    ArgumentError -> nil
  end

  defp atom(_value), do: nil

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp nil_if_blank(value), do: blank_to_nil(value)

  defp text(nil), do: ""
  defp text(value), do: value |> to_string() |> String.trim()

  defp role_atom(role) when is_binary(role) do
    Enum.find(Recipe.roles(), &(Atom.to_string(&1) == role)) || :entree
  end

  defp role_atom(_), do: :entree

  defp label(atom), do: atom |> Atom.to_string() |> String.replace("_", " ")

  defp match_id(%{match: %{selected_id: id}}) when is_integer(id), do: id
  defp match_id(_row), do: nil

  defp match_candidates(%{match: %{candidates: candidates}}) when is_list(candidates),
    do: candidates

  defp match_candidates(_row), do: []

  defp match_confidence(%{match: %{confidence: confidence}}), do: confidence
  defp match_confidence(_row), do: nil

  defp match_reason(%{match: %{reason: reason}}), do: reason
  defp match_reason(_row), do: nil

  defp match_hint(%{match: %{status: :auto, confidence: confidence}}) do
    "auto-linked at #{percent(confidence)}"
  end

  defp match_hint(%{match: %{status: :suggested, confidence: confidence}}) do
    "suggested (#{percent(confidence)}); confirm or create new"
  end

  defp match_hint(_row), do: "no close match; a new generic ingredient will be created"

  defp percent(nil), do: "-"
  defp percent(score) when is_number(score), do: "#{round(score * 100)}%"
  defp percent(_score), do: "-"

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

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
  alias Mise.Recipes
  alias Mise.Recipes.{Importer, Measurement, PhotoImport, Recipe}

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Import recipe")
     |> assign(:url, "")
     |> assign(:proposal, nil)
     |> assign(:error, nil)
     |> assign(:photo_error, nil)
     |> assign(:form_errors, [])
     |> assign(:include_components, false)
     |> allow_upload(:photo,
       accept: ~w(.jpg .jpeg .png .webp),
       max_entries: 1,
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

  def handle_event("commit", %{"import" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> commit(socket, user, params)
      {:error, _reason} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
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
        {:noreply, assign(socket, :proposal, apply_preview_changes(proposal, params))}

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

  defp update_ingredient_rows(socket, update) do
    case {MiseWeb.LiveAuth.authorize(socket), socket.assigns.proposal} do
      {{:ok, _user}, %{ingredients: rows} = proposal} ->
        {:noreply, assign(socket, :proposal, %{proposal | ingredients: update.(rows)})}

      {{:ok, _user}, _proposal} ->
        {:noreply, socket}

      {{:error, _reason}, _proposal} ->
        {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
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

  defp photo_preview(socket, user) do
    results =
      consume_uploaded_entries(socket, :photo, fn %{path: path}, entry ->
        {:ok,
         PhotoImport.propose(File.read!(path), entry.client_type,
           show_nutrition: user.show_nutrition
         )}
      end)

    case results do
      [{:ok, attrs}] ->
        proposal = Importer.from_text(attrs)

        {:noreply,
         socket
         |> assign(:url, "")
         |> assign(:proposal, proposal)
         |> assign(:error, nil)
         |> assign(:photo_error, nil)
         |> assign(:form_errors, [])
         |> assign(:include_components, false)}

      [{:error, reason}] ->
        {:noreply, assign(socket, :photo_error, photo_error(reason))}

      [] ->
        {:noreply, assign(socket, :photo_error, "Choose a photo first.")}
    end
  end

  defp photo_error(:vision_unavailable) do
    "Photo reading needs a vision model. Set LLM_API_KEY or LLM_VISION_API_KEY, or enter the recipe manually."
  end

  defp photo_error(:unsupported_image_type), do: "Use a JPEG, PNG or WebP photo."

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
          Import from a URL or a cookbook photo. You review every ingredient and
          time before anything is written.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/recipes"} class="btn btn-ghost btn-sm">Back to recipes</.link>
        </:actions>
      </.page_header>

      <div class="mx-auto mt-6 max-w-4xl space-y-4">
        <.section_card title="Cookbook photo" id="photo">
          <form
            id="photo-import"
            phx-submit="photo_preview"
            phx-change="validate_photo"
            class="space-y-3"
          >
            <.live_file_input upload={@uploads.photo} class="file-input file-input-bordered w-full" />
            <p class="text-xs muted">
              JPEG, PNG or WebP. The photo is read by the configured vision model and is
              not stored. Everything still goes through the review below.
            </p>
            <p :for={entry <- @uploads.photo.entries} class="text-sm">
              {entry.client_name} · {entry.client_size} bytes
            </p>
            <p :for={error <- upload_errors(@uploads.photo)} class="text-sm text-error">
              {upload_error_message(error)}
            </p>
            <button
              type="submit"
              class="btn btn-primary"
              disabled={@uploads.photo.entries == []}
              phx-disable-with="Reading…"
            >
              Read photo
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
                    checked={Map.get(Recipe.default_meal_tags(@proposal.role), field, false)}
                  />
                </div>
              </fieldset>

              <fieldset class="space-y-3 border-t border-base-200 pt-4">
                <legend class="eyebrow mb-2">Ingredients</legend>
                <p class="text-sm muted">
                  Raw lines stay visible. Edit quantity, measure, name, or notes
                  without re-importing; the match column learns an alias on save.
                </p>
                <div id="ingredient-rows" class="overflow-x-auto" phx-hook="IngredientReorder">
                  <table class="table table-sm">
                    <thead>
                      <tr>
                        <th scope="col">Reorder</th>
                        <th scope="col">Group</th>
                        <th scope="col">Quantity</th>
                        <th scope="col">Measure</th>
                        <th scope="col">Ingredient</th>
                        <th scope="col">Notes</th>
                        <th scope="col">Match</th>
                      </tr>
                    </thead>
                    <tbody>
                      <tr
                        :for={{row, index} <- Enum.with_index(@proposal.ingredients)}
                        data-ingredient-row
                        data-ingredient-index={index}
                      >
                        <td class="w-20">
                          <div class="flex items-center gap-0.5">
                            <button
                              type="button"
                              class="btn btn-ghost btn-xs cursor-grab active:cursor-grabbing"
                              draggable="true"
                              data-drag-handle
                              aria-label={"Drag ingredient #{index + 1} to reorder"}
                              title="Drag to reorder"
                            >
                              <.icon name="hero-bars-3" class="size-4" />
                            </button>
                            <button
                              type="button"
                              class="btn btn-ghost btn-xs text-error"
                              phx-click="remove_ingredient"
                              phx-value-index={index}
                              aria-label={"Remove ingredient #{index + 1}"}
                              title="Remove"
                            >
                              <.icon name="hero-trash" class="size-3.5" />
                            </button>
                          </div>
                        </td>
                        <td class="min-w-24">
                          <input
                            type="text"
                            name={"import[ingredients][#{index}][group_name]"}
                            value={row.group_name}
                            placeholder="—"
                            class="input input-bordered input-xs w-full"
                            aria-label={"Ingredient group #{index + 1}"}
                          />
                        </td>
                        <td class="min-w-20">
                          <input
                            type="text"
                            name={"import[ingredients][#{index}][quantity]"}
                            value={decimal(row.quantity)}
                            placeholder="—"
                            class="input input-bordered input-xs w-full"
                            aria-label={"Quantity #{index + 1}"}
                          />
                        </td>
                        <td class="min-w-20">
                          <input
                            type="text"
                            name={"import[ingredients][#{index}][unit]"}
                            value={row.unit}
                            placeholder="each"
                            class="input input-bordered input-xs w-full"
                            aria-label={"Measure #{index + 1}"}
                          />
                        </td>
                        <td class="min-w-36">
                          <input
                            type="text"
                            name={"import[ingredients][#{index}][name]"}
                            value={row.name}
                            class="input input-bordered input-xs w-full"
                            aria-label={"Ingredient #{index + 1}"}
                          />
                        </td>
                        <td class="min-w-36">
                          <input
                            type="text"
                            name={"import[ingredients][#{index}][notes]"}
                            value={row.notes}
                            placeholder="—"
                            class="input input-bordered input-xs w-full"
                            aria-label={"Notes #{index + 1}"}
                          />
                        </td>
                        <td class="min-w-48">
                          <select
                            name={"import[ingredients][#{index}][match_id]"}
                            class="select select-bordered select-xs w-full"
                            aria-label={"Ingredient match #{index + 1}"}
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
                            name={"import[ingredients][#{index}][raw]"}
                            value={row.raw}
                          />
                          <input
                            type="hidden"
                            name={"import[ingredients][#{index}][original_name]"}
                            value={row.name}
                          />
                          <input
                            type="hidden"
                            name={"import[ingredients][#{index}][original_quantity]"}
                            value={decimal(row.quantity)}
                          />
                          <input
                            type="hidden"
                            name={"import[ingredients][#{index}][original_unit]"}
                            value={row.unit}
                          />
                          <input
                            type="hidden"
                            name={"import[ingredients][#{index}][amount_dimension]"}
                            value={row.amount_dimension}
                          />
                          <input
                            type="hidden"
                            name={"import[ingredients][#{index}][measurement_kind]"}
                            value={row.measurement_kind}
                          />
                          <input
                            type="hidden"
                            name={"import[ingredients][#{index}][measurement_components]"}
                            value={Jason.encode!(row.measurement_components || [])}
                          />
                          <input
                            type="hidden"
                            name={"import[ingredients][#{index}][grams]"}
                            value={decimal(row.grams)}
                          />
                          <input
                            type="hidden"
                            name={"import[ingredients][#{index}][conversion_source]"}
                            value={row.conversion_source}
                          />
                          <input
                            type="hidden"
                            name={"import[ingredients][#{index}][match_confidence]"}
                            value={match_confidence(row)}
                          />
                          <input
                            type="hidden"
                            name={"import[ingredients][#{index}][match_reason]"}
                            value={match_reason(row)}
                          />
                        </td>
                      </tr>
                      <tr :for={{row, index} <- Enum.with_index(@proposal.ingredients)}>
                        <td colspan="8" class="pt-0 text-xs muted">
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
              </fieldset>

              <fieldset class="space-y-3 border-t border-base-200 pt-4">
                <legend class="eyebrow mb-2">Instructions</legend>
                <.field for="import-instructions" label="Method">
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

  defp overrides(params) do
    tag_fields = [:meal_breakfast, :meal_lunch, :meal_dinner, :meal_snacks]

    tag_attrs =
      for field <- tag_fields,
          Map.has_key?(params, Atom.to_string(field)),
          into: %{} do
        {field, params[Atom.to_string(field)] == "true"}
      end

    base = %{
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

    base =
      case ingredient_rows(params["ingredients"]) do
        nil -> base
        rows -> Map.put(base, :ingredients, rows)
      end

    Map.merge(base, tag_attrs)
  end

  defp apply_preview_changes(proposal, params) do
    proposal
    |> Map.put(:title, blank_to_nil(params["title"]) || proposal.title)
    |> Map.put(:role, preview_role(params["role"], proposal.role))
    |> Map.put(:cuisine, blank_to_nil(params["cuisine"]))
    |> Map.put(:servings, integer(params["servings"]) || proposal.servings)
    |> Map.put(:prep_minutes, integer(params["prep_minutes"]))
    |> Map.put(:cook_minutes, integer(params["cook_minutes"]))
    |> Map.put(:active_minutes, integer(params["active_minutes"]))
    |> Map.put(:instructions, blank_to_nil(params["instructions"]))
    |> Map.put(:ingredients, merge_ingredient_rows(proposal.ingredients, params["ingredients"]))
  end

  defp preview_role(nil, current), do: current
  defp preview_role("", current), do: current
  defp preview_role(role, _current), do: role_atom(role)

  defp merge_ingredient_rows(existing, nil), do: existing

  defp merge_ingredient_rows(existing, params) do
    params
    |> ingredient_rows()
    |> List.wrap()
    |> Enum.with_index()
    |> Enum.map(fn {row, index} -> carry_match(row, Enum.at(existing, index)) end)
  end

  defp carry_match(row, nil), do: row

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

    %{row | match: match, warnings: Map.get(old, :warnings) || []}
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

  defp ingredient_rows(nil), do: nil

  defp ingredient_rows(params) when is_map(params) do
    params
    |> Enum.sort_by(fn {key, _value} ->
      case Integer.parse(to_string(key)) do
        {index, _} -> index
        :error -> 0
      end
    end)
    |> Enum.map(fn {_index, row} -> ingredient_row(row) end)
    |> Enum.reject(&(&1.name == "" and &1.raw == ""))
  end

  defp ingredient_rows(_params), do: nil

  defp ingredient_row(params) do
    original_name = text(params["original_name"])
    name = text(params["name"])

    changed_core =
      name != original_name or
        text(params["quantity"]) != text(params["original_quantity"]) or
        text(params["unit"]) != text(params["original_unit"])

    unit = nil_if_blank(params["unit"])
    quantity = quantity(params["quantity"])

    dimension =
      if changed_core, do: infer_dimension(unit, quantity), else: atom(params["amount_dimension"])

    grams = if changed_core, do: nil, else: decimal_or_nil(params["grams"])

    components =
      if changed_core do
        primary_components(quantity, unit)
      else
        decode_components(params["measurement_components"])
      end

    kind = if changed_core, do: :unknown, else: atom(params["measurement_kind"]) || :unknown

    {selected_id, create_new, confidence, reason} =
      match_from_params(params, name, original_name, changed_core)

    %{
      raw: text(params["raw"]),
      name: name,
      notes: nil_if_blank(params["notes"]),
      group_name: nil_if_blank(params["group_name"]),
      quantity: quantity,
      unit: unit,
      amount_dimension: dimension,
      measurement_components: components,
      measurement_kind: kind,
      grams: grams,
      conversion_source: if(changed_core, do: :none, else: atom(params["conversion_source"])),
      match: %{
        selected_id: selected_id,
        confidence: confidence,
        reason: reason
      },
      create_new: create_new
    }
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

  defp split_lines(nil), do: []

  defp split_lines(text) do
    text |> String.split("\n", trim: true) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
  end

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

  defp percent(nil), do: "—"
  defp percent(score) when is_number(score), do: "#{round(score * 100)}%"
  defp percent(_score), do: "—"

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

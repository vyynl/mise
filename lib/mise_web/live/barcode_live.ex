defmodule MiseWeb.BarcodeLive do
  @moduledoc """
  Barcode ingestion with a mandatory confirmation screen.

  Lookup order is Open Food Facts → USDA FDC → manual. Nothing is written until
  the user confirms; if they edit the match, the ingredient keeps an audit
  marker (`:manual_over_off` for OFF, `:manual` for USDA).
  """

  use MiseWeb, :live_view

  alias Mise.Categories
  alias Mise.Ingredients
  alias Mise.Ingredients.{Barcode, NutritionLabel}

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Scan barcode")
     |> assign(:barcode, "")
     |> assign(:candidate, nil)
     |> assign(:lookup_error, nil)
     |> assign(:form_params, %{})
     |> assign(:form_errors, [])
     |> assign(:form_category, "produce")
     |> assign(:show_spice_nutrition, false)
     |> assign(:show_nutrition, socket.assigns.current_user.show_nutrition)}
  end

  @impl true
  def handle_event("lookup", %{"barcode" => barcode}, socket) do
    barcode = String.trim(barcode || "")

    case Barcode.lookup(barcode) do
      {:ok, candidate} ->
        params = prefill(candidate)

        {:noreply,
         socket
         |> assign(:barcode, barcode)
         |> assign(:candidate, candidate)
         |> assign(:lookup_error, nil)
         |> assign(:form_params, params)
         |> assign(:form_category, params["category"] || "produce")
         |> assign(:show_spice_nutrition, false)
         |> assign(:form_errors, [])}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:barcode, barcode)
         |> assign(:candidate, nil)
         |> assign(:lookup_error, error_message(reason))
         |> assign(:form_params, %{"canonical_name" => ""})
         |> assign(:form_category, "produce")
         |> assign(:show_spice_nutrition, false)
         |> assign(:form_errors, [])}
    end
  end

  def handle_event("barcode_scanned", %{"barcode" => barcode}, socket) when is_binary(barcode) do
    barcode = String.trim(barcode)

    if Barcode.valid_barcode?(barcode) do
      handle_event("lookup", %{"barcode" => barcode}, socket)
    else
      {:noreply, put_flash(socket, :error, "The camera read a code that is not a valid barcode.")}
    end
  end

  def handle_event("save", %{"ingredient" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> save_ingredient(socket, params)
      _ -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_event("category_changed", %{"ingredient" => %{"category" => category}}, socket) do
    {:noreply,
     socket
     |> assign(:form_category, category)
     |> assign(:show_spice_nutrition, false)}
  end

  def handle_event("unit_changed", %{"ingredient" => %{"default_unit" => unit}}, socket) do
    {:noreply,
     assign(socket, :form_params, Map.put(socket.assigns.form_params, "default_unit", unit || ""))}
  end

  def handle_event("toggle_spice_nutrition", _params, socket) do
    {:noreply, assign(socket, :show_spice_nutrition, not socket.assigns.show_spice_nutrition)}
  end

  defp save_ingredient(socket, params) do
    barcode = socket.assigns.barcode
    candidate = socket.assigns.candidate

    attrs =
      params
      |> ingredient_attrs(socket.assigns.show_nutrition, candidate)
      |> Map.put(:source, Barcode.source_for(candidate, params, socket.assigns.show_nutrition))

    case Ingredients.save_scanned(barcode, attrs) do
      {:ok, ingredient} ->
        {:noreply,
         socket
         |> put_flash(:info, "Saved #{ingredient.canonical_name}.")
         |> push_navigate(to: ~p"/ingredients")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form_errors, error_messages(changeset))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={:ingredients}>
      <.page_header>
        Scan a barcode
        <:subtitle>Lookup goes Open Food Facts → USDA → manual. You confirm before saving.</:subtitle>
        <:actions>
          <.link navigate={~p"/pantry"} class="btn btn-ghost btn-sm">Back to pantry</.link>
        </:actions>
      </.page_header>

      <div class="mx-auto mt-6 max-w-3xl space-y-4">
        <section class="rounded-field border border-info/40 bg-info/10 p-3 text-sm">
          Camera scanning works in browsers that support BarcodeDetector, over HTTPS or
          localhost. Manual entry is always the fallback.
        </section>

        <section
          id="barcode-entry"
          class="index-card p-4"
          phx-hook="BarcodeScanner"
        >
          <form id="barcode-lookup" phx-submit="lookup" class="flex flex-wrap gap-2">
            <input
              type="text"
              name="barcode"
              aria-label="Barcode"
              value={@barcode}
              inputmode="numeric"
              pattern="[0-9]{8,14}"
              placeholder="8-14 digit GTIN / EAN"
              required
              class="input input-bordered flex-1 font-mono"
              autofocus
            />
            <button type="button" class="btn btn-outline" data-barcode-scan>
              Scan with camera
            </button>
            <button type="submit" class="btn btn-primary">Look up</button>
          </form>
          <video
            data-barcode-video
            hidden
            playsinline
            muted
            class="mt-3 w-full max-w-md rounded-field bg-black"
            aria-label="Camera preview"
          ></video>
          <p
            data-barcode-status
            class="mt-2 text-sm muted"
            role="status"
            aria-live="polite"
          >
          </p>
          <p :if={@lookup_error} class="mt-2 text-sm text-error">{@lookup_error}</p>
        </section>

        <section :if={@barcode != ""} class="index-card p-4 space-y-3">
          <div class="flex flex-wrap items-center justify-between gap-2">
            <h2 class="font-semibold">
              {if @candidate, do: "Confirm match", else: "Manual entry"}
            </h2>
            <span :if={@candidate} class="badge badge-info">
              {source_label(@candidate.source)} · {@candidate.brand || "unbranded"}
            </span>
          </div>

          <p :for={message <- @form_errors} class="text-sm text-error">{message}</p>

          <form id="barcode-save" phx-submit="save" class="grid grid-cols-1 gap-3 sm:grid-cols-3">
            <label class="form-control sm:col-span-2">
              <span class="label-text">Name</span>
              <input
                type="text"
                name="ingredient[canonical_name]"
                value={@form_params["canonical_name"]}
                required
                class="input input-bordered"
              />
            </label>
            <label class="form-control">
              <span class="label-text">Category</span>
              <select
                name="ingredient[category]"
                phx-change="category_changed"
                class="select select-bordered"
              >
                <option
                  :for={category <- Mise.Ingredients.Ingredient.categories()}
                  value={category}
                  selected={Atom.to_string(category) == @form_category}
                >
                  {category_label(category)}
                </option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Default unit</span>
              <input
                type="text"
                name="ingredient[default_unit]"
                value={@form_params["default_unit"]}
                phx-change="unit_changed"
                class="input input-bordered"
              />
            </label>
            <label
              :if={
                Mise.Ingredients.Ingredient.count_packaging?(
                  @form_params["default_unit"],
                  @form_params["count_per_purchase_unit"]
                )
              }
              class="form-control"
            >
              <span class="label-text">Count units per package</span>
              <input
                type="number"
                step="1"
                min="0"
                inputmode="numeric"
                name="ingredient[count_per_purchase_unit]"
                value={@form_params["count_per_purchase_unit"]}
                placeholder="12"
                class="input input-bordered"
              />
              <span class="label-text-alt">
                Physical items in one package, for example 12 eggs per carton. Leave blank for one.
              </span>
            </label>
            <label class="label cursor-pointer justify-start gap-2 self-end pb-3">
              <input
                type="checkbox"
                name="ingredient[is_perishable]"
                value="true"
                checked={@form_params["is_perishable"] == "true"}
                class="checkbox"
              />
              <span class="label-text">Perishable</span>
            </label>

            <%= if @current_user.show_nutrition do %>
              <%= if @form_category == "spices" and not @show_spice_nutrition do %>
                <div class="space-y-2 rounded-field border border-base-300 bg-base-200/50 p-3 text-sm sm:col-span-3">
                  <p>
                    Herbs and spices are zeroed for planner math, so Nutrition Facts is hidden by
                    default.
                  </p>
                  <button
                    type="button"
                    class="btn btn-ghost btn-xs"
                    phx-click="toggle_spice_nutrition"
                  >
                    Show nutrition fields
                  </button>
                </div>
              <% else %>
                <.nutrition_facts
                  values={@form_params}
                  default_unit={@form_params["default_unit"]}
                  class="sm:col-span-3"
                />
                <button
                  :if={@form_category == "spices"}
                  type="button"
                  class="btn btn-ghost btn-xs sm:col-span-3"
                  phx-click="toggle_spice_nutrition"
                >
                  Hide nutrition fields
                </button>
              <% end %>
            <% else %>
              <p class="sm:col-span-3 text-xs muted">
                Nutrition fields are hidden because nutrition display is off. The
                ingredient still saves with whatever the lookup returned.
              </p>
            <% end %>

            <div class="sm:col-span-3">
              <button type="submit" class="btn btn-primary">Save ingredient</button>
            </div>
          </form>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp prefill(candidate) do
    category = Categories.infer(candidate.name || "")

    base = %{
      "canonical_name" => candidate.name || "",
      "category" => Atom.to_string(category),
      "default_unit" => "",
      "is_perishable" => if(Categories.perishable?(category), do: "true", else: "false")
    }

    Map.merge(
      base,
      NutritionLabel.values_from_per_100g(candidate.per_100g, candidate_serving(candidate))
    )
  end

  defp candidate_serving(candidate), do: candidate[:serving_size_g] || Decimal.new(100)

  defp ingredient_attrs(params, show_nutrition, candidate) do
    base = %{
      canonical_name: params["canonical_name"],
      category: params["category"],
      is_perishable: params["is_perishable"] == "true",
      waste_tracked: params["is_perishable"] == "true",
      default_unit: blank_to_nil(params["default_unit"])
    }

    base = maybe_put_count_packaging(base, params)

    cond do
      show_nutrition and NutritionLabel.params?(params) ->
        base
        |> Map.merge(NutritionLabel.attrs(params))
        |> NutritionLabel.with_purchase_weight()

      candidate ->
        # The provider values are still persisted for planning; they are simply
        # never rendered to a user who has not opted in.
        Map.merge(base, %{
          serving_size_g: candidate[:serving_size_g],
          serving_units: nil,
          servings_per_container: nil,
          kcal: candidate.per_100g.kcal,
          protein_g: candidate.per_100g.protein_g,
          carbs_g: candidate.per_100g.carbs_g,
          fat_g: candidate.per_100g.fat_g,
          saturated_fat_g: candidate.per_100g[:saturated_fat_g],
          trans_fat_g: candidate.per_100g[:trans_fat_g],
          cholesterol_mg: candidate.per_100g[:cholesterol_mg],
          sodium_mg: candidate.per_100g[:sodium_mg],
          fiber_g: candidate.per_100g[:fiber_g],
          sugars_g: candidate.per_100g[:sugars_g],
          added_sugars_g: candidate.per_100g[:added_sugars_g]
        })

      true ->
        base
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp maybe_put_count_packaging(attrs, params) do
    if Map.has_key?(params, "count_per_purchase_unit") do
      Map.put(attrs, :count_per_purchase_unit, blank_to_nil(params["count_per_purchase_unit"]))
    else
      attrs
    end
  end

  defp source_label(:off), do: "Open Food Facts"
  defp source_label(:usda), do: "USDA FDC"
  defp source_label(_), do: "manual"

  defp category_label(category), do: Categories.label(category)

  defp error_message(:invalid_barcode), do: "Barcodes are 8-14 digits."
  defp error_message(:not_found), do: "No match found. Enter the details manually."

  defp error_messages(%Ecto.Changeset{} = changeset) do
    Enum.map(changeset.errors, fn {field, {message, _opts}} -> "#{field} #{message}" end)
  end
end

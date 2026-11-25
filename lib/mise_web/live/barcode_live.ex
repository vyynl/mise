defmodule MiseWeb.BarcodeLive do
  @moduledoc """
  Barcode ingestion with a mandatory confirmation screen.

  Lookup order is Open Food Facts → USDA FDC → manual. Nothing is written until
  the user confirms; if they edit the match, the ingredient keeps an audit
  marker (`:manual_over_off` for OFF, `:manual` for USDA).
  """

  use MiseWeb, :live_view

  alias Mise.Ingredients
  alias Mise.Ingredients.{Barcode, Categories}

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
     |> assign(:show_nutrition, socket.assigns.current_user.show_nutrition)}
  end

  @impl true
  def handle_event("lookup", %{"barcode" => barcode}, socket) do
    barcode = String.trim(barcode || "")

    case Barcode.lookup(barcode) do
      {:ok, candidate} ->
        {:noreply,
         socket
         |> assign(:barcode, barcode)
         |> assign(:candidate, candidate)
         |> assign(:lookup_error, nil)
         |> assign(:form_params, prefill(candidate))
         |> assign(:form_errors, [])}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:barcode, barcode)
         |> assign(:candidate, nil)
         |> assign(:lookup_error, error_message(reason))
         |> assign(:form_params, %{"canonical_name" => ""})
         |> assign(:form_errors, [])}
    end
  end

  def handle_event("save", %{"ingredient" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> save_ingredient(socket, params)
      _ -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  defp save_ingredient(socket, params) do
    barcode = socket.assigns.barcode
    candidate = socket.assigns.candidate

    attrs =
      params
      |> ingredient_attrs(socket.assigns.show_nutrition, candidate)
      |> Map.put(:source, source_for(candidate, params, socket.assigns.show_nutrition))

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
          <.link navigate={~p"/ingredients"} class="btn btn-ghost btn-sm">Back to ingredients</.link>
        </:actions>
      </.page_header>

      <div class="mx-auto mt-6 max-w-3xl space-y-4">
        <section class="rounded-field border border-info/40 bg-info/10 p-3 text-sm">
          Camera scanning is not enabled yet. Type the 8–14 digit barcode below; manual
          entry remains the fallback.
        </section>

        <section class="index-card p-4">
          <form id="barcode-lookup" phx-submit="lookup" class="flex flex-wrap gap-2">
            <input
              type="text"
              name="barcode"
              aria-label="Barcode"
              value={@barcode}
              inputmode="numeric"
              pattern="[0-9]{8,14}"
              placeholder="8–14 digit GTIN / EAN"
              required
              class="input input-bordered flex-1 font-mono"
              autofocus
            />
            <button type="submit" class="btn btn-primary">Look up</button>
          </form>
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

          <form id="barcode-save" phx-submit="save" class="grid gap-3 sm:grid-cols-3">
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
              <select name="ingredient[category]" class="select select-bordered">
                <option
                  :for={category <- Mise.Ingredients.Ingredient.categories()}
                  value={category}
                  selected={@form_params["category"] == Atom.to_string(category)}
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
                class="input input-bordered"
              />
            </label>
            <label class="form-control">
              <span class="label-text">Grams per unit</span>
              <input
                type="number"
                step="0.1"
                min="0"
                name="ingredient[default_grams_per_unit]"
                value={@form_params["default_grams_per_unit"]}
                class="input input-bordered"
              />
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

            <div :if={@current_user.show_nutrition} class="sm:col-span-3 space-y-3">
              <p class="text-xs font-semibold uppercase tracking-wide opacity-60">
                Per 100g
              </p>
              <div class="grid gap-3 sm:grid-cols-4">
                <label class="form-control">
                  <span class="label-text">kcal</span>
                  <input
                    type="number"
                    step="0.1"
                    min="0"
                    name="ingredient[kcal]"
                    value={@form_params["kcal"]}
                    class="input input-bordered"
                  />
                </label>
                <label class="form-control">
                  <span class="label-text">Protein (g)</span>
                  <input
                    type="number"
                    step="0.1"
                    min="0"
                    name="ingredient[protein_g]"
                    value={@form_params["protein_g"]}
                    class="input input-bordered"
                  />
                </label>
                <label class="form-control">
                  <span class="label-text">Carbs (g)</span>
                  <input
                    type="number"
                    step="0.1"
                    min="0"
                    name="ingredient[carbs_g]"
                    value={@form_params["carbs_g"]}
                    class="input input-bordered"
                  />
                </label>
                <label class="form-control">
                  <span class="label-text">Fat (g)</span>
                  <input
                    type="number"
                    step="0.1"
                    min="0"
                    name="ingredient[fat_g]"
                    value={@form_params["fat_g"]}
                    class="input input-bordered"
                  />
                </label>
              </div>
            </div>
            <p :if={!@current_user.show_nutrition} class="sm:col-span-3 text-xs muted">
              Nutrition fields are hidden because nutrition display is off. The
              ingredient still saves with whatever the lookup returned.
            </p>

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
    per_100g = candidate.per_100g
    category = Categories.infer(candidate.name || "")

    %{
      "canonical_name" => candidate.name || "",
      "category" => Atom.to_string(category),
      "default_unit" => "",
      "default_grams_per_unit" => "",
      "is_perishable" => if(Categories.perishable?(category), do: "true", else: "false"),
      "kcal" => decimal_string(per_100g.kcal),
      "protein_g" => decimal_string(per_100g.protein_g),
      "carbs_g" => decimal_string(per_100g.carbs_g),
      "fat_g" => decimal_string(per_100g.fat_g)
    }
  end

  defp ingredient_attrs(params, show_nutrition, candidate) do
    base = %{
      canonical_name: params["canonical_name"],
      category: params["category"],
      is_perishable: params["is_perishable"] == "true",
      default_unit: blank_to_nil(params["default_unit"]),
      default_grams_per_unit: decimal_or_nil(params["default_grams_per_unit"])
    }

    cond do
      show_nutrition ->
        Map.merge(base, %{
          kcal: decimal_or_nil(params["kcal"]),
          protein_g: decimal_or_nil(params["protein_g"]),
          carbs_g: decimal_or_nil(params["carbs_g"]),
          fat_g: decimal_or_nil(params["fat_g"])
        })

      candidate ->
        # The provider values are still persisted for planning; they are simply
        # never rendered to a user who has not opted in.
        Map.merge(base, %{
          kcal: candidate.per_100g.kcal,
          protein_g: candidate.per_100g.protein_g,
          carbs_g: candidate.per_100g.carbs_g,
          fat_g: candidate.per_100g.fat_g
        })

      true ->
        base
    end
  end

  defp source_for(nil, _params, _show_nutrition), do: :manual

  defp source_for(%{source: :off} = candidate, params, show_nutrition) do
    if edited?(candidate, params, show_nutrition), do: :manual_over_off, else: :off
  end

  defp source_for(%{source: :usda} = candidate, params, show_nutrition) do
    if edited?(candidate, params, show_nutrition), do: :manual, else: :usda
  end

  defp edited?(candidate, params, show_nutrition) do
    name_changed = blank_to_nil(params["canonical_name"]) != candidate.name

    macros_changed =
      show_nutrition and
        Enum.any?([:kcal, :protein_g, :carbs_g, :fat_g], fn key ->
          not same_decimal?(decimal_or_nil(params[Atom.to_string(key)]), candidate.per_100g[key])
        end)

    name_changed or macros_changed
  end

  defp same_decimal?(nil, nil), do: true
  defp same_decimal?(nil, _), do: false
  defp same_decimal?(_, nil), do: false
  defp same_decimal?(left, right), do: Decimal.equal?(left, right)

  defp decimal_string(nil), do: ""
  defp decimal_string(decimal), do: Decimal.to_string(decimal, :normal)

  defp decimal_or_nil(""), do: nil
  defp decimal_or_nil(nil), do: nil

  defp decimal_or_nil(value) do
    case Decimal.parse(value) do
      {decimal, _rest} -> decimal
      :error -> nil
    end
  end

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp source_label(:off), do: "Open Food Facts"
  defp source_label(:usda), do: "USDA FDC"
  defp source_label(_), do: "manual"

  defp category_label(category), do: category |> Atom.to_string() |> String.replace("_", " ")

  defp error_message(:invalid_barcode), do: "Barcodes are 8–14 digits."
  defp error_message(:not_found), do: "No match found. Enter the details manually."

  defp error_messages(%Ecto.Changeset{} = changeset) do
    Enum.map(changeset.errors, fn {field, {message, _opts}} -> "#{field} #{message}" end)
  end
end

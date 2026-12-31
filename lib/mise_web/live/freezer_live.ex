defmodule MiseWeb.FreezerLive do
  @moduledoc "Freezer portion inventory: batches, cooked dates, +/- and manual items."

  use MiseWeb, :live_view

  alias Mise.Freezer
  alias Mise.Recipes.InternalApi, as: RecipesApi

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Freezer")
      |> assign(:active, :freezer)
      |> assign(:form, %{
        name: "",
        portions: "2",
        cooked_on: Date.to_iso8601(Date.utc_today()),
        notes: ""
      })
      |> assign(:errors, [])

    {:ok, assign_async(socket, :freezer, fn -> {:ok, %{freezer: load_batches()}} end)}
  end

  @impl true
  def handle_event("form_changed", %{"batch" => params}, socket) do
    {:noreply,
     assign(
       socket,
       :form,
       Map.merge(
         socket.assigns.form,
         Map.take(params, ["name", "portions", "cooked_on", "notes"])
       )
     )}
  end

  def handle_event("create", %{"batch" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> create_batch(socket, user, params)
      {:error, _} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_event("adjust", %{"id" => id, "delta" => delta}, socket) do
    with {:ok, _user} <- MiseWeb.LiveAuth.authorize(socket),
         %Freezer.Batch{} = batch <- Freezer.get_batch(parse_id(id)),
         {delta, ""} <- Integer.parse(to_string(delta)) do
      case Freezer.adjust_portions(batch, delta) do
        {:ok, _updated} ->
          {:noreply,
           socket
           |> assign_async(:freezer, fn -> {:ok, %{freezer: load_batches()}} end)
           |> put_flash(:info, "Freezer portions updated.")}

        {:error, :insufficient_portions} ->
          {:noreply, put_flash(socket, :error, "There are not that many portions left.")}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, "Could not update portions.")}
      end
    else
      _ -> {:noreply, put_flash(socket, :error, "Could not update freezer portions.")}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp load_batches do
    batches = Freezer.list_batches()
    ids = batches |> Enum.map(& &1.recipe_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    recipes = RecipesApi.get_recipes(ids)
    %{batches: batches, recipes: recipes}
  end

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp parse_id(_), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={@active}>
      <.page_header>
        Freezer
        <:subtitle>
          Leftover portions from cooked batches live here across weeks. The planner can fill
          meal slots from them and deducts portions when a week is approved.
        </:subtitle>
      </.page_header>

      <div class="mt-6 grid gap-6 lg:grid-cols-[minmax(0,22rem)_minmax(0,1fr)]">
        <.section_card title="Add freezer item">
          <p :for={error <- @errors} class="mb-2 rounded-field bg-error/10 p-2 text-sm text-error">
            {error}
          </p>
          <form id="freezer-add-form" phx-change="form_changed" phx-submit="create" class="space-y-3">
            <.field for="freezer-name" label="Name">
              <input
                id="freezer-name"
                type="text"
                name="batch[name]"
                value={@form.name}
                placeholder="Chili portions"
                class="input input-bordered w-full"
              />
            </.field>
            <.field for="freezer-portions" label="Portions">
              <input
                id="freezer-portions"
                type="number"
                min="1"
                name="batch[portions]"
                value={@form.portions}
                required
                class="input input-bordered w-full"
              />
            </.field>
            <.field for="freezer-cooked-on" label="Cooked on">
              <input
                id="freezer-cooked-on"
                type="date"
                name="batch[cooked_on]"
                value={@form.cooked_on}
                class="input input-bordered w-full"
              />
            </.field>
            <.field for="freezer-notes" label="Notes (optional)">
              <input
                id="freezer-notes"
                type="text"
                name="batch[notes]"
                value={@form.notes}
                class="input input-bordered w-full"
              />
            </.field>
            <button type="submit" class="btn btn-primary btn-sm" phx-disable-with="Adding…">Add to freezer</button>
          </form>
        </.section_card>

        <.section_card title="Freezer batches">
          <div :if={!@freezer.ok?} aria-busy="true" class="space-y-3">
            <div :for={_ <- 1..3} class="skeleton-line w-full"></div>
          </div>
          <div :if={@freezer.ok? and @freezer.result.batches == []} class="text-sm muted">
            Nothing in the freezer yet. Finish cooking a recipe and save leftover portions.
          </div>
          <ul :if={@freezer.ok? and @freezer.result.batches != []} class="divide-y divide-base-200">
            <li
              :for={batch <- @freezer.result.batches}
              class="flex flex-wrap items-center justify-between gap-3 py-3"
            >
              <div class="min-w-0">
                <p class="font-medium">
                  {batch.name ||
                    (Map.get(@freezer.result.recipes, batch.recipe_id) &&
                       Map.get(@freezer.result.recipes, batch.recipe_id).title) || "Freezer item"}
                </p>
                <p class="text-xs muted">
                  Cooked {Calendar.strftime(batch.cooked_on, "%d %b %Y")} · {batch.portions_remaining} of {batch.portions_initial} portions left
                </p>
              </div>
              <div class="flex items-center gap-1">
                <button
                  type="button"
                  class="btn btn-outline btn-xs"
                  phx-click="adjust"
                  phx-value-id={batch.id}
                  phx-value-delta="-1"
                >−1</button>
                <button
                  type="button"
                  class="btn btn-outline btn-xs"
                  phx-click="adjust"
                  phx-value-id={batch.id}
                  phx-value-delta="1"
                >+1</button>
              </div>
            </li>
          </ul>
        </.section_card>
      </div>
    </Layouts.app>
    """
  end

  defp create_batch(socket, user, params) do
    case Freezer.create_batch(Map.merge(params, %{"portions" => params["portions"]}), user) do
      {:ok, batch} ->
        {:noreply,
         socket
         |> assign(:errors, [])
         |> assign_async(:freezer, fn -> {:ok, %{freezer: load_batches()}} end)
         |> put_flash(:info, "Added #{batch.name || "freezer item"}.")}

      {:error, _reason} ->
        {:noreply, assign(socket, :errors, ["Enter a name or recipe and at least one portion."])}
    end
  end
end

defmodule MiseWeb.MealTagReviewLive do
  @moduledoc """
  Bulk review for recipes that still carry the old default lunch tag on
  entrees, sides and sauces. The user can keep or remove lunch; nothing is
  silently stripped.
  """

  use MiseWeb, :live_view

  alias Mise.Recipes

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Review meal tags")
      |> assign(:active, :recipes)

    {:ok,
     assign_async(socket, :recipes, fn -> {:ok, %{recipes: Recipes.list_meal_tag_review()}} end)}
  end

  @impl true
  def handle_event("resolve", %{"action" => action, "ids" => ids}, socket) do
    with {:ok, _user} <- MiseWeb.LiveAuth.authorize(socket),
         {:ok, action} <- parse_action(action) do
      selected = ids |> List.wrap() |> Enum.map(&parse_id/1) |> Enum.reject(&is_nil/1)
      {:ok, count} = Recipes.resolve_meal_tag_review(selected, action)

      socket =
        socket
        |> assign_async(:recipes, fn -> {:ok, %{recipes: Recipes.list_meal_tag_review()}} end)
        |> put_flash(:info, "Reviewed #{count} recipe(s).")

      {:noreply, socket}
    else
      {:error, :invalid_action} ->
        {:noreply, put_flash(socket, :error, "Choose keep or remove lunch.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp parse_action("keep"), do: {:ok, :keep}
  defp parse_action("remove_lunch"), do: {:ok, :remove_lunch}
  defp parse_action(_), do: {:error, :invalid_action}

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {value, ""} when value > 0 -> value
      _ -> nil
    end
  end

  defp parse_id(_), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={@active}>
      <.page_header>
        Review meal tags
        <:subtitle>
          Entrees, sides and sauces now default to dinner only. These recipes still
          have the old lunch default — keep lunch where it is intentional, or remove
          it in bulk.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/recipes"} class="btn btn-ghost btn-sm">Back to recipes</.link>
        </:actions>
      </.page_header>

      <.section_card class="mt-6">
        <div :if={!@recipes.ok?} aria-busy="true" class="space-y-3">
          <div :for={_ <- 1..3} class="skeleton-line w-full"></div>
        </div>

        <div :if={@recipes.ok? and @recipes.result == []} class="text-sm muted">
          No recipes need meal-tag review.
        </div>

        <form :if={@recipes.ok? and @recipes.result != []} phx-submit="resolve" class="space-y-4">
          <ul class="divide-y divide-base-200">
            <li :for={recipe <- @recipes.result} class="flex items-center gap-3 py-2">
              <input
                type="checkbox"
                name="ids[]"
                value={recipe.id}
                checked
                class="checkbox checkbox-sm"
                aria-label={"Select #{recipe.title}"}
              />
              <div class="min-w-0 flex-1">
                <.link navigate={~p"/recipes/#{recipe.id}"} class="link font-medium">
                  {recipe.title}
                </.link>
                <p class="text-xs muted">
                  {recipe.role} · currently tagged lunch &amp; dinner
                </p>
              </div>
              <.badge tone={:none}>{recipe.cuisine || "no cuisine"}</.badge>
            </li>
          </ul>

          <div class="flex flex-wrap gap-2">
            <button
              type="submit"
              name="action"
              value="keep"
              class="btn btn-outline btn-sm"
              phx-disable-with="Saving…"
            >
              Keep lunch tags
            </button>
            <button
              type="submit"
              name="action"
              value="remove_lunch"
              class="btn btn-primary btn-sm"
              phx-disable-with="Saving…"
            >
              Remove lunch from selected
            </button>
          </div>
        </form>
      </.section_card>
    </Layouts.app>
    """
  end
end

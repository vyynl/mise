defmodule MiseWeb.PlansLive do
  @moduledoc """
  Week-plan index: the household's planned weeks plus a "start a week" form.

  Starting a week is a write, so it re-authorizes at handling time and then
  generates slots from each profile's default availability
  (`Mise.WeekPlans.ensure_week/1`). Viewing this page writes nothing.
  """

  use MiseWeb, :live_view

  alias Mise.Week
  alias Mise.WeekPlans

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Week plans")
      |> assign(:plans, [])
      |> assign(:next_week, Week.monday(Date.utc_today()) |> Date.add(7) |> Date.to_iso8601())

    {:ok, if(connected?(socket), do: load(socket), else: socket)}
  end

  @impl true
  def handle_event("start_week", %{"week" => %{"date" => date}}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> start_week(socket, date)
      {:error, _} -> unauthenticated(socket)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user}>
      <header class="space-y-2">
        <h1 class="text-2xl font-semibold">Week plans</h1>
        <p class="text-sm opacity-70">
          Plans are ISO weeks, Monday to Sunday. Slots come from each household
          member's planning profile; changes made on a week never alter those
          defaults.
        </p>
      </header>

      <section class="card border border-base-300 bg-base-100 p-4 space-y-3">
        <h2 class="font-semibold">Start a week</h2>
        <form id="start-week" phx-submit="start_week" class="flex flex-wrap items-end gap-3">
          <label class="form-control">
            <span class="label-text">Any day in the week</span>
            <input
              type="date"
              name="week[date]"
              value={@next_week}
              required
              class="input input-bordered"
            />
          </label>
          <button type="submit" class="btn btn-primary">Open week plan</button>
        </form>
      </section>

      <section class="card border border-base-300 bg-base-100 p-4">
        <h2 class="font-semibold">Planned weeks</h2>
        <ul :if={@plans != []} class="divide-y divide-base-200">
          <li :for={plan <- @plans} class="flex flex-wrap items-center justify-between gap-2 py-3">
            <div>
              <p class="font-medium">
                <.link navigate={~p"/plans/#{Date.to_iso8601(plan.week_start_date)}"} class="link">
                  Week of {Calendar.strftime(plan.week_start_date, "%d %b %Y")}
                </.link>
              </p>
              <p class="text-xs opacity-60">
                {plan.slot_count} slot(s) · {plan.unassigned_count} without a cook
              </p>
            </div>
            <.link
              navigate={~p"/plans/#{Date.to_iso8601(plan.week_start_date)}"}
              class="btn btn-ghost btn-sm"
            >
              Open
            </.link>
          </li>
        </ul>
        <p :if={@plans == []} class="py-2 text-sm opacity-70">
          No week plans yet. Start one above.
        </p>
      </section>
    </Layouts.app>
    """
  end

  defp start_week(socket, date) do
    case Date.from_iso8601(to_string(date)) do
      {:ok, parsed} ->
        case WeekPlans.ensure_week(parsed) do
          {:ok, week_plan} ->
            socket = sync_shopping(socket, week_plan)

            {:noreply,
             push_navigate(socket, to: ~p"/plans/#{Date.to_iso8601(week_plan.week_start_date)}")}

          {:error, %Ecto.Changeset{} = changeset} ->
            {:noreply, put_flash(socket, :error, error_message(changeset))}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, "Could not start that week: #{inspect(reason)}")}
        end

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Pick a valid date.")}
    end
  end

  # Generating slots can revoke an existing approval, and the list derives from
  # approval. Reconcile before navigating so the shopping view is never stale.
  defp sync_shopping(socket, week_plan) do
    case Mise.ShoppingList.sync_for_plan(week_plan) do
      {:ok, _stats} ->
        socket

      {:error, _reason} ->
        put_flash(
          socket,
          :error,
          "The week opened, but the shopping list could not be refreshed."
        )
    end
  end

  defp load(socket) do
    assign(socket, :plans, WeekPlans.list_week_plans())
  end

  defp error_message(%Ecto.Changeset{} = changeset) do
    Enum.map_join(changeset.errors, ", ", fn {field, {message, _opts}} ->
      "#{field} #{message}"
    end)
  end

  defp unauthenticated(socket) do
    {:noreply, put_flash(socket, :error, "Sign in to continue.")}
  end
end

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
      |> assign(:next_week, Week.start(Date.utc_today()) |> Date.add(7) |> Date.to_iso8601())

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
    <Layouts.app flash={@flash} current_user={@current_user} active={:plans}>
      <.page_header>
        Week plans
        <:subtitle>
          Plans are Sunday-to-Saturday household weeks. Slots come from each member's
          planning profile; week edits never change those defaults.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/settings/planning"} class="btn btn-ghost btn-sm">
            Planning profile
          </.link>
        </:actions>
      </.page_header>

      <div class="mt-6 grid gap-4 lg:grid-cols-[minmax(0,22rem)_minmax(0,1fr)]">
        <.section_card title="Start a week" subtitle="Pick any day; Mise opens its Sunday-start week.">
          <form id="start-week" phx-submit="start_week" class="space-y-3">
            <.field for="start-week-date" label="Any day in the week">
              <input
                id="start-week-date"
                type="date"
                name="week[date]"
                value={@next_week}
                required
                class="input input-bordered w-full"
              />
            </.field>
            <button type="submit" class="btn btn-primary w-full" phx-disable-with="Opening…">
              Open week plan
            </button>
          </form>
        </.section_card>

        <.section_card title="Planned weeks" subtitle={"#{length(@plans)} week(s)"}>
          <ul :if={@plans != []} class="divide-y divide-base-200">
            <li
              :for={plan <- @plans}
              class="row-highlight hl group relative flex flex-wrap items-center justify-between gap-2 rounded-field px-2 py-3"
            >
              <.link
                navigate={~p"/plans/#{Date.to_iso8601(plan.week_start_date)}"}
                class="absolute inset-0 z-0 rounded-field"
                aria-label={"Open week of #{Calendar.strftime(plan.week_start_date, "%d %b %Y")}"}
              >
                <span class="sr-only">
                  Open week of {Calendar.strftime(plan.week_start_date, "%d %b %Y")}
                </span>
              </.link>
              <div class="pointer-events-none relative z-10 min-w-0">
                <p class="font-medium transition-colors group-hover:text-primary">
                  Week of {Calendar.strftime(plan.week_start_date, "%d %b %Y")}
                </p>
                <p class="text-xs muted">
                  {plan.slot_count} slot(s) · {plan.unassigned_count} without a cook
                </p>
              </div>
              <div class="pointer-events-none relative z-10 flex items-center gap-1">
                <.badge :if={plan.approved_at} tone={:success}>approved</.badge>
                <.badge :if={!plan.approved_at} tone={:muted}>draft</.badge>
                <span class="btn btn-ghost btn-sm">Open</span>
              </div>
            </li>
          </ul>
          <.empty_state
            :if={@plans == []}
            icon="hero-calendar-days"
            title="No week plans yet"
          >
            Start one on the left; the planner will fill it from your profile.
          </.empty_state>
        </.section_card>
      </div>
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

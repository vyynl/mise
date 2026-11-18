defmodule MiseWeb.PlanLive do
  @moduledoc """
  One week's slot grid.

  Both partners co-plan the household week, but a slot stays under the control
  of the people it concerns: `Mise.WeekPlans.authorize_slot_edit/2` allows the
  eater, the assigned cook, or an administrator. Every submit re-authorizes
  against the database, so a revoked session or a foreign slot fails closed.

  Nothing nutrition-related is rendered here.
  """

  use MiseWeb, :live_view

  alias Mise.Accounts
  alias Mise.Recipes.InternalApi, as: RecipesApi
  alias Mise.Week
  alias Mise.WeekPlans
  alias Mise.WeekPlans.Slot

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Week plan")
      |> assign(:week_plan, nil)
      |> assign(:week_start, nil)
      |> assign(:slots, [])
      |> assign(:grid, [])
      |> assign(:recipes, %{})
      |> assign(:users, [])
      |> assign(:users_by_id, %{})
      |> assign(:blockers, [])

    {:ok, if(connected?(socket), do: load_household(socket), else: socket)}
  end

  @impl true
  def handle_params(%{"week_start" => week_start}, _uri, socket) do
    case Date.from_iso8601(to_string(week_start)) do
      {:ok, date} ->
        socket = assign(socket, :week_start, Week.monday(date))
        {:noreply, if(connected?(socket), do: load_week(socket), else: socket)}

      {:error, _} ->
        {:noreply, if(connected?(socket), do: invalid_week(socket), else: socket)}
    end
  end

  def handle_params(_params, _uri, socket) do
    {:noreply, if(connected?(socket), do: invalid_week(socket), else: socket)}
  end

  @impl true
  def handle_event("save_slot", %{"slot" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> save_slot(socket, user, params)
      {:error, _} -> unauthenticated(socket)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user}>
      <header class="flex flex-wrap items-start justify-between gap-3">
        <div class="space-y-1">
          <h1 class="text-2xl font-semibold">
            Week of {@week_plan && Calendar.strftime(@week_plan.week_start_date, "%d %b %Y")}
          </h1>
          <p class="text-sm opacity-70">
            Assign who cooks, mark skipped meals and leftovers, and note this
            week's deviations. Notes never change anyone's defaults.
          </p>
        </div>
        <.link navigate={~p"/plans"} class="btn btn-ghost btn-sm">All weeks</.link>
      </header>

      <section
        :if={@blockers != []}
        class="card border border-warning/50 bg-warning/10 p-4 space-y-1"
      >
        <p class="text-sm font-semibold">Slots still needing detail</p>
        <p :for={{slot, reason} <- @blockers} class="text-sm">
          {eater_name(slot, @users_by_id)} · {Calendar.strftime(slot.date, "%a %d %b")} · {Week.slot_label(
            slot.slot_type
          )} — {blocker_reason(reason)}
        </p>
      </section>

      <section
        :for={{date, meal_slots} <- @grid}
        class="card border border-base-300 bg-base-100 p-4 space-y-3"
      >
        <h2 class="font-semibold">
          {Calendar.strftime(date, "%A")}
          <span class="text-xs font-normal opacity-60">{Calendar.strftime(date, "%d %b")}</span>
        </h2>

        <div :for={{slot_type, slots} <- meal_slots} :if={slots != []} class="space-y-2">
          <h3 class="text-xs uppercase tracking-wide opacity-60">{Week.slot_label(slot_type)}</h3>

          <form
            :for={slot <- slots}
            id={"slot-#{slot.id}"}
            phx-submit="save_slot"
            class="grid gap-2 rounded-box bg-base-200 p-3 sm:grid-cols-2 lg:grid-cols-6 lg:items-end"
          >
            <input type="hidden" name="slot[id]" value={slot.id} />

            <div class="lg:col-span-2">
              <p class="text-sm font-medium">{eater_name(slot, @users_by_id)}</p>
              <p class="text-xs opacity-60">
                {recipe_title(@recipes, slot.recipe_id) || "no recipe yet"}
              </p>
            </div>

            <label class="form-control">
              <span class="label-text text-xs">Cook</span>
              <select name="slot[cook_user_id]" class="select select-bordered select-sm">
                <option value="" selected={is_nil(slot.cook_user_id)}>Unassigned</option>
                <option
                  :for={user <- @users}
                  value={user.id}
                  selected={slot.cook_user_id == user.id}
                >
                  {user.display_name}
                </option>
              </select>
            </label>

            <label class="form-control">
              <span class="label-text text-xs">Source</span>
              <select name="slot[source]" class="select select-bordered select-sm">
                <option
                  :for={source <- Slot.sources()}
                  value={source}
                  selected={slot.source == source}
                >
                  {source_label(source)}
                </option>
              </select>
            </label>

            <label class="form-control">
              <span class="label-text text-xs">Leftover of</span>
              <select name="slot[leftover_of_slot_id]" class="select select-bordered select-sm">
                <option value="" selected={is_nil(slot.leftover_of_slot_id)}>—</option>
                <option
                  :for={candidate <- leftover_candidates(@slots, slot)}
                  value={candidate.id}
                  selected={slot.leftover_of_slot_id == candidate.id}
                >
                  {leftover_label(candidate, @users_by_id)}
                </option>
              </select>
            </label>

            <div class="flex gap-2">
              <label class="form-control">
                <span class="label-text text-xs">Batches</span>
                <input
                  type="number"
                  min="1"
                  max={Slot.max_batch_size()}
                  name="slot[batch_size]"
                  value={slot.batch_size}
                  class="input input-bordered input-sm w-20"
                />
              </label>
              <button type="submit" class="btn btn-sm btn-primary self-end">Save</button>
            </div>

            <label class="form-control sm:col-span-2 lg:col-span-6">
              <span class="label-text text-xs">This week's note</span>
              <input
                type="text"
                name="slot[override_notes]"
                value={slot.override_notes}
                placeholder="e.g. eating out, cooker is free, double batch"
                class="input input-bordered input-sm"
              />
            </label>
          </form>
        </div>
      </section>

      <p :if={@week_plan == nil} class="text-sm opacity-70">
        No plan for this week. <.link navigate={~p"/plans"} class="link">Start one</.link>.
      </p>
    </Layouts.app>
    """
  end

  # ---------------------------------------------------------------------------
  # State
  # ---------------------------------------------------------------------------

  defp load_household(socket) do
    users = Accounts.list_users()

    socket
    |> assign(:users, users)
    |> assign(:users_by_id, Map.new(users, &{&1.id, &1}))
  end

  defp load_week(socket) do
    case WeekPlans.get_week_plan_by_week_start(socket.assigns.week_start) do
      nil ->
        invalid_week(socket)

      week_plan ->
        slots = WeekPlans.list_slots(week_plan)
        recipes = RecipesApi.get_recipes(Enum.map(slots, & &1.recipe_id))

        socket
        |> assign(:week_plan, week_plan)
        |> assign(:slots, slots)
        |> assign(:recipes, recipes)
        |> assign(:blockers, WeekPlans.readiness_blockers(slots))
        |> assign(:grid, grid(week_plan.week_start_date, slots))
        |> assign(:page_title, "Week of #{Calendar.strftime(week_plan.week_start_date, "%d %b")}")
    end
  end

  defp invalid_week(socket) do
    socket
    |> put_flash(:error, "No week plan for that date. Start one from the week list.")
    |> push_navigate(to: ~p"/plans")
  end

  defp grid(week_start, slots) do
    Week.dates(week_start)
    |> Enum.map(fn date ->
      meals =
        Week.slot_types()
        |> Enum.map(fn slot_type ->
          {slot_type, Enum.filter(slots, &(&1.date == date and &1.slot_type == slot_type))}
        end)

      {date, meals}
    end)
  end

  # ---------------------------------------------------------------------------
  # Writes
  # ---------------------------------------------------------------------------

  defp save_slot(socket, user, params) do
    with %Slot{} = slot <- WeekPlans.get_slot(parse_id(params["id"])),
         :ok <- WeekPlans.authorize_slot_edit(slot, user) do
      case WeekPlans.update_slot(slot, slot_attrs(params)) do
        {:ok, _updated} ->
          socket =
            socket
            |> reload()
            |> put_flash(:info, "Slot updated.")

          {:noreply, socket}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply, put_flash(socket, :error, slot_error_message(changeset))}

        {:error, :stale_reference} ->
          {:noreply,
           put_flash(socket, :error, "A member or recipe was removed. Reload the page and retry.")}
      end
    else
      nil ->
        {:noreply, put_flash(socket, :error, "That slot no longer exists.")}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "You can only edit slots you eat or cook.")}
    end
  end

  defp reload(socket) do
    socket = load_household(socket)

    case socket.assigns.week_start do
      nil -> socket
      _week_start -> load_week(socket)
    end
  end

  defp slot_attrs(params) do
    %{
      cook_user_id: parse_id_or_nil(params["cook_user_id"]),
      source: params["source"],
      leftover_of_slot_id: parse_id_or_nil(params["leftover_of_slot_id"]),
      batch_size: parse_id(params["batch_size"]),
      override_notes: blank_to_nil(params["override_notes"])
    }
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp leftover_candidates(slots, slot) do
    Enum.filter(slots, fn candidate ->
      candidate.id != slot.id and candidate.source != :skip and
        Date.compare(candidate.date, slot.date) != :gt
    end)
  end

  defp leftover_label(slot, users_by_id) do
    "#{eater_name(slot, users_by_id)} · #{Calendar.strftime(slot.date, "%a")} · #{Week.slot_label(slot.slot_type)}"
  end

  defp eater_name(%Slot{user_id: user_id}, users_by_id) do
    case Map.get(users_by_id, user_id) do
      %Accounts.User{display_name: name} -> name
      nil -> "Unknown"
    end
  end

  defp recipe_title(_recipes, nil), do: nil

  defp recipe_title(recipes, recipe_id) do
    case Map.get(recipes, recipe_id) do
      nil -> nil
      recipe -> recipe.title
    end
  end

  defp source_label(:planned), do: "Cook it"
  defp source_label(:leftover), do: "Leftovers"
  defp source_label(:skip), do: "Skip"

  defp blocker_reason(:no_cook), do: "no cook assigned"
  defp blocker_reason(:no_recipe), do: "no recipe assigned"
  defp blocker_reason(:no_leftover_source), do: "leftover source is missing"
  defp blocker_reason(:leftover_source_without_recipe), do: "leftover source has no recipe"
  defp blocker_reason(reason), do: to_string(reason)

  @max_id 9_007_199_254_740_991

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {value, ""} when value >= 0 and value <= @max_id -> value
      _ -> -1
    end
  end

  defp parse_id(id) when is_integer(id) and id >= 0 and id <= @max_id, do: id
  defp parse_id(_), do: -1

  defp parse_id_or_nil(nil), do: nil
  defp parse_id_or_nil(""), do: nil

  defp parse_id_or_nil(id) do
    case parse_id(id) do
      value when value > 0 -> value
      _ -> nil
    end
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp slot_error_message(%Ecto.Changeset{} = changeset) do
    Enum.map_join(changeset.errors, ", ", fn {field, {message, _opts}} ->
      "#{field} #{message}"
    end)
  end

  defp unauthenticated(socket) do
    {:noreply, put_flash(socket, :error, "Sign in to continue.")}
  end
end

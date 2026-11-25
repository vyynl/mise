defmodule MiseWeb.PlanLive do
  @moduledoc """
  One week's plan: a compact agenda, a slot editor drawer, the waste gate and
  approval, plus the *Plan Next Week* panel.

  ## Plan Next Week is ephemeral

  The panel keeps its configuration in socket assigns. Toggling meals, eaters,
  cooks or knobs writes nothing and never clears an approval. Pressing
  *Generate Plan* ensures the selected next-week slots exist and asks
  `Mise.Planner` for a deterministic proposal. The proposal is still a
  proposal: applying it is the write, and the waste gate still stands between
  an applied plan and approval.

  ## Authorization

  Every write re-authorizes against the database. Slot edits additionally go
  through `Mise.WeekPlans.authorize_slot_edit/2`.
  """

  use MiseWeb, :live_view

  alias Mise.Accounts
  alias Mise.Planner
  alias Mise.Planner.Narrative
  alias Mise.Recipes.InternalApi, as: RecipesApi
  alias Mise.ShoppingList
  alias Mise.Week
  alias Mise.WeekPlans
  alias Mise.WeekPlans.Slot

  on_mount {MiseWeb.Auth, :require_authenticated}

  @panel_meals ~w(breakfast lunch dinner snack)
  @meals @panel_meals

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Week plan")
      |> assign(:active, :plans)
      |> assign(:week_plan, nil)
      |> assign(:week_start, nil)
      |> assign(:slots, [])
      |> assign(:grid, [])
      |> assign(:recipes, %{})
      |> assign(:users, [])
      |> assign(:users_by_id, %{})
      |> assign(:readiness, [])
      |> assign(:audit, nil)
      |> assign(:blockers_count, 0)
      |> assign(:approved_by, nil)
      |> assign(:proposal, nil)
      |> assign(:proposal_recipes, %{})
      |> assign(:narrative, nil)
      |> assign(:editing_slot, nil)
      |> assign(:slot_nonce, 0)
      |> assign(:next_week_start, Date.add(Week.monday(Date.utc_today()), 7))
      |> assign(:next_week_plan, nil)
      |> assign(:panel, nil)
      |> assign(:next_proposal, nil)
      |> assign(:next_proposal_recipes, %{})
      |> assign(:show_nutrition, socket.assigns.current_user.show_nutrition)

    if connected?(socket) do
      Mise.Planning.subscribe(socket.assigns.current_user.id)
      {:ok, socket |> load_household() |> load_next_week()}
    else
      {:ok, socket}
    end
  end

  @impl true
  def handle_params(%{"week_start" => week_start}, _uri, socket) do
    case Date.from_iso8601(to_string(week_start)) do
      {:ok, date} ->
        socket =
          socket
          |> assign(:week_start, Week.monday(date))
          |> assign(:proposal, nil)
          |> assign(:proposal_recipes, %{})
          |> assign(:narrative, nil)
          |> assign(:editing_slot, nil)

        {:noreply, if(connected?(socket), do: load_week(socket), else: socket)}

      {:error, _} ->
        {:noreply, if(connected?(socket), do: invalid_week(socket), else: socket)}
    end
  end

  def handle_params(_params, _uri, socket) do
    {:noreply, if(connected?(socket), do: invalid_week(socket), else: socket)}
  end

  @impl true
  def handle_info(:nutrition_changed, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} ->
        {:noreply,
         socket
         |> assign(:current_user, user)
         |> assign(:show_nutrition, user.show_nutrition)
         |> assign(:narrative, nil)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("open_slot", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.slots, &(to_string(&1.id) == to_string(id))) do
      nil ->
        {:noreply, put_flash(socket, :error, "That slot no longer exists.")}

      slot ->
        {:noreply,
         assign(socket,
           editing_slot: slot,
           slot_nonce: socket.assigns.slot_nonce + 1
         )}
    end
  end

  def handle_event("save_slot", %{"slot" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> save_slot(socket, user, params)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("propose_plan", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> propose_plan(socket, user)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("apply_proposal", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> apply_proposal(socket, user)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("discard_proposal", _params, socket) do
    {:noreply, socket |> assign(:proposal, nil) |> assign(:proposal_recipes, %{})}
  end

  def handle_event("acknowledge_waste", %{"waste" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} ->
        acknowledge_waste(socket, user, params["fingerprint"], params["reason"])

      {:error, _} ->
        unauthenticated(socket)
    end
  end

  def handle_event("approve_plan", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> approve_plan(socket, user)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("unapprove_plan", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> unapprove_plan(socket, user)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("show_narrative", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> show_narrative(socket, user)
      {:error, _} -> unauthenticated(socket)
    end
  end

  # --- Plan Next Week (ephemeral configuration) -----------------------------

  def handle_event("panel_toggle_meal", params, socket) do
    {:noreply, toggle_panel_meal(socket, params["day"], params["meal"])}
  end

  def handle_event("panel_toggle_eater", %{"id" => id}, socket) do
    {:noreply, toggle_panel_set(socket, :eaters, id)}
  end

  def handle_event("panel_toggle_cook", %{"id" => id}, socket) do
    {:noreply, toggle_panel_set(socket, :cooks, id)}
  end

  def handle_event("panel_field", params, socket) do
    panel = socket.assigns.panel

    panel =
      panel
      |> Map.put(:batch, params["batch"] == "true")
      |> Map.put(:leftovers, params["leftovers"] || panel.leftovers)
      |> Map.put(:max_minutes, integer(params["max_minutes"]) || panel.max_minutes)
      |> Map.put(:non_repeat_days, integer(params["non_repeat_days"]) || panel.non_repeat_days)

    {:noreply, socket |> assign(:panel, panel) |> invalidate_next_proposal()}
  end

  def handle_event("generate_next_week", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> generate_next_week(socket, user)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("apply_next_proposal", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> apply_next_proposal(socket, user)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("discard_next_proposal", _params, socket) do
    {:noreply, socket |> assign(:next_proposal, nil) |> assign(:next_proposal_recipes, %{})}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # ---------------------------------------------------------------------------
  # Render
  # ---------------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={@active}>
      <.page_header>
        Week of {@week_plan && Calendar.strftime(@week_plan.week_start_date, "%d %b %Y")}
        <:subtitle>
          Who eats what and who cooks. Edits are local to this week and never
          change anyone's defaults.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/plans"} class="btn btn-ghost btn-sm">All weeks</.link>
          <.link navigate={~p"/shopping"} class="btn btn-outline btn-sm">
            <.icon name="hero-shopping-cart" class="size-4" /> Shopping
          </.link>
        </:actions>
      </.page_header>

      <div :if={@week_plan} class="mt-4 flex flex-wrap items-center justify-between gap-2">
        <div class="join">
          <.link
            patch={~p"/plans/#{Date.to_iso8601(Date.add(@week_plan.week_start_date, -7))}"}
            class="btn join-item btn-sm"
            aria-label="Previous week"
          >
            <.icon name="hero-chevron-left" class="size-4" /> Prev
          </.link>
          <.link
            patch={~p"/plans/#{Date.to_iso8601(Week.monday(Date.utc_today()))}"}
            class="btn join-item btn-sm"
          >
            This week
          </.link>
          <.link
            patch={~p"/plans/#{Date.to_iso8601(Date.add(@week_plan.week_start_date, 7))}"}
            class="btn join-item btn-sm"
            aria-label="Next week"
          >
            Next <.icon name="hero-chevron-right" class="size-4" />
          </.link>
        </div>
        <div class="flex flex-wrap gap-2 text-xs">
          <.badge tone={:muted}>{length(@slots)} slots</.badge>
          <.badge :if={@week_plan.approved_at} tone={:success}>approved</.badge>
          <.badge :if={!@week_plan.approved_at} tone={:warning}>draft</.badge>
        </div>
      </div>

      <.next_week_panel
        :if={@panel}
        panel={@panel}
        next_week_start={@next_week_start}
        existing_count={(@next_week_plan && length(@next_week_plan.slots)) || 0}
        users={@users}
        proposal={@next_proposal}
        proposal_recipes={@next_proposal_recipes}
        users_by_id={@users_by_id}
        summary={panel_summary(@panel)}
      />

      <.week_summary :if={@week_plan} slots={@slots} readiness={@readiness} />

      <p :if={@readiness != []} class="mt-4 rounded-field bg-warning/10 p-3 text-sm">
        <strong>{length(@readiness)} slot(s) still need detail.</strong>
        Ready for approval once each has a cook, a recipe, or a leftover source.
      </p>

      <div class="mt-4 space-y-3">
        <section
          :for={{date, meals} <- @grid}
          class="index-card p-3 sm:p-4"
          aria-labelledby={"day-#{Date.to_iso8601(date)}"}
        >
          <details open>
            <summary class="flex cursor-pointer list-none items-center justify-between gap-2">
              <h2 id={"day-#{Date.to_iso8601(date)}"} class="font-display text-lg font-semibold">
                {Calendar.strftime(date, "%A")}
                <span class="ml-1 text-xs font-normal muted">{Calendar.strftime(date, "%d %b")}</span>
              </h2>
              <span class="text-xs muted">{day_count(meals)} meals</span>
            </summary>

            <div class="mt-3 space-y-3">
              <div :for={{slot_type, slots} <- meals} :if={slots != []}>
                <h3 class="eyebrow mb-1">{Week.slot_label(slot_type)}</h3>

                <div class="space-y-1">
                  <.slot_row
                    :for={slot <- Enum.reject(slots, &(&1.source == :skip))}
                    slot={slot}
                    users_by_id={@users_by_id}
                    recipes={@recipes}
                  />
                </div>

                <details :if={Enum.any?(slots, &(&1.source == :skip))} class="mt-1">
                  <summary class="cursor-pointer text-xs muted">
                    {length(Enum.filter(slots, &(&1.source == :skip)))} skipped
                  </summary>
                  <div class="mt-1 space-y-1">
                    <.slot_row
                      :for={slot <- Enum.filter(slots, &(&1.source == :skip))}
                      slot={slot}
                      users_by_id={@users_by_id}
                      recipes={@recipes}
                    />
                  </div>
                </details>
              </div>

              <p :if={day_count(meals) == 0} class="text-sm muted">No meals planned for this day.</p>
            </div>
          </details>
        </section>
      </div>

      <.waste_panel :if={@audit} audit={@audit} users_by_id={@users_by_id} />

      <.approval_bar
        :if={@week_plan}
        week_plan={@week_plan}
        approved_by={@approved_by}
        blockers_count={@blockers_count}
        readiness={length(@readiness)}
      />

      <.planner_panel
        :if={@week_plan}
        proposal={@proposal}
        proposal_recipes={@proposal_recipes}
        users_by_id={@users_by_id}
      />

      <.narrative_panel :if={@week_plan} narrative={@narrative} />

      <.drawer :if={@week_plan} id="slot-editor" title="Edit meal slot">
        <%= if @editing_slot do %>
          <div
            id={"slot-editor-open-#{@slot_nonce}"}
            phx-mounted={open_drawer("slot-editor")}
          >
            <.slot_editor
              slot={@editing_slot}
              slots={@slots}
              users={@users}
              users_by_id={@users_by_id}
            />
          </div>
        <% else %>
          <p class="text-sm muted">Choose a meal row to edit it.</p>
        <% end %>
      </.drawer>

      <p :if={@week_plan == nil} class="mt-6 text-sm muted">
        No plan for this week. <.link navigate={~p"/plans"} class="link">Start one</.link>.
      </p>
    </Layouts.app>
    """
  end

  # ---------------------------------------------------------------------------
  # Plan Next Week
  # ---------------------------------------------------------------------------

  attr :panel, :map, required: true
  attr :next_week_start, :any, required: true
  attr :existing_count, :integer, required: true
  attr :users, :list, required: true
  attr :proposal, :any, default: nil
  attr :proposal_recipes, :map, required: true
  attr :users_by_id, :map, required: true
  attr :summary, :map, required: true

  defp next_week_panel(assigns) do
    ~H"""
    <section
      id="plan-next-week"
      class="index-card mt-6 p-4 sm:p-5"
      aria-labelledby="next-week-heading"
    >
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div>
          <p class="eyebrow">Plan Next Week</p>
          <h2 id="next-week-heading" class="display-lg">
            Week of {Calendar.strftime(@next_week_start, "%d %b")}
          </h2>
          <p class="text-sm muted">
            Live configuration, no writes until you generate and apply. Existing
            slots next week: {@existing_count}.
          </p>
        </div>
        <div class="text-right text-sm">
          <p class="font-medium">{@summary.meals} meals</p>
          <p class="muted">{@summary.skipped_days} day(s) with no meals</p>
        </div>
      </div>

      <div class="mt-4 grid gap-4 lg:grid-cols-[minmax(0,1fr)_18rem]">
        <div class="space-y-2">
          <p class="eyebrow">Meals by weekday</p>

          <div class="hidden gap-2 sm:grid sm:grid-cols-7">
            <.panel_day
              :for={day <- Week.days()}
              day={day}
              panel={@panel}
            />
          </div>

          <div class="space-y-2 sm:hidden">
            <details :for={day <- Week.days()} class="rounded-field border border-base-300 p-2">
              <summary class="cursor-pointer font-medium">
                {Week.day_long_label(day)}
                <span class="ml-1 text-xs muted">
                  {MapSet.size(Map.get(@panel.days, day, MapSet.new()))} meal(s)
                </span>
              </summary>
              <div class="mt-2">
                <.panel_day day={day} panel={@panel} />
              </div>
            </details>
          </div>
        </div>

        <div class="space-y-3">
          <div>
            <p class="eyebrow mb-1">Eaters</p>
            <div class="flex flex-wrap gap-1">
              <button
                :for={user <- @users}
                type="button"
                phx-click="panel_toggle_eater"
                phx-value-id={user.id}
                class={["btn btn-xs", MapSet.member?(@panel.eaters, user.id) && "btn-primary"]}
                aria-pressed={MapSet.member?(@panel.eaters, user.id)}
              >
                {user.display_name}
              </button>
            </div>
          </div>

          <div>
            <p class="eyebrow mb-1">Cooks</p>
            <div class="flex flex-wrap gap-1">
              <button
                :for={user <- @users}
                type="button"
                phx-click="panel_toggle_cook"
                phx-value-id={user.id}
                class={["btn btn-xs", MapSet.member?(@panel.cooks, user.id) && "btn-primary"]}
                aria-pressed={MapSet.member?(@panel.cooks, user.id)}
              >
                {user.display_name}
              </button>
            </div>
          </div>

          <form id="panel-knobs" phx-change="panel_field" class="space-y-2">
            <.field for="panel-leftovers" label="Leftovers">
              <select
                id="panel-leftovers"
                name="leftovers"
                class="select select-bordered select-sm w-full"
              >
                <option value="eat_leftovers" selected={@panel.leftovers == "eat_leftovers"}>
                  Happy to eat leftovers
                </option>
                <option value="cook_own" selected={@panel.leftovers == "cook_own"}>
                  Prefer cooking fresh
                </option>
              </select>
            </.field>
            <div class="grid grid-cols-2 gap-2">
              <.field for="panel-minutes" label="Max minutes">
                <input
                  id="panel-minutes"
                  type="number"
                  min="0"
                  max="600"
                  step="5"
                  name="max_minutes"
                  value={@panel.max_minutes}
                  class="input input-bordered input-sm w-full"
                />
              </.field>
              <.field for="panel-repeat" label="No repeat (days)">
                <input
                  id="panel-repeat"
                  type="number"
                  min="0"
                  max="30"
                  name="non_repeat_days"
                  value={@panel.non_repeat_days}
                  class="input input-bordered input-sm w-full"
                />
              </.field>
            </div>
            <.checkbox_field
              id="panel-batch"
              name="batch"
              label="Batch cooking is fine"
              checked={@panel.batch}
            />
          </form>
        </div>
      </div>

      <div class="action-bar mt-4 flex flex-wrap items-center justify-between gap-2 p-3">
        <p class="text-xs muted">
          Generate prepares the selected slots and a proposal. Apply is the write;
          approval still needs the waste panel.
        </p>
        <button
          type="button"
          phx-click="generate_next_week"
          phx-disable-with="Generating…"
          class="btn btn-primary btn-sm"
        >
          Generate Plan
        </button>
      </div>

      <div :if={@proposal} class="mt-4 rounded-field bg-base-200 p-3" aria-live="polite">
        <p class="font-medium">Proposal for next week</p>
        <p class="text-xs muted">
          {length(proposed_slots(@proposal))} cook event(s) · {proposal_audit_summary(@proposal)}
        </p>
        <ul class="mt-2 space-y-1 text-sm">
          <li :for={slot <- proposed_slots(@proposal)} class="flex flex-wrap justify-between gap-2">
            <span>
              {Calendar.strftime(slot.date, "%a %d %b")} · {Week.slot_label(slot.slot_type)} · {user_name(
                slot.user_id,
                @users_by_id
              )}
            </span>
            <span class="font-medium">
              {recipe_title(@proposal_recipes, slot.recipe_id) || "recipe unavailable"}
            </span>
          </li>
        </ul>
        <div class="mt-3 flex flex-wrap gap-2">
          <button
            type="button"
            phx-click="apply_next_proposal"
            phx-disable-with="Applying…"
            class="btn btn-primary btn-sm"
          >
            Apply proposal
          </button>
          <button type="button" phx-click="discard_next_proposal" class="btn btn-ghost btn-sm">
            Discard
          </button>
        </div>
      </div>
    </section>
    """
  end

  attr :day, :string, required: true
  attr :panel, :map, required: true

  defp panel_day(assigns) do
    ~H"""
    <div class="rounded-field border border-base-300 p-2">
      <p class="mb-1 text-xs font-semibold">{Week.day_label(@day)}</p>
      <div class="space-y-0.5">
        <label
          :for={meal <- panel_meals()}
          class="flex min-h-9 cursor-pointer items-center gap-1.5 text-sm"
        >
          <input
            type="checkbox"
            class="checkbox checkbox-xs"
            checked={meal in Map.get(@panel.days, @day, [])}
            phx-click="panel_toggle_meal"
            phx-value-day={@day}
            phx-value-meal={meal}
            aria-label={"#{Week.day_long_label(@day)} #{Week.slot_label(String.to_existing_atom(meal))}"}
          />
          <span>{Week.slot_label(String.to_existing_atom(meal))}</span>
        </label>
      </div>
    </div>
    """
  end

  defp panel_meals, do: @meals

  # ---------------------------------------------------------------------------
  # Week summary / rows
  # ---------------------------------------------------------------------------

  attr :slots, :list, required: true
  attr :readiness, :list, required: true

  defp week_summary(assigns) do
    planned = Enum.count(assigns.slots, &(&1.source == :planned and not is_nil(&1.recipe_id)))
    skipped = Enum.count(assigns.slots, &(&1.source == :skip))
    leftovers = Enum.count(assigns.slots, &(&1.source == :leftover))

    assigns = assign(assigns, planned: planned, skipped: skipped, leftovers: leftovers)

    ~H"""
    <section class="mt-4 grid grid-cols-2 gap-3 sm:grid-cols-4">
      <.stat label="Planned" value={@planned} />
      <.stat label="Leftovers" value={@leftovers} />
      <.stat label="Skipped" value={@skipped} />
      <.stat
        label="Needs detail"
        value={length(@readiness)}
        tone={if @readiness == [], do: :success, else: :warning}
      />
    </section>
    """
  end

  attr :slot, :map, required: true
  attr :users_by_id, :map, required: true
  attr :recipes, :map, required: true

  defp slot_row(assigns) do
    ~H"""
    <button
      type="button"
      class="pressable flex w-full min-w-0 items-center gap-2 rounded-field border border-base-200 px-2 py-1.5 text-left hover:bg-base-200"
      phx-click={JS.push("open_slot", value: %{"id" => @slot.id})}
      aria-label={"Edit #{user_name(@slot.user_id, @users_by_id)} #{Week.slot_label(@slot.slot_type)}"}
    >
      <span class="w-24 shrink-0 truncate text-sm font-medium">
        {user_name(@slot.user_id, @users_by_id)}
      </span>
      <span class={[
        "min-w-0 flex-1 truncate text-sm",
        is_nil(@slot.recipe_id) && "muted"
      ]}>
        {recipe_title(@recipes, @slot.recipe_id) ||
          if(@slot.source == :leftover, do: "Leftovers", else: "No recipe yet")}
      </span>
      <span :if={@slot.batch_size > 1} class="badge badge-ghost badge-xs">
        {@slot.batch_size}×
      </span>
      <span :if={@slot.cook_user_id} class="hidden shrink-0 text-xs muted sm:inline">
        {user_name(@slot.cook_user_id, @users_by_id)}
      </span>
      <span class={[
        "badge badge-xs shrink-0",
        @slot.source == :skip && "badge-ghost",
        @slot.source == :leftover && "badge-info",
        @slot.source == :planned && is_nil(@slot.recipe_id) && "badge-warning"
      ]}>
        {source_label(@slot.source)}
      </span>
    </button>
    """
  end

  attr :slot, :map, required: true
  attr :slots, :list, required: true
  attr :users, :list, required: true
  attr :users_by_id, :map, required: true

  defp slot_editor(assigns) do
    ~H"""
    <form id="slot-editor-form" phx-submit="save_slot" class="space-y-3">
      <input type="hidden" name="slot[id]" value={@slot.id} />
      <p class="text-sm muted">
        {user_name(@slot.user_id, @users_by_id)} · {Calendar.strftime(@slot.date, "%a %d %b")} · {Week.slot_label(
          @slot.slot_type
        )}
      </p>

      <div class="grid gap-3 sm:grid-cols-2">
        <.field for="slot-cook" label="Cook">
          <select id="slot-cook" name="slot[cook_user_id]" class="select select-bordered w-full">
            <option value="" selected={is_nil(@slot.cook_user_id)}>Unassigned</option>
            <option :for={user <- @users} value={user.id} selected={@slot.cook_user_id == user.id}>
              {user.display_name}
            </option>
          </select>
        </.field>

        <.field for="slot-source" label="Source">
          <select id="slot-source" name="slot[source]" class="select select-bordered w-full">
            <option :for={source <- Slot.sources()} value={source} selected={@slot.source == source}>
              {source_label(source)}
            </option>
          </select>
        </.field>

        <.field for="slot-leftover" label="Leftover of">
          <select
            id="slot-leftover"
            name="slot[leftover_of_slot_id]"
            class="select select-bordered w-full"
          >
            <option value="" selected={is_nil(@slot.leftover_of_slot_id)}>—</option>
            <option
              :for={candidate <- leftover_candidates(@slots, @slot)}
              value={candidate.id}
              selected={@slot.leftover_of_slot_id == candidate.id}
            >
              {leftover_label(candidate, @users_by_id)}
            </option>
          </select>
        </.field>

        <.field for="slot-batch" label="Batches">
          <input
            id="slot-batch"
            type="number"
            min="1"
            max={Slot.max_batch_size()}
            name="slot[batch_size]"
            value={@slot.batch_size}
            class="input input-bordered w-full"
          />
        </.field>
      </div>

      <.field for="slot-notes" label="This week's note">
        <input
          id="slot-notes"
          type="text"
          name="slot[override_notes]"
          value={@slot.override_notes}
          placeholder="e.g. eating out, double batch"
          class="input input-bordered w-full"
        />
      </.field>

      <p class="text-xs muted">
        Skipping means “I'll have my usual”; assumed meals apply when configured.
      </p>

      <div class="flex justify-end gap-2">
        <button type="submit" class="btn btn-primary btn-sm" phx-disable-with="Saving…">
          Save slot
        </button>
      </div>
    </form>
    """
  end

  # ---------------------------------------------------------------------------
  # Approval, waste, planner, narrative
  # ---------------------------------------------------------------------------

  attr :week_plan, :map, required: true
  attr :approved_by, :any, default: nil
  attr :blockers_count, :integer, required: true
  attr :readiness, :integer, required: true

  defp approval_bar(assigns) do
    ~H"""
    <div class="action-bar mt-4 flex flex-wrap items-center justify-between gap-3 p-3">
      <div class="min-w-0 text-sm">
        <p :if={@week_plan.approved_at} class="font-medium text-success">
          Approved by {@approved_by && @approved_by.display_name} on {Calendar.strftime(
            @week_plan.approved_at,
            "%d %b %Y"
          )}.
        </p>
        <p :if={!@week_plan.approved_at} class="font-medium">
          {if @blockers_count == 0, do: "Ready to approve", else: "Approval blocked"}
        </p>
        <p :if={!@week_plan.approved_at and @blockers_count > 0} class="text-xs muted">
          {@readiness} slot issue(s); the waste panel must also be clear.
        </p>
      </div>
      <div class="flex gap-2">
        <button
          :if={!@week_plan.approved_at}
          type="button"
          phx-click="approve_plan"
          phx-disable-with="Approving…"
          disabled={@blockers_count > 0}
          class="btn btn-primary btn-sm"
        >
          Approve plan
        </button>
        <button
          :if={@week_plan.approved_at}
          type="button"
          phx-click="unapprove_plan"
          class="btn btn-ghost btn-sm"
        >
          Unapprove
        </button>
      </div>
    </div>
    """
  end

  attr :proposal, :any, default: nil
  attr :proposal_recipes, :map, required: true
  attr :users_by_id, :map, required: true

  defp planner_panel(assigns) do
    ~H"""
    <section class="index-card mt-4 p-4">
      <details>
        <summary class="flex cursor-pointer list-none items-center justify-between gap-2">
          <div>
            <h2 class="font-display text-lg font-semibold">Generate this week</h2>
            <p class="text-sm muted">Deterministic selection; the model never chooses meals.</p>
          </div>
          <span class="btn btn-ghost btn-sm">Show</span>
        </summary>

        <div class="mt-3 space-y-3">
          <button
            type="button"
            phx-click="propose_plan"
            phx-disable-with="Generating…"
            class="btn btn-primary btn-sm"
          >
            Plan this week
          </button>

          <div :if={@proposal} class="space-y-3 rounded-field bg-base-200 p-3">
            <p class="text-sm font-medium">
              {length(proposed_slots(@proposal))} cook event(s) · {proposal_audit_summary(@proposal)}
            </p>
            <ul class="space-y-1">
              <li
                :for={slot <- proposed_slots(@proposal)}
                class="flex flex-wrap items-center justify-between gap-2 text-sm"
              >
                <span>
                  {Calendar.strftime(slot.date, "%a %d %b")} · {Week.slot_label(slot.slot_type)} · {eater_name(
                    slot,
                    @users_by_id
                  )}
                </span>
                <span class="font-medium">
                  {recipe_title(@proposal_recipes, slot.recipe_id) || "recipe unavailable"}
                </span>
              </li>
            </ul>
            <div class="flex gap-2">
              <button
                type="button"
                phx-click="apply_proposal"
                phx-disable-with="Applying…"
                class="btn btn-primary btn-sm"
              >
                Apply proposal
              </button>
              <button type="button" phx-click="discard_proposal" class="btn btn-ghost btn-sm">
                Discard
              </button>
            </div>
          </div>
        </div>
      </details>
    </section>
    """
  end

  attr :audit, :map, required: true
  attr :users_by_id, :map, required: true

  defp waste_panel(assigns) do
    ~H"""
    <section class="index-card mt-4 p-4" aria-labelledby="waste-heading">
      <div class="flex flex-wrap items-start justify-between gap-2">
        <div>
          <h2 id="waste-heading" class="font-display text-lg font-semibold">Waste panel</h2>
          <p :if={@audit.entries == []} class="text-sm muted">
            Nothing to review — perishables are used fully and every portion has an eater.
          </p>
          <p :if={@audit.entries != []} class="text-sm muted">
            {@audit.waste_g} g perishable waste · {@audit.surplus_portions} unclaimed portion(s).
          </p>
        </div>
        <.badge :if={@audit.blocking == []} tone={:success}>clear</.badge>
        <.badge :if={@audit.blocking != []} tone={:warning}>
          {length(@audit.blocking)} blocking
        </.badge>
      </div>

      <ul :if={@audit.entries != []} class="mt-3 divide-y divide-base-200">
        <li :for={entry <- @audit.entries} id={"waste-#{entry.fingerprint}"} class="py-2">
          <div class="flex flex-wrap items-start justify-between gap-2">
            <div>
              <p class="text-sm font-medium">
                {waste_kind_label(entry.kind)} · {entry.ingredient_name || "batch"}
              </p>
              <p class="text-xs muted">{entry.message}</p>
              <p :if={entry.acknowledged?} class="text-xs text-success">
                Accepted by {user_name(entry.acknowledged_by, @users_by_id)}: {entry.acknowledgement_reason}
              </p>
              <p :if={!entry.blocking?} class="text-xs muted">Warning only.</p>
            </div>
            <.badge :if={entry.blocking? and not entry.acknowledged?} tone={:warning}>blocks</.badge>
          </div>

          <details
            :if={entry.blocking? and not entry.acknowledged?}
            class="mt-1"
          >
            <summary class="cursor-pointer text-xs link">Accept with a reason</summary>
            <form
              id={"ack-#{entry.fingerprint}"}
              phx-submit="acknowledge_waste"
              class="mt-2 flex flex-wrap items-end gap-2"
            >
              <input type="hidden" name="waste[fingerprint]" value={entry.fingerprint} />
              <div class="min-w-0 flex-1">
                <label for={"waste-reason-#{entry.fingerprint}"} class="sr-only">Reason</label>
                <input
                  id={"waste-reason-#{entry.fingerprint}"}
                  type="text"
                  name="waste[reason]"
                  required
                  maxlength="300"
                  placeholder="e.g. using the rest for Tuesday lunch"
                  class="input input-bordered input-sm w-full"
                />
              </div>
              <button
                type="submit"
                class="btn btn-sm"
                aria-label={"Accept waste row for #{entry.ingredient_name || "batch"}"}
              >
                Accept
              </button>
            </form>
          </details>
        </li>
      </ul>
    </section>
    """
  end

  attr :narrative, :any, default: nil

  defp narrative_panel(assigns) do
    ~H"""
    <section class="index-card mt-4 p-4">
      <details>
        <summary class="flex cursor-pointer list-none items-center justify-between gap-2">
          <div>
            <h2 class="font-display text-lg font-semibold">Week summary</h2>
            <p class="text-sm muted">On demand; filtered for your nutrition setting.</p>
          </div>
          <span class="btn btn-ghost btn-sm">Show</span>
        </summary>
        <div class="mt-3 space-y-2">
          <button
            type="button"
            phx-click="show_narrative"
            aria-label="Render week summary"
            class="btn btn-ghost btn-sm"
          >
            Render summary
          </button>
          <div :if={@narrative} class="space-y-2 rounded-field bg-base-200 p-3">
            <p class="text-sm font-medium">{@narrative.summary}</p>
            <p :for={day <- @narrative.days} class="text-sm">
              <span class="font-medium">{day["day"]}:</span> {day["text"]}
            </p>
            <p :if={@narrative.source == :fallback} class="text-xs muted">
              Rendered from the plan facts.
            </p>
          </div>
        </div>
      </details>
    </section>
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

  defp load_next_week(socket) do
    socket
    |> load_panel_defaults()
    |> assign_next_plan()
  end

  defp load_panel_defaults(%{assigns: %{panel: panel}} = socket) when not is_nil(panel),
    do: socket

  defp load_panel_defaults(socket) do
    next_week = socket.assigns.next_week_start
    plan = WeekPlans.get_week_plan_by_week_start(next_week)
    existing_slots = if plan, do: WeekPlans.list_slots(plan), else: []

    profile = Mise.Planning.get_profile_by_user(socket.assigns.current_user)
    availability = profile && profile.availability

    days =
      Map.new(Week.days(), fn day ->
        meals =
          case availability do
            nil -> ["breakfast", "lunch", "dinner"]
            availability -> Map.get(availability, day, [])
          end

        existing =
          existing_slots
          |> Enum.filter(&(Week.weekday_key(&1.date) == day))
          |> Enum.map(&Atom.to_string(&1.slot_type))

        {day, MapSet.new(meals ++ existing)}
      end)

    eaters =
      existing_slots
      |> Enum.map(& &1.user_id)
      |> MapSet.new()
      |> MapSet.union(MapSet.new(Enum.map(socket.assigns.users, & &1.id)))

    panel = %{
      days: days,
      eaters:
        if(MapSet.size(eaters) == 0,
          do: MapSet.new([socket.assigns.current_user.id]),
          else: eaters
        ),
      cooks: MapSet.new(Enum.map(socket.assigns.users, & &1.id)),
      batch: true,
      leftovers: "eat_leftovers",
      max_minutes: (profile && default_minutes(profile)) || 45,
      non_repeat_days: 7
    }

    assign(socket, :panel, panel)
  end

  defp assign_next_plan(socket) do
    case WeekPlans.get_week_plan_by_week_start(socket.assigns.next_week_start) do
      nil ->
        assign(socket, :next_week_plan, nil)

      plan ->
        assign(socket, :next_week_plan, %{plan | slots: WeekPlans.list_slots(plan)})
    end
  end

  defp default_minutes(profile) do
    profile.time_budget_minutes
    |> Map.values()
    |> Enum.filter(&is_integer/1)
    |> Enum.max(fn -> 45 end)
  end

  defp load_week(socket) do
    case WeekPlans.get_week_plan_by_week_start(socket.assigns.week_start) do
      nil ->
        invalid_week(socket)

      week_plan ->
        slots = WeekPlans.list_slots(week_plan)
        recipes = RecipesApi.get_recipes(Enum.map(slots, & &1.recipe_id))
        audit = audit_for(week_plan, slots)
        readiness = WeekPlans.readiness_blockers(slots)
        waste_blockers = if audit, do: audit.blocking, else: []

        blockers_count =
          length(readiness) + length(waste_blockers) + if(slots == [], do: 1, else: 0)

        socket
        |> assign(:week_plan, week_plan)
        |> assign(:slots, slots)
        |> assign(:recipes, recipes)
        |> assign(:readiness, readiness)
        |> assign(:audit, audit)
        |> assign(:blockers_count, blockers_count)
        |> assign(:approved_by, approved_by(week_plan))
        |> assign(:grid, grid(week_plan.week_start_date, slots))
        |> assign(:page_title, "Week of #{Calendar.strftime(week_plan.week_start_date, "%d %b")}")
        |> maybe_refresh_editing_slot(slots)
        |> assign_next_plan()
    end
  end

  defp maybe_refresh_editing_slot(socket, slots) do
    case socket.assigns.editing_slot do
      nil -> socket
      %{id: id} -> assign(socket, :editing_slot, Enum.find(slots, &(&1.id == id)))
    end
  end

  defp audit_for(week_plan, slots) do
    case Planner.audit(week_plan, slots: slots) do
      {:ok, audit} -> audit
      {:error, _reason} -> nil
    end
  end

  defp approved_by(%WeekPlans.WeekPlan{approved_by_id: nil}), do: nil
  defp approved_by(%WeekPlans.WeekPlan{approved_by_id: id}), do: Accounts.get_user(id)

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
  # Plan Next Week configuration
  # ---------------------------------------------------------------------------

  defp toggle_panel_meal(socket, day, meal) do
    panel = socket.assigns.panel

    if day in Week.days() and meal in @meals do
      meals = Map.get(panel.days, day, MapSet.new())

      meals =
        if MapSet.member?(meals, meal),
          do: MapSet.delete(meals, meal),
          else: MapSet.put(meals, meal)

      socket
      |> assign(:panel, %{panel | days: Map.put(panel.days, day, meals)})
      |> invalidate_next_proposal()
    else
      socket
    end
  end

  defp toggle_panel_set(socket, key, id) do
    panel = socket.assigns.panel
    id = integer(id)
    known = MapSet.new(socket.assigns.users, & &1.id)

    cond do
      is_nil(id) ->
        socket

      not MapSet.member?(known, id) ->
        socket

      true ->
        set = Map.get(panel, key) || MapSet.new()
        set = if MapSet.member?(set, id), do: MapSet.delete(set, id), else: MapSet.put(set, id)

        socket
        |> assign(:panel, Map.put(panel, key, set))
        |> invalidate_next_proposal()
    end
  end

  defp invalidate_next_proposal(socket) do
    socket
    |> assign(:next_proposal, nil)
    |> assign(:next_proposal_recipes, %{})
  end

  defp generate_next_week(socket, user) do
    known = MapSet.new(socket.assigns.users, & &1.id)

    panel = %{
      socket.assigns.panel
      | eaters: MapSet.intersection(socket.assigns.panel.eaters, known),
        cooks: MapSet.intersection(socket.assigns.panel.cooks, known)
    }

    next_week = socket.assigns.next_week_start
    selections = panel_selections(panel, next_week)

    with true <- any_meals_selected?(panel),
         true <- MapSet.size(panel.eaters) > 0,
         true <- MapSet.size(panel.cooks) > 0,
         {:ok, week_plan} <- WeekPlans.ensure_week_plan(next_week),
         {:ok, _count} <- WeekPlans.ensure_slots(week_plan, selections) do
      slots = WeekPlans.list_slots(week_plan)

      selected =
        selections
        |> Enum.map(fn {date, slot_type, user_id} -> {date, slot_type, user_id} end)
        |> MapSet.new()

      slots = Enum.filter(slots, &MapSet.member?(selected, {&1.date, &1.slot_type, &1.user_id}))

      opts =
        [
          slots: slots,
          show_nutrition: user.show_nutrition,
          cook_user_ids: MapSet.to_list(panel.cooks),
          batch_ok: panel.batch,
          leftover_preference: leftover_atom(panel.leftovers),
          max_minutes: panel.max_minutes,
          non_repeat_days: panel.non_repeat_days
        ]

      case Planner.propose(week_plan, opts) do
        {:ok, proposal} ->
          recipes =
            proposal.selection.proposed_slots
            |> Enum.map(& &1.recipe_id)
            |> RecipesApi.get_recipes()

          {:noreply,
           socket
           |> assign(:panel, panel)
           |> assign(:next_week_plan, %{week_plan | slots: slots})
           |> assign(:next_proposal, proposal)
           |> assign(:next_proposal_recipes, recipes)
           |> put_flash(:info, "Proposal ready for next week. Review it before applying.")}

        {:error, :no_candidates} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "No recipes are eligible. Check meal tags, cooks and time limits."
           )}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, "Could not generate a proposal for next week.")}
      end
    else
      false ->
        {:noreply, put_flash(socket, :error, "Choose at least one meal, one eater and one cook.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, put_flash(socket, :error, slot_error_message(changeset))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Could not prepare next week: #{inspect(reason)}")}
    end
  end

  defp apply_next_proposal(socket, user) do
    case socket.assigns.next_proposal do
      nil ->
        {:noreply, put_flash(socket, :error, "Generate a proposal first.")}

      proposal ->
        apply_next(socket, user, proposal)
    end
  end

  defp apply_next(socket, user, proposal) do
    case Planner.apply(proposal.week_plan_id, proposal, user) do
      {:ok, _count} ->
        socket = assign(socket, :next_proposal, nil)
        sync_next_shopping(socket)
        next_week = Date.to_iso8601(socket.assigns.next_week_start)

        {:noreply,
         socket
         |> put_flash(:info, "Next week's proposal applied. Review the waste panel.")
         |> push_navigate(to: ~p"/plans/#{next_week}")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not apply that proposal.")}
    end
  end

  defp sync_next_shopping(socket) do
    case socket.assigns.next_week_plan do
      %{id: id} -> ShoppingList.sync_for_plan(id)
      _other -> :ok
    end
  end

  defp any_meals_selected?(panel) do
    Enum.any?(Week.days(), fn day -> MapSet.size(Map.get(panel.days, day, MapSet.new())) > 0 end)
  end

  defp panel_selections(panel, week_start) do
    eaters = MapSet.to_list(panel.eaters)

    for day <- Week.days(),
        meal <- Map.get(panel.days, day, MapSet.new()),
        slot_type = meal_atom(meal),
        slot_type != nil,
        user_id <- eaters do
      {Week.date_for(week_start, day), slot_type, user_id}
    end
  end

  defp panel_summary(panel) do
    meals =
      Enum.reduce(Week.days(), 0, fn day, acc ->
        acc +
          MapSet.size(Map.get(panel.days, day, MapSet.new())) * max(MapSet.size(panel.eaters), 1)
      end)

    skipped_days =
      Enum.count(Week.days(), &(MapSet.size(Map.get(panel.days, &1, MapSet.new())) == 0))

    %{meals: meals, skipped_days: skipped_days}
  end

  defp meal_atom(meal) when meal in @meals,
    do: Enum.find(Week.slot_types(), &(Atom.to_string(&1) == meal))

  defp meal_atom(_meal), do: nil

  defp leftover_atom("cook_own"), do: :cook_own
  defp leftover_atom(_), do: :eat_leftovers

  # ---------------------------------------------------------------------------
  # Writes (current week)
  # ---------------------------------------------------------------------------

  defp save_slot(socket, user, params) do
    with %Slot{} = slot <- WeekPlans.get_slot(parse_id(params["id"])),
         :ok <- WeekPlans.authorize_slot_edit(slot, user) do
      had_proposal? = not is_nil(socket.assigns.proposal)

      case WeekPlans.update_slot(slot, slot_attrs(params)) do
        {:ok, _updated} ->
          {:noreply,
           socket
           |> assign(:proposal, nil)
           |> assign(:proposal_recipes, %{})
           |> close_editor()
           |> load_week()
           |> sync_shopping()
           |> put_flash(:info, slot_updated_message(had_proposal?))}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply,
           socket
           |> assign(:slot_nonce, socket.assigns.slot_nonce + 1)
           |> put_flash(:error, slot_error_message(changeset))}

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

  # The drawer closes on the client only after the save succeeded.
  defp close_editor(socket) do
    socket
    |> assign(:editing_slot, nil)
    |> push_event("slot-saved", %{})
  end

  defp propose_plan(socket, user) do
    case Planner.propose(socket.assigns.week_plan, show_nutrition: user.show_nutrition) do
      {:ok, proposal} ->
        recipes =
          proposal.selection.proposed_slots
          |> Enum.map(& &1.recipe_id)
          |> RecipesApi.get_recipes()

        {:noreply,
         socket
         |> assign(:proposal, proposal)
         |> assign(:proposal_recipes, recipes)
         |> put_flash(:info, "Proposal ready. Review it before applying.")}

      {:error, :no_candidates} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "No recipes are available to plan with. Add recipes or review their tags first."
         )}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not build a proposal for this week.")}
    end
  end

  defp apply_proposal(socket, user) do
    case socket.assigns.proposal do
      nil ->
        {:noreply, put_flash(socket, :error, "Generate a proposal first.")}

      proposal ->
        case Planner.apply(socket.assigns.week_plan, proposal, user) do
          {:ok, _count} ->
            {:noreply,
             socket
             |> assign(:proposal, nil)
             |> assign(:proposal_recipes, %{})
             |> load_week()
             |> sync_shopping()
             |> put_flash(:info, "Proposal applied. Review the waste panel before approving.")}

          {:error, :plan_mismatch} ->
            {:noreply, put_flash(socket, :error, "That proposal belongs to another week.")}

          {:error, :foreign_slot} ->
            {:noreply, put_flash(socket, :error, "The plan changed. Generate a new proposal.")}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, "Could not apply that proposal.")}
        end
    end
  end

  defp acknowledge_waste(socket, user, fingerprint, reason) do
    case Planner.acknowledge_waste(socket.assigns.week_plan, fingerprint, user, reason) do
      {:ok, _acknowledgement} ->
        {:noreply,
         socket
         |> load_week()
         |> put_flash(:info, "Waste row accepted. Approval re-checks the live audit.")}

      {:error, :reason_required} ->
        {:noreply, put_flash(socket, :error, "A reason is required to accept a waste row.")}

      {:error, :not_blocking} ->
        {:noreply,
         socket
         |> load_week()
         |> put_flash(:error, "That row is no longer blocking. The panel was refreshed.")}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Sign in to continue.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not record that acknowledgement.")}
    end
  end

  defp approve_plan(socket, user) do
    plan = socket.assigns.week_plan

    if WeekPlans.readiness_blockers(plan) == [] and Planner.approval_blockers(plan) == [] do
      case Planner.approve(plan, user) do
        {:ok, _approved} ->
          {:noreply,
           socket
           |> load_week()
           |> sync_shopping()
           |> put_flash(:info, "Plan approved. The shopping list includes its core ingredients.")}

        {:error, {:blocked, _blockers}} ->
          {:noreply,
           socket
           |> load_week()
           |> put_flash(:error, "The plan is not approvable. Resolve the gate first.")}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, "Could not approve this plan.")}
      end
    else
      {:noreply,
       socket
       |> load_week()
       |> put_flash(
         :error,
         "Approval is blocked. Resolve slot readiness and the waste panel first."
       )}
    end
  end

  defp unapprove_plan(socket, user) do
    case Planner.unapprove(socket.assigns.week_plan, user) do
      {:ok, _plan} ->
        {:noreply,
         socket
         |> load_week()
         |> sync_shopping()
         |> put_flash(:info, "Approval cleared. The plan is a draft again.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not clear the approval.")}
    end
  end

  defp show_narrative(socket, user) do
    case Narrative.render(socket.assigns.week_plan, show_nutrition: user.show_nutrition) do
      {:ok, narrative} -> {:noreply, assign(socket, :narrative, narrative)}
      {:error, :not_found} -> {:noreply, put_flash(socket, :error, "That plan no longer exists.")}
    end
  end

  defp sync_shopping(socket) do
    case socket.assigns.week_plan do
      %{id: id} ->
        case ShoppingList.sync_for_plan(id) do
          {:ok, _stats} ->
            socket

          {:error, _reason} ->
            put_flash(
              socket,
              :error,
              "The change was saved, but the shopping list could not be refreshed."
            )
        end

      _other ->
        socket
    end
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp proposed_slots(%{selection: %{proposed_slots: slots}}) do
    slots
    |> Enum.filter(&(&1.source == :planned and not is_nil(&1.recipe_id)))
    |> Enum.sort_by(&{Date.to_iso8601(&1.date), Week.meal_index(&1.slot_type), &1.user_id})
  end

  defp proposal_audit_summary(%{audit: audit}) do
    "#{audit.waste_g} g perishable waste, #{audit.surplus_portions} surplus portion(s)"
  end

  defp leftover_candidates(slots, slot) do
    Enum.filter(slots, fn candidate ->
      candidate.id != slot.id and candidate.source != :skip and
        earlier_than?(candidate, slot)
    end)
  end

  defp earlier_than?(candidate, slot) do
    case Date.compare(candidate.date, slot.date) do
      :lt -> true
      :eq -> Week.meal_index(candidate.slot_type) <= Week.meal_index(slot.slot_type)
      :gt -> false
    end
  end

  defp leftover_label(slot, users_by_id) do
    "#{eater_name(slot, users_by_id)} · #{Calendar.strftime(slot.date, "%a")} · #{Week.slot_label(slot.slot_type)}"
  end

  defp eater_name(%Slot{user_id: user_id}, users_by_id), do: user_name(user_id, users_by_id)
  defp user_name(nil, _users_by_id), do: "A household member"

  defp user_name(user_id, users_by_id) do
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

  defp day_count(meals),
    do: Enum.reduce(meals, 0, fn {_type, slots}, acc -> acc + length(slots) end)

  defp source_label(:planned), do: "Cook it"
  defp source_label(:leftover), do: "Leftovers"
  defp source_label(:skip), do: "Skip"
  defp source_label(source), do: to_string(source)

  defp waste_kind_label(:perishable_partial), do: "Unused perishable"
  defp waste_kind_label(:batch_surplus), do: "Extra portions"
  defp waste_kind_label(:overbooked_leftovers), do: "Not enough portions"
  defp waste_kind_label(:unknown_quantity), do: "Weight unknown"
  defp waste_kind_label(kind), do: to_string(kind)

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

  defp integer(nil), do: nil
  defp integer(""), do: nil

  defp integer(value) do
    case Integer.parse(to_string(value)) do
      {number, ""} -> number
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

  defp slot_attrs(params) do
    %{
      cook_user_id: parse_id_or_nil(params["cook_user_id"]),
      source: params["source"],
      leftover_of_slot_id: parse_id_or_nil(params["leftover_of_slot_id"]),
      batch_size: parse_id(params["batch_size"]),
      override_notes: blank_to_nil(params["override_notes"])
    }
  end

  defp slot_error_message(%Ecto.Changeset{} = changeset) do
    Enum.map_join(changeset.errors, ", ", fn {field, {message, _opts}} ->
      "#{field} #{message}"
    end)
  end

  defp slot_updated_message(true),
    do: "Slot updated. The pending proposal was discarded because the week changed."

  defp slot_updated_message(false), do: "Slot updated."

  defp unauthenticated(socket), do: {:noreply, put_flash(socket, :error, "Sign in to continue.")}
end

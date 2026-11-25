defmodule MiseWeb.PlanLive do
  @moduledoc """
  One week's slot grid plus the planner surface.

  Three separate concerns share this page:

    * **Slot editing.** Both partners co-plan the household week, but a slot
      stays under the control of the people it concerns:
      `Mise.WeekPlans.authorize_slot_edit/2` allows the eater, the assigned
      cook, or an administrator.
    * **Planning.** *Plan this week* asks `Mise.Planner` for a deterministic
      selection, previews the slot titles, and applies it through the
      week-plan boundary. The candidate pool is internal data and is never
      rendered.
    * **Approval.** The waste panel shows blocking perishable partials and batch
      surplus with per-row acknowledgement forms. Approval stays disabled until
      both `Mise.WeekPlans.readiness_blockers/1` and
      `Mise.Planner.approval_blockers/1` are empty, and any slot edit revokes a
      persisted approval. The shopping list is reconciled after each change.

  The week summary is the only rendered model output on the page; it comes from
  `Mise.Planner.Narrative.render/2` with the fresh viewer's `show_nutrition`.
  A display-flag change clears it, so stale nutrition text cannot stay on
  screen. Nothing else model-generated is rendered.

  Every write re-authorizes against the database (`MiseWeb.LiveAuth`). The
  disconnected mount performs no query.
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
      |> assign(:readiness, [])
      |> assign(:audit, nil)
      |> assign(:blockers_count, 0)
      |> assign(:approved_by, nil)
      |> assign(:proposal, nil)
      |> assign(:proposal_recipes, %{})
      |> assign(:narrative, nil)
      |> assign(:show_nutrition, socket.assigns.current_user.show_nutrition)

    if connected?(socket) do
      Mise.Planning.subscribe(socket.assigns.current_user.id)
      {:ok, load_household(socket)}
    else
      {:ok, socket}
    end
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
  def handle_info(:nutrition_changed, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} ->
        # The summary was rendered with the old flag; drop it rather than leave
        # possible nutrition text from an opted-in state on screen.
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

  def handle_event(
        "acknowledge_waste",
        %{"waste" => %{"fingerprint" => fingerprint, "reason" => reason}},
        socket
      ) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> acknowledge_waste(socket, user, fingerprint, reason)
      {:error, _} -> unauthenticated(socket)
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

  def handle_event(_event, _params, socket), do: {:noreply, socket}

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
        <div class="flex gap-2">
          <.link navigate={~p"/shopping"} class="btn btn-ghost btn-sm">Shopping list</.link>
          <.link navigate={~p"/plans"} class="btn btn-ghost btn-sm">All weeks</.link>
        </div>
      </header>

      <.approval_panel
        :if={@week_plan}
        week_plan={@week_plan}
        approved_by={@approved_by}
        blockers_count={@blockers_count}
      />

      <.planner_panel
        :if={@week_plan}
        proposal={@proposal}
        proposal_recipes={@proposal_recipes}
        users_by_id={@users_by_id}
      />

      <.waste_panel :if={@audit} audit={@audit} users_by_id={@users_by_id} />

      <.narrative_panel :if={@week_plan} narrative={@narrative} />

      <section
        :if={@readiness != []}
        class="card border border-warning/50 bg-warning/10 p-4 space-y-1"
      >
        <p class="text-sm font-semibold">Slots still needing detail</p>
        <p :for={{slot, reason} <- @readiness} class="text-sm">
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
  # Panels
  # ---------------------------------------------------------------------------

  attr :week_plan, :map, required: true
  attr :approved_by, :any, default: nil
  attr :blockers_count, :integer, required: true

  defp approval_panel(assigns) do
    ~H"""
    <section class="card border border-base-300 bg-base-100 p-4">
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div class="space-y-1">
          <h2 class="font-semibold">Approval</h2>
          <p :if={@week_plan.approved_at} class="text-sm">
            Approved by {@approved_by && @approved_by.display_name} on {Calendar.strftime(
              @week_plan.approved_at,
              "%d %b %Y"
            )}.
            Any slot edit clears this approval and refreshes the shopping list.
          </p>
          <p :if={!@week_plan.approved_at} class="text-sm opacity-70">
            This plan is a draft. Approval unlocks the plan-generated shopping list.
          </p>
          <p :if={!@week_plan.approved_at and @blockers_count > 0} class="text-sm text-warning">
            {@blockers_count} blocking item(s) remain: slot readiness and the waste panel must both be clear.
          </p>
        </div>

        <div class="flex gap-2">
          <button
            :if={!@week_plan.approved_at}
            type="button"
            phx-click="approve_plan"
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
    </section>
    """
  end

  attr :proposal, :any, default: nil
  attr :proposal_recipes, :map, required: true
  attr :users_by_id, :map, required: true

  defp planner_panel(assigns) do
    ~H"""
    <section class="card border border-base-300 bg-base-100 p-4 space-y-3">
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div class="space-y-1">
          <h2 class="font-semibold">Plan this week</h2>
          <p class="text-sm opacity-70">
            The solver fills every open meal with one recipe per cook event,
            minimizing perishable waste. It never calls the model for selection.
          </p>
        </div>
        <button type="button" phx-click="propose_plan" class="btn btn-primary btn-sm">
          Plan this week
        </button>
      </div>

      <div :if={@proposal} class="space-y-3 rounded-box bg-base-200 p-3">
        <div>
          <p class="text-sm font-medium">Proposed selection</p>
          <p class="text-xs opacity-70">
            {length(proposed_slots(@proposal))} cook event(s) · {proposal_audit_summary(@proposal)}
          </p>
        </div>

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
          <button type="button" phx-click="apply_proposal" class="btn btn-primary btn-sm">
            Apply proposal
          </button>
          <button type="button" phx-click="discard_proposal" class="btn btn-ghost btn-sm">
            Discard
          </button>
        </div>
      </div>
    </section>
    """
  end

  attr :audit, :map, required: true
  attr :users_by_id, :map, required: true

  defp waste_panel(assigns) do
    ~H"""
    <section class="card border border-base-300 bg-base-100 p-4 space-y-3">
      <div>
        <h2 class="font-semibold">Waste panel</h2>
        <p :if={@audit.entries == []} class="text-sm opacity-70">
          Nothing to review — every perishable purchase is used fully and every
          batch portion has an eater.
        </p>
        <p :if={@audit.entries != []} class="text-sm opacity-70">
          {@audit.waste_g} g perishable waste · {@audit.surplus_portions} unclaimed portion(s).
          Blocking rows must be fixed or accepted with a reason before approval.
        </p>
      </div>

      <div
        :for={entry <- @audit.entries}
        id={"waste-#{entry.fingerprint}"}
        class="space-y-2 rounded-box bg-base-200 p-3"
      >
        <div class="flex flex-wrap items-start justify-between gap-2">
          <div>
            <p class="text-sm font-medium">
              {waste_kind_label(entry.kind)} · {entry.ingredient_name || "batch"}
            </p>
            <p class="text-xs opacity-70">{entry.message}</p>
            <p :if={entry.acknowledged?} class="text-xs text-success">
              Accepted by {user_name(entry.acknowledged_by, @users_by_id)}: {entry.acknowledgement_reason}
            </p>
            <p :if={!entry.blocking?} class="text-xs opacity-70">
              Warning only; it does not block approval.
            </p>
          </div>
        </div>

        <form
          :if={entry.blocking? and not entry.acknowledged?}
          id={"ack-#{entry.fingerprint}"}
          phx-submit="acknowledge_waste"
          class="flex flex-wrap items-end gap-2"
        >
          <input type="hidden" name="waste[fingerprint]" value={entry.fingerprint} />
          <label class="form-control flex-1">
            <span class="label-text text-xs">Reason for accepting</span>
            <input
              type="text"
              name="waste[reason]"
              required
              maxlength="300"
              placeholder="e.g. using the rest for Tuesday lunch"
              class="input input-bordered input-sm"
            />
          </label>
          <button type="submit" class="btn btn-sm">Accept</button>
        </form>
      </div>
    </section>
    """
  end

  attr :narrative, :any, default: nil

  defp narrative_panel(assigns) do
    ~H"""
    <section class="card border border-base-300 bg-base-100 p-4 space-y-3">
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div class="space-y-1">
          <h2 class="font-semibold">Week summary</h2>
          <p class="text-sm opacity-70">
            Whole portions and cooked weights (or “weight unknown”). Nutrition
            content is hidden for viewers who have not opted in.
          </p>
        </div>
        <button type="button" phx-click="show_narrative" class="btn btn-ghost btn-sm">
          Show summary
        </button>
      </div>

      <div :if={@narrative} class="space-y-2 rounded-box bg-base-200 p-3">
        <p class="text-sm font-medium">{@narrative.summary}</p>
        <p :for={day <- @narrative.days} class="text-sm">
          <span class="font-medium">{day["day"]}:</span> {day["text"]}
        </p>
        <p :if={@narrative.source == :fallback} class="text-xs opacity-60">
          Rendered from the plan facts.
        </p>
      </div>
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

  defp reload(socket) do
    socket = load_household(socket)

    case socket.assigns.week_start do
      nil -> socket
      _week_start -> load_week(socket)
    end
  end

  # ---------------------------------------------------------------------------
  # Writes
  # ---------------------------------------------------------------------------

  defp save_slot(socket, user, params) do
    with %Slot{} = slot <- WeekPlans.get_slot(parse_id(params["id"])),
         :ok <- WeekPlans.authorize_slot_edit(slot, user) do
      had_proposal? = not is_nil(socket.assigns.proposal)

      case WeekPlans.update_slot(slot, slot_attrs(params)) do
        {:ok, _updated} ->
          socket =
            socket
            |> assign(:proposal, nil)
            |> assign(:proposal_recipes, %{})
            |> reload()
            |> sync_shopping()
            |> put_flash(:info, slot_updated_message(had_proposal?))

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
           "No recipes are available to plan with. Add recipes or review their roles first."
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
            socket =
              socket
              |> assign(:proposal, nil)
              |> assign(:proposal_recipes, %{})
              |> reload()
              |> sync_shopping()
              |> put_flash(:info, "Proposal applied. Review the waste panel before approving.")

            {:noreply, socket}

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
         |> reload()
         |> put_flash(:info, "Waste row accepted. Approval re-checks the live audit.")}

      {:error, :reason_required} ->
        {:noreply, put_flash(socket, :error, "A reason is required to accept a waste row.")}

      {:error, :not_blocking} ->
        {:noreply,
         socket
         |> reload()
         |> put_flash(:error, "That row is no longer blocking. The panel was refreshed.")}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Sign in to continue.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not record that acknowledgement.")}
    end
  end

  defp approve_plan(socket, user) do
    plan = socket.assigns.week_plan
    readiness = WeekPlans.readiness_blockers(plan)
    blockers = Planner.approval_blockers(plan)

    if readiness == [] and blockers == [] do
      case Planner.approve(plan, user) do
        {:ok, _approved} ->
          {:noreply,
           socket
           |> reload()
           |> sync_shopping()
           |> put_flash(
             :info,
             "Plan approved. The shopping list now includes its core ingredients."
           )}

        {:error, {:blocked, _blockers}} ->
          {:noreply,
           socket
           |> reload()
           |> put_flash(:error, "The plan is not approvable. Resolve the gate first.")}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, "Could not approve this plan.")}
      end
    else
      {:noreply,
       socket
       |> reload()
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
         |> reload()
         |> sync_shopping()
         |> put_flash(:info, "Approval cleared. The plan is a draft again.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not clear the approval.")}
    end
  end

  defp show_narrative(socket, user) do
    case Narrative.render(socket.assigns.week_plan, show_nutrition: user.show_nutrition) do
      {:ok, narrative} ->
        {:noreply, assign(socket, :narrative, narrative)}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "That plan no longer exists.")}
    end
  end

  # The shopping list is a derived projection of approval state. Every path on
  # this page that can change slots or approval reconciles it here.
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
        Date.compare(candidate.date, slot.date) != :gt
    end)
  end

  defp leftover_label(slot, users_by_id) do
    "#{eater_name(slot, users_by_id)} · #{Calendar.strftime(slot.date, "%a")} · #{Week.slot_label(slot.slot_type)}"
  end

  defp eater_name(%Slot{user_id: user_id}, users_by_id) do
    user_name(user_id, users_by_id)
  end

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

  defp source_label(:planned), do: "Cook it"
  defp source_label(:leftover), do: "Leftovers"
  defp source_label(:skip), do: "Skip"

  defp blocker_reason(:no_cook), do: "no cook assigned"
  defp blocker_reason(:no_recipe), do: "no recipe assigned"
  defp blocker_reason(:no_leftover_source), do: "leftover source is missing"
  defp blocker_reason(:leftover_source_without_recipe), do: "leftover source has no recipe"
  defp blocker_reason(reason), do: to_string(reason)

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

  defp unauthenticated(socket) do
    {:noreply, put_flash(socket, :error, "Sign in to continue.")}
  end
end

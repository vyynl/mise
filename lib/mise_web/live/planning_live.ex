defmodule MiseWeb.PlanningLive do
  @moduledoc """
  The planning profile screen: skill, availability, time budgets, variety
  tunables, optional goals, and preference-statement capture.

  Two rules shape this screen:

    * **Goals are nutrition data.** The whole goals block is absent for a user
      with `show_nutrition: false`, and its fields are not read from the form
      either, a hidden input is still an input.
    * **The statement is approval-only.** Composing a draft writes nothing; the
      frozen statement appears only after the owner presses *Approve & freeze*.

  Every write handler re-authorizes against the database (`MiseWeb.LiveAuth`)
  and checks that the profile belongs to the signed-in user.
  """

  use MiseWeb, :live_view

  alias Mise.Accounts
  alias Mise.Planning
  alias Mise.Planning.{CuisineCaps, FallbackMeal, Profile, TimeBudgets, VarietyTunables}
  alias Mise.Week

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Configure")
      |> assign(:active, :configure)
      |> assign(:members, [socket.assigns.current_user])
      |> assign(:selected_user_id, socket.assigns.current_user.id)
      |> assign(:selected_user, socket.assigns.current_user)
      |> assign(:section, "cooking")
      |> assign(:fallbacks, default_fallbacks())
      |> assign(:show_nutrition, socket.assigns.current_user.show_nutrition)
      |> assign(:errors, [])
      |> assign(:draft, nil)
      |> assign(:has_profile, false)
      |> assign(:current_statement, nil)
      |> assign(:current_statement_body, nil)
      |> assign(:statement_count, 0)
      |> assign_form(default_form_state())

    if connected?(socket) do
      Planning.subscribe(socket.assigns.current_user.id)
      {:ok, load(socket)}
    else
      {:ok, socket}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case params["section"] do
      section when is_binary(section) ->
        if section in Enum.map(section_tabs(), &elem(&1, 0)) do
          {:noreply, assign(socket, :section, section)}
        else
          {:noreply, socket}
        end

      _other ->
        {:noreply, socket}
    end
  end

  @impl true
  def handle_info(:nutrition_changed, socket) do
    {:noreply, load(socket)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("save_profile", params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} ->
        save_profile(socket, user, params)

      {:error, _} ->
        unauthenticated(socket)
    end
  end

  def handle_event("section", %{"section" => section}, socket) do
    if section in Enum.map(section_tabs(), &elem(&1, 0)) do
      {:noreply, assign(socket, :section, section)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("select_member", %{"user_id" => user_id}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, actor} -> select_member(socket, actor, user_id)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("save_fallback", %{"fallback" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> save_fallbacks(socket, user, params)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("compose_statement", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> compose_statement(socket, user)
      {:error, _} -> unauthenticated(socket)
    end
  end

  def handle_event("approve_statement", %{"statement" => %{"body" => body}}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> approve_statement(socket, user, body)
      {:error, _} -> unauthenticated(socket)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={:configure}>
      <.page_header>
        Configure
        <:subtitle>
          Planning defaults, security, and account preferences. Weekly deviations
          live on the week plan, never here.
        </:subtitle>
        <:actions>
          <.link navigate={~p"/plans"} class="btn btn-ghost btn-sm">
            <.icon name="hero-calendar-days" class="size-4" /> Week plans
          </.link>
        </:actions>
      </.page_header>

      <.configure_tabs section={:planning} />

      <form
        id="member-switcher"
        phx-change="select_member"
        class="mt-4 flex flex-wrap items-center gap-2 text-sm"
      >
        <label for="member-select" class="font-medium">Household member</label>
        <select id="member-select" name="user_id" class="select select-bordered select-sm">
          <option
            :for={member <- @members}
            value={member.id}
            selected={member.id == @selected_user.id}
          >
            {member.display_name}
          </option>
        </select>
        <span :if={@selected_user.id != @current_user.id} class="text-xs muted">
          Editing another member's profile
        </span>
      </form>

      <p :for={message <- @errors} class="mt-4 rounded-field bg-error/10 p-3 text-sm text-error">
        {message}
      </p>

      <.section_tabs section={@section} />

      <form id="planning-profile" phx-submit="save_profile" class="mt-4 space-y-4">
        <.section_card class={@section != "cooking" && "hidden"} title="Cooking">
          <div class="grid gap-4 sm:grid-cols-2">
            <.field for="profile-skill" label="Skill level">
              <select
                id="profile-skill"
                name="profile[skill_level]"
                class="select select-bordered w-full"
              >
                <option
                  :for={level <- Profile.skill_range()}
                  value={level}
                  selected={to_string(level) == to_string(@form.skill_level)}
                >
                  {level} · {skill_label(level)}
                </option>
              </select>
            </.field>
            <.field for="profile-leftovers" label="Leftovers">
              <select
                id="profile-leftovers"
                name="profile[leftover_preference]"
                class="select select-bordered w-full"
              >
                <option value="eat_leftovers" selected={@form.leftover_preference == "eat_leftovers"}>
                  Happy to eat leftovers
                </option>
                <option value="cook_own" selected={@form.leftover_preference == "cook_own"}>
                  Prefer cooking fresh
                </option>
              </select>
            </.field>
          </div>
        </.section_card>

        <.section_card
          class={@section != "availability" && "hidden"}
          title="Default Availability"
          subtitle="Which meals do you normally eat at home, and how much hands-on dinner cooking time is realistic? Week-specific changes live on the week plan."
        >
          <p class="mb-3 text-sm muted">
            Snacks are off by default. Check a weekday's Snacks box to let the
            planner generate a snack slot that day. Active cook minutes apply to
            dinner only.
          </p>
          <div class="table-wrap">
            <table class="availability-table table table-sm table-fixed w-full min-w-[34rem]">
              <caption class="sr-only">Meals and cooking time by weekday</caption>
              <colgroup>
                <col class="w-[18%]" />
                <col :for={_ <- Week.slot_types()} class="w-[15%]" />
                <col class="w-[22%]" />
              </colgroup>
              <thead>
                <tr>
                  <th scope="col">Day</th>
                  <th :for={slot <- Week.slot_types()} scope="col" class="text-center">
                    {Week.slot_label(slot)}
                  </th>
                  <th scope="col">Dinner active cook minutes</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={day <- Week.days()}>
                  <th scope="row" class="font-medium">{Week.day_long_label(day)}</th>
                  <td :for={slot <- Week.slot_types()} class="text-center">
                    <input
                      type="checkbox"
                      class="checkbox checkbox-sm"
                      aria-label={"#{Week.day_long_label(day)} #{Week.slot_label(slot)}"}
                      name={"availability[#{day}][#{slot}]"}
                      value="true"
                      checked={Atom.to_string(slot) in Map.get(@form.availability, day, [])}
                    />
                  </td>
                  <td>
                    <input
                      type="number"
                      min="0"
                      max="600"
                      step="5"
                      aria-label={"#{Week.day_long_label(day)} dinner active cooking minutes"}
                      class="input input-bordered input-sm w-24"
                      name={"time_budget[#{day}]"}
                      value={Map.get(@form.time_budget_minutes, day)}
                    />
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </.section_card>

        <.section_card
          class={@section != "variety" && "hidden"}
          title="Variety"
          subtitle="Per meal type. Cuisine caps use Thai: 2, Indian: 1; leave empty for no cap."
        >
          <div
            :for={meal_type <- VarietyTunables.meal_types()}
            class="space-y-3 border-b border-base-200 py-3 last:border-0"
          >
            <h3 class="font-display text-base font-semibold">{Week.slot_label(meal_type)}</h3>
            <div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
              <.field for={"tunable-#{meal_type}-repeat"} label="No repeat within (days)">
                <input
                  id={"tunable-#{meal_type}-repeat"}
                  type="number"
                  min="0"
                  max="30"
                  class="input input-bordered w-full"
                  name={"tunables[#{meal_type}][non_repeat_window_days]"}
                  value={tunable(assigns, meal_type).non_repeat_window_days}
                />
              </.field>
              <.field for={"tunable-#{meal_type}-protein"} label="Min protein variety">
                <input
                  id={"tunable-#{meal_type}-protein"}
                  type="number"
                  min="0"
                  max="10"
                  class="input input-bordered w-full"
                  name={"tunables[#{meal_type}][protein_variety_min]"}
                  value={tunable(assigns, meal_type).protein_variety_min}
                />
              </.field>
              <.field for={"tunable-#{meal_type}-soup"} label="Max soups / month">
                <input
                  id={"tunable-#{meal_type}-soup"}
                  type="number"
                  min="0"
                  max="31"
                  class="input input-bordered w-full"
                  name={"tunables[#{meal_type}][soup_max_per_month]"}
                  value={tunable(assigns, meal_type).soup_max_per_month}
                />
              </.field>
              <.field for={"tunable-#{meal_type}-cuisine"} label="Cuisine caps">
                <input
                  id={"tunable-#{meal_type}-cuisine"}
                  type="text"
                  class="input input-bordered w-full"
                  name={"tunables[#{meal_type}][cuisine_max_per_week]"}
                  value={CuisineCaps.format(tunable(assigns, meal_type).cuisine_max_per_week)}
                />
              </.field>
            </div>
            <.checkbox_field
              id={"tunable-#{meal_type}-batch"}
              name={"tunables[#{meal_type}][batch_ok]"}
              label="Batch cooking is fine"
              checked={tunable(assigns, meal_type).batch_ok}
            />
          </div>
        </.section_card>

        <section
          :if={@show_nutrition}
          class={["space-y-4", @section != "goals" && "hidden"]}
          aria-labelledby="goals-heading"
        >
          <.section_card
            title="Goals (optional)"
            subtitle="Used by the planner only when enabled. Hidden whenever nutrition display is off."
          >
            <.checkbox_field
              id="profile-goals-opt-in"
              name="profile[goals_opt_in]"
              label="Use macro targets when planning my meals"
              checked={@form.goals_opt_in}
            />
            <div class="mt-4 space-y-2">
              <h3 class="font-display text-base font-semibold">Estimate from body metrics</h3>
              <p class="text-xs muted">
                Used when fewer than four manual targets are set.
              </p>
              <div class="grid gap-3 sm:grid-cols-3">
                <.field for="profile-goal" label="Goal (for the estimate)">
                  <select id="profile-goal" name="profile[goal]" class="select select-bordered w-full">
                    <option value="" selected={@form.goal in [nil, ""]}>-</option>
                    <option
                      :for={goal <- Profile.goal_values()}
                      value={goal}
                      selected={to_string(goal) == to_string(@form.goal)}
                    >
                      {goal}
                    </option>
                  </select>
                </.field>
                <.field for="profile-sex" label="Sex (for the baseline estimate)">
                  <select id="profile-sex" name="profile[sex]" class="select select-bordered w-full">
                    <option value="" selected={@form.sex in [nil, ""]}>-</option>
                    <option
                      :for={sex <- Profile.sex_values()}
                      value={sex}
                      selected={to_string(sex) == to_string(@form.sex)}
                    >
                      {sex}
                    </option>
                  </select>
                </.field>
                <.field for="profile-age" label="Age">
                  <input
                    id="profile-age"
                    type="number"
                    min="13"
                    max="120"
                    class="input input-bordered w-full"
                    name="profile[age]"
                    value={@form.age}
                  />
                </.field>
                <.field for="profile-height" label="Height (cm)">
                  <input
                    id="profile-height"
                    type="number"
                    step="0.1"
                    class="input input-bordered w-full"
                    name="profile[height_cm]"
                    value={@form.height_cm}
                  />
                </.field>
                <.field for="profile-weight" label="Weight (kg)">
                  <input
                    id="profile-weight"
                    type="number"
                    step="0.1"
                    class="input input-bordered w-full"
                    name="profile[weight_kg]"
                    value={@form.weight_kg}
                  />
                </.field>
              </div>
            </div>

            <div class="mt-6 space-y-2 border-t border-base-200 pt-4">
              <h3 class="font-display text-base font-semibold">Daily target ranges</h3>
              <p class="text-xs muted">
                Set ranges or target centers; the planner aims inside each range.
                Strictness widens or narrows the range when only centers are set.
              </p>
              <.field for="profile-strictness" label="Adherence strictness">
                <select
                  id="profile-strictness"
                  name="profile[strictness]"
                  class="select select-bordered w-full"
                >
                  <option
                    :for={value <- Profile.strictness_values()}
                    value={value}
                    selected={to_string(@form.strictness) == to_string(value)}
                  >
                    {value}
                  </option>
                </select>
              </.field>
              <div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
                <.field for="profile-kcal-min" label="Calories min (kcal)">
                  <input
                    id="profile-kcal-min"
                    type="number"
                    min="0"
                    step="1"
                    class="input input-bordered w-full"
                    name="profile[kcal_min]"
                    value={@form.kcal_min}
                  />
                </.field>
                <.field for="profile-kcal-max" label="Calories max (kcal)">
                  <input
                    id="profile-kcal-max"
                    type="number"
                    min="0"
                    step="1"
                    class="input input-bordered w-full"
                    name="profile[kcal_max]"
                    value={@form.kcal_max}
                  />
                </.field>
                <.field for="profile-protein-min" label="Protein min (g)">
                  <input
                    id="profile-protein-min"
                    type="number"
                    min="0"
                    step="0.1"
                    class="input input-bordered w-full"
                    name="profile[protein_min_g]"
                    value={@form.protein_min_g}
                  />
                </.field>
                <.field for="profile-protein-max" label="Protein max (g)">
                  <input
                    id="profile-protein-max"
                    type="number"
                    min="0"
                    step="0.1"
                    class="input input-bordered w-full"
                    name="profile[protein_max_g]"
                    value={@form.protein_max_g}
                  />
                </.field>
                <.field for="profile-carbs-min" label="Carbs min (g)">
                  <input
                    id="profile-carbs-min"
                    type="number"
                    min="0"
                    step="0.1"
                    class="input input-bordered w-full"
                    name="profile[carbs_min_g]"
                    value={@form.carbs_min_g}
                  />
                </.field>
                <.field for="profile-carbs-max" label="Carbs max (g)">
                  <input
                    id="profile-carbs-max"
                    type="number"
                    min="0"
                    step="0.1"
                    class="input input-bordered w-full"
                    name="profile[carbs_max_g]"
                    value={@form.carbs_max_g}
                  />
                </.field>
                <.field for="profile-fat-min" label="Fat min (g)">
                  <input
                    id="profile-fat-min"
                    type="number"
                    min="0"
                    step="0.1"
                    class="input input-bordered w-full"
                    name="profile[fat_min_g]"
                    value={@form.fat_min_g}
                  />
                </.field>
                <.field for="profile-fat-max" label="Fat max (g)">
                  <input
                    id="profile-fat-max"
                    type="number"
                    min="0"
                    step="0.1"
                    class="input input-bordered w-full"
                    name="profile[fat_max_g]"
                    value={@form.fat_max_g}
                  />
                </.field>
              </div>
              <div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
                <.field for="profile-target-kcal" label="Daily calories (kcal)">
                  <input
                    id="profile-target-kcal"
                    type="number"
                    min="0"
                    step="1"
                    class="input input-bordered w-full"
                    name="profile[target_kcal]"
                    value={@form.target_kcal}
                  />
                </.field>
                <.field for="profile-target-protein" label="Protein (g)">
                  <input
                    id="profile-target-protein"
                    type="number"
                    min="0"
                    step="0.1"
                    class="input input-bordered w-full"
                    name="profile[target_protein_g]"
                    value={@form.target_protein_g}
                  />
                </.field>
                <.field for="profile-target-carbs" label="Carbs (g)">
                  <input
                    id="profile-target-carbs"
                    type="number"
                    min="0"
                    step="0.1"
                    class="input input-bordered w-full"
                    name="profile[target_carbs_g]"
                    value={@form.target_carbs_g}
                  />
                </.field>
                <.field for="profile-target-fat" label="Fat (g)">
                  <input
                    id="profile-target-fat"
                    type="number"
                    min="0"
                    step="0.1"
                    class="input input-bordered w-full"
                    name="profile[target_fat_g]"
                    value={@form.target_fat_g}
                  />
                </.field>
              </div>
            </div>
          </.section_card>
        </section>

        <section
          :if={@section == "goals" and not @show_nutrition}
          class="index-card p-5 text-sm muted"
        >
          Nutrition display is off, so goal fields are not loaded or shown here.
          The planner still uses any goals you enabled earlier, silently.
        </section>

        <div :if={@section != "assumed"} class="action-bar flex items-center justify-end gap-2 p-3">
          <button type="submit" class="btn btn-primary" phx-disable-with="Saving…">Save settings</button>
        </div>
      </form>

      <.section_card
        :if={@show_nutrition}
        class={@section != "assumed" && "hidden"}
        title="Assumed meals"
        subtitle="What you typically eat when a meal is not planned. One row per meal type, every day."
      >
        <p class="mb-4 text-sm muted">
          Breakfast, lunch and dinner count on days when that meal is skipped or
          absent. Snacks count only on days with no planned snack, so a real snack
          replaces the buffer instead of adding to it. These values are used by the
          planner and shown only here.
        </p>

        <form id="fallback-meals" phx-submit="save_fallback" class="space-y-4">
          <div
            :for={meal_type <- Mise.Planning.FallbackMeal.meal_types()}
            class="space-y-3 border-b border-base-200 pb-4 last:border-0"
          >
            <div class="flex flex-wrap items-center justify-between gap-2">
              <h3 class="font-display text-base font-semibold">{fallback_label(meal_type)}</h3>
              <.checkbox_field
                id={"fallback-#{meal_type}-enabled"}
                name={"fallback[#{meal_type}][enabled]"}
                label="Use this assumed meal"
                checked={fallback(@fallbacks, meal_type).enabled}
              />
            </div>
            <div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-5">
              <.field for={"fallback-#{meal_type}-name"} label="Name">
                <input
                  id={"fallback-#{meal_type}-name"}
                  type="text"
                  name={"fallback[#{meal_type}][name]"}
                  value={fallback(@fallbacks, meal_type).name}
                  placeholder="e.g. protein shake"
                  maxlength="120"
                  class="input input-bordered w-full"
                />
              </.field>
              <.field for={"fallback-#{meal_type}-kcal"} label="kcal">
                <input
                  id={"fallback-#{meal_type}-kcal"}
                  type="number"
                  min="0"
                  step="any"
                  name={"fallback[#{meal_type}][kcal]"}
                  value={decimal_input(fallback(@fallbacks, meal_type).kcal)}
                  class="input input-bordered w-full"
                />
              </.field>
              <.field for={"fallback-#{meal_type}-protein"} label="Protein (g)">
                <input
                  id={"fallback-#{meal_type}-protein"}
                  type="number"
                  min="0"
                  step="any"
                  name={"fallback[#{meal_type}][protein_g]"}
                  value={decimal_input(fallback(@fallbacks, meal_type).protein_g)}
                  class="input input-bordered w-full"
                />
              </.field>
              <.field for={"fallback-#{meal_type}-carbs"} label="Carbs (g)">
                <input
                  id={"fallback-#{meal_type}-carbs"}
                  type="number"
                  min="0"
                  step="any"
                  name={"fallback[#{meal_type}][carbs_g]"}
                  value={decimal_input(fallback(@fallbacks, meal_type).carbs_g)}
                  class="input input-bordered w-full"
                />
              </.field>
              <.field for={"fallback-#{meal_type}-fat"} label="Fat (g)">
                <input
                  id={"fallback-#{meal_type}-fat"}
                  type="number"
                  min="0"
                  step="any"
                  name={"fallback[#{meal_type}][fat_g]"}
                  value={decimal_input(fallback(@fallbacks, meal_type).fat_g)}
                  class="input input-bordered w-full"
                />
              </.field>
            </div>
          </div>

          <div class="action-bar flex items-center justify-end gap-2 p-3">
            <button type="submit" class="btn btn-primary" phx-disable-with="Saving…">
              Save assumed meals
            </button>
          </div>
        </form>
      </.section_card>

      <.section_card
        :if={@section == "assumed" and not @show_nutrition}
        title="Assumed meals"
        subtitle="Hidden because nutrition display is off."
      >
        <p class="text-sm muted">
          Turn on nutrition display in Security to review assumed meals. Any existing
          values keep being used silently by the planner when goals are on.
        </p>
      </.section_card>

      <section
        id="preference-statement"
        class={["mt-4 space-y-4", @section != "preferences" && "hidden"]}
      >
        <.section_card
          title="Preference statement"
          subtitle="A frozen summary of these settings; it changes only when you approve a new one."
        >
          <div :if={@current_statement_body not in [nil, ""]} class="rounded-field bg-base-200 p-3">
            <p class="whitespace-pre-line text-sm">{@current_statement_body}</p>
            <p class="mt-2 text-xs muted">
              Frozen {Calendar.strftime(@current_statement.approved_at, "%Y-%m-%d %H:%M")} UTC
              · {length_plural(@statement_count, "version")}
            </p>
          </div>
          <p :if={is_nil(@current_statement)} class="text-sm muted">No frozen statement yet.</p>

          <form :if={@has_profile} phx-submit="approve_statement" class="mt-3 space-y-2">
            <label for="statement-body" class="block text-sm font-medium">Draft</label>
            <textarea
              id="statement-body"
              name="statement[body]"
              rows="8"
              class="textarea textarea-bordered w-full"
              placeholder="Compose a draft, edit it, then approve."
            >{@draft}</textarea>
            <div class="form-actions justify-start">
              <button type="button" phx-click="compose_statement" class="btn btn-ghost">
                Compose draft
              </button>
              <button type="submit" class="btn btn-primary">Approve &amp; freeze</button>
            </div>
          </form>

          <p :if={not @has_profile} class="text-sm muted">
            Save your settings first, then compose the statement.
          </p>
        </.section_card>
      </section>
    </Layouts.app>
    """
  end

  attr :section, :string, required: true

  defp section_tabs(assigns) do
    ~H"""
    <div class="mt-6" role="tablist" aria-label="Planning sections">
      <div class="flex flex-wrap gap-1">
        <button
          :for={{key, label} <- section_tabs()}
          type="button"
          role="tab"
          aria-selected={to_string(@section == key)}
          phx-click="section"
          phx-value-section={key}
          class={["btn btn-sm", @section == key && "btn-active"]}
        >
          {label}
        </button>
      </div>
    </div>
    """
  end

  defp section_tabs do
    [
      {"cooking", "Cooking"},
      {"availability", "Default Availability"},
      {"variety", "Variety"},
      {"goals", "Goals"},
      {"assumed", "Assumed meals"},
      {"preferences", "Preferences"}
    ]
  end

  defp fallback(fallbacks, meal_type) do
    Map.get(fallbacks, meal_type, %Mise.Planning.FallbackMeal{
      meal_type: meal_type,
      enabled: false
    })
  end

  defp fallback_label(:breakfast), do: "Breakfast"
  defp fallback_label(:lunch), do: "Lunch"
  defp fallback_label(:dinner), do: "Dinner"
  defp fallback_label(:snacks), do: "Snacks"

  # ---------------------------------------------------------------------------
  # Handlers
  # ---------------------------------------------------------------------------

  defp select_member(socket, actor, user_id) do
    case Accounts.get_user(parse_member_id(user_id)) do
      nil ->
        {:noreply, put_flash(socket, :error, "That household member no longer exists.")}

      target ->
        if can_edit_member?(actor, target) do
          {:noreply,
           socket
           |> assign(:selected_user_id, target.id)
           |> assign(:selected_user, target)
           |> assign(:draft, nil)
           |> load()}
        else
          {:noreply, put_flash(socket, :error, "You can only edit your own profile.")}
        end
    end
  end

  defp save_profile(socket, actor, params) do
    target =
      Accounts.get_user(socket.assigns.selected_user_id) || socket.assigns.selected_user

    if can_edit_member?(actor, target) do
      save_profile_for(assign(socket, :selected_user, target), target, params)
    else
      {:noreply, put_flash(socket, :error, "You can only edit your own profile.")}
    end
  end

  defp save_profile_for(socket, target, params) do
    profile_params = params["profile"] || %{}
    nutrition_was_visible = socket.assigns.show_nutrition

    attrs =
      profile_attrs(
        profile_params,
        params["availability"] || %{},
        params["time_budget"] || %{},
        target.show_nutrition
      )

    tunables = tunable_attrs(params["tunables"] || %{})

    with {:ok, profile} <- Planning.ensure_profile(target),
         {:ok, updated} <- Planning.update_settings(profile, attrs, tunables) do
      socket =
        socket
        |> assign(:errors, [])
        |> assign(:selected_user, target)
        |> assign(:show_nutrition, target.show_nutrition)
        |> load_lists(updated)
        |> put_flash(:info, saved_message(nutrition_was_visible, target, profile_params))

      {:noreply, socket}
    else
      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "You can only edit your own profile.")}

      {:error, :unknown_meal_type} ->
        {:noreply, put_flash(socket, :error, "Unknown meal type in the variety settings.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :errors, error_messages(changeset))}
    end
  end

  defp compose_statement(socket, actor) do
    target = socket.assigns.selected_user

    if can_edit_member?(actor, target) do
      socket = assign(socket, :show_nutrition, target.show_nutrition)

      case Planning.get_profile_by_user(target) do
        %Profile{} = profile ->
          {:noreply, assign(socket, :draft, Planning.draft_statement(profile))}

        nil ->
          {:noreply,
           put_flash(socket, :error, "Save your settings first, then compose the statement.")}
      end
    else
      {:noreply, put_flash(socket, :error, "You can only edit your own profile.")}
    end
  end

  defp approve_statement(socket, actor, body) do
    target = socket.assigns.selected_user

    if can_edit_member?(actor, target) do
      socket = assign(socket, :show_nutrition, target.show_nutrition)
      approve_profile(socket, Planning.get_profile_by_user(target), actor, body)
    else
      {:noreply, put_flash(socket, :error, "You can only edit your own profile.")}
    end
  end

  defp approve_profile(socket, nil, _actor, _body) do
    {:noreply, put_flash(socket, :error, "Save your settings first.")}
  end

  defp approve_profile(socket, %Profile{} = profile, actor, body) do
    case Planning.approve_preference_statement(profile, actor, body) do
      {:ok, _statement} ->
        {:noreply,
         socket
         |> assign(:draft, nil)
         |> assign(:errors, [])
         |> load_lists(profile)
         |> put_flash(:info, "Preference statement frozen.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :errors, error_messages(changeset))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, statement_error(reason))}
    end
  end

  defp statement_error(:forbidden), do: "You can only approve your own statement."
  defp statement_error(:empty_statement), do: "The statement cannot be empty."
  defp statement_error(_reason), do: "Could not freeze the statement."

  # ---------------------------------------------------------------------------
  # Loading
  # ---------------------------------------------------------------------------

  defp load(socket) do
    actor = Accounts.get_user(socket.assigns.current_user.id) || socket.assigns.current_user

    members = if Accounts.admin?(actor), do: Accounts.list_users(), else: [actor]

    target =
      Enum.find(members, &(&1.id == socket.assigns.selected_user_id)) ||
        Enum.find(members, &(&1.id == actor.id)) || actor

    socket =
      socket
      |> assign(:current_user, actor)
      |> assign(:members, members)
      |> assign(:selected_user_id, target.id)
      |> assign(:selected_user, target)
      |> assign(:show_nutrition, target.show_nutrition)

    case Planning.get_profile_by_user(target) do
      nil ->
        socket
        |> assign(:has_profile, false)
        |> assign(:draft, nil)
        |> assign(:current_statement, nil)
        |> assign(:current_statement_body, nil)
        |> assign(:statement_count, 0)
        |> assign(:fallbacks, default_fallbacks())
        |> assign_form(default_form_state())

      profile ->
        socket
        |> assign(:has_profile, true)
        |> assign_form(
          form_state(profile, Planning.variety_tunables(profile), target.show_nutrition)
        )
        |> load_lists(profile)
    end
  end

  defp load_lists(socket, %Profile{} = profile) do
    statement = Planning.current_statement(profile)

    socket
    |> assign(:has_profile, true)
    |> assign(
      :fallbacks,
      if(socket.assigns.show_nutrition,
        do: Planning.fallback_meals(profile),
        else: default_fallbacks()
      )
    )
    |> assign(:current_statement, statement)
    |> assign(
      :current_statement_body,
      statement && Planning.renderable_statement(profile, statement)
    )
    |> assign(:statement_count, Planning.statement_count(profile))
    |> assign_form(
      form_state(profile, Planning.variety_tunables(profile), socket.assigns.show_nutrition)
    )
  end

  defp default_fallbacks do
    Map.new(FallbackMeal.meal_types(), fn meal_type ->
      {meal_type, %FallbackMeal{meal_type: meal_type, enabled: false}}
    end)
  end

  defp save_fallbacks(socket, actor, params) do
    target = socket.assigns.selected_user

    cond do
      not can_edit_member?(actor, target) ->
        {:noreply, put_flash(socket, :error, "You can only edit your own profile.")}

      not socket.assigns.show_nutrition ->
        {:noreply, put_flash(socket, :error, "Turn on nutrition display to edit assumed meals.")}

      true ->
        persist_fallbacks(socket, target, params)
    end
  end

  defp persist_fallbacks(socket, user, params) do
    case Planning.get_profile_by_user(user) do
      nil ->
        {:noreply, put_flash(socket, :error, "Save your settings first.")}

      profile ->
        case upsert_fallbacks(profile, params) do
          {:ok, _rows} ->
            {:noreply,
             socket
             |> assign(:errors, [])
             |> assign(:fallbacks, Planning.fallback_meals(profile))
             |> put_flash(:info, "Assumed meals saved.")}

          {:error, %Ecto.Changeset{} = changeset} ->
            {:noreply, assign(socket, :errors, error_messages(changeset))}
        end
    end
  end

  defp upsert_fallbacks(profile, params) do
    rows =
      FallbackMeal.meal_types()
      |> Enum.flat_map(&fallback_row(profile, &1, params))

    Planning.save_fallback_meals(profile, rows)
  end

  defp fallback_row(profile, meal_type, params) do
    attrs = Map.get(params, Atom.to_string(meal_type), %{})

    if blank_fallback?(attrs),
      do: disabled_fallback_row(profile, meal_type),
      else: [{meal_type, attrs}]
  end

  # A blank row means "not configured". Keep an existing row's values but
  # switch it off; never insert an empty named row.
  defp disabled_fallback_row(profile, meal_type) do
    case Planning.get_fallback_meal(profile, meal_type) do
      nil -> []
      row -> [{meal_type, %{name: row.name, enabled: false}}]
    end
  end

  defp blank_fallback?(attrs) do
    blank = fn key -> Map.get(attrs, key) in [nil, ""] end

    blank.("name") and Enum.all?(["kcal", "protein_g", "carbs_g", "fat_g"], blank) and
      Map.get(attrs, "enabled") != "true"
  end

  defp default_form_state do
    defaults = Profile.defaults()

    %{
      skill_level: defaults.skill_level,
      availability: defaults.availability,
      time_budget_minutes: defaults.time_budget_minutes,
      leftover_preference: Atom.to_string(defaults.leftover_preference),
      goals_opt_in: false,
      goal: "",
      sex: "",
      age: nil,
      height_cm: nil,
      weight_kg: nil,
      target_kcal: nil,
      target_protein_g: nil,
      target_carbs_g: nil,
      target_fat_g: nil,
      strictness: "balanced",
      kcal_min: nil,
      kcal_max: nil,
      protein_min_g: nil,
      protein_max_g: nil,
      carbs_min_g: nil,
      carbs_max_g: nil,
      fat_min_g: nil,
      fat_max_g: nil,
      tunables:
        Map.new(VarietyTunables.meal_types(), fn meal_type ->
          {meal_type, Profile.tunable_defaults(meal_type)}
        end)
    }
  end

  # Goal and body-metric values are deliberately absent from the form state when
  # nutrition is hidden: the gate must be "the data is not there", not "the
  # template remembers not to render it".
  defp form_state(%Profile{} = profile, tunables, show_nutrition) do
    base = %{
      skill_level: profile.skill_level,
      availability: profile.availability || %{},
      time_budget_minutes: profile.time_budget_minutes || %{},
      leftover_preference: Atom.to_string(profile.leftover_preference),
      tunables: tunables
    }

    if show_nutrition do
      Map.merge(base, %{
        goals_opt_in: profile.goals_opt_in,
        goal: profile.goal && Atom.to_string(profile.goal),
        sex: profile.sex && Atom.to_string(profile.sex),
        age: profile.age,
        height_cm: decimal_input(profile.height_cm),
        weight_kg: decimal_input(profile.weight_kg),
        target_kcal: decimal_input(profile.target_kcal),
        target_protein_g: decimal_input(profile.target_protein_g),
        target_carbs_g: decimal_input(profile.target_carbs_g),
        target_fat_g: decimal_input(profile.target_fat_g),
        strictness: to_string(profile.strictness || :balanced),
        kcal_min: decimal_input(profile.kcal_min),
        kcal_max: decimal_input(profile.kcal_max),
        protein_min_g: decimal_input(profile.protein_min_g),
        protein_max_g: decimal_input(profile.protein_max_g),
        carbs_min_g: decimal_input(profile.carbs_min_g),
        carbs_max_g: decimal_input(profile.carbs_max_g),
        fat_min_g: decimal_input(profile.fat_min_g),
        fat_max_g: decimal_input(profile.fat_max_g)
      })
    else
      Map.merge(base, %{
        goals_opt_in: false,
        goal: "",
        sex: "",
        age: nil,
        height_cm: nil,
        weight_kg: nil,
        target_kcal: nil,
        target_protein_g: nil,
        target_carbs_g: nil,
        target_fat_g: nil,
        strictness: "balanced",
        kcal_min: nil,
        kcal_max: nil,
        protein_min_g: nil,
        protein_max_g: nil,
        carbs_min_g: nil,
        carbs_max_g: nil,
        fat_min_g: nil,
        fat_max_g: nil
      })
    end
  end

  defp assign_form(socket, state), do: assign(socket, :form, state)

  # ---------------------------------------------------------------------------
  # Parsing
  # ---------------------------------------------------------------------------

  defp profile_attrs(params, availability, budgets, show_nutrition) do
    base = %{
      skill_level: integer(params["skill_level"]),
      leftover_preference: blank_to_nil(params["leftover_preference"]),
      availability: availability_attrs(availability),
      time_budget_minutes: budget_attrs(budgets)
    }

    if show_nutrition do
      Map.merge(base, %{
        goals_opt_in: params["goals_opt_in"] == "true",
        goal: blank_to_nil(params["goal"]),
        sex: blank_to_nil(params["sex"]),
        age: params["age"],
        height_cm: blank_to_nil(params["height_cm"]),
        weight_kg: blank_to_nil(params["weight_kg"]),
        target_kcal: blank_to_nil(params["target_kcal"]),
        target_protein_g: blank_to_nil(params["target_protein_g"]),
        target_carbs_g: blank_to_nil(params["target_carbs_g"]),
        target_fat_g: blank_to_nil(params["target_fat_g"]),
        strictness: blank_to_nil(params["strictness"]) || "balanced",
        kcal_min: blank_to_nil(params["kcal_min"]),
        kcal_max: blank_to_nil(params["kcal_max"]),
        protein_min_g: blank_to_nil(params["protein_min_g"]),
        protein_max_g: blank_to_nil(params["protein_max_g"]),
        carbs_min_g: blank_to_nil(params["carbs_min_g"]),
        carbs_max_g: blank_to_nil(params["carbs_max_g"]),
        fat_min_g: blank_to_nil(params["fat_min_g"]),
        fat_max_g: blank_to_nil(params["fat_max_g"])
      })
    else
      base
    end
  end

  # Only the known weekday/meal keys are read; nothing from the request becomes
  # an atom or a query key.
  defp availability_attrs(params) do
    Map.new(Week.days(), fn day ->
      meals =
        Week.slot_type_strings()
        |> Enum.filter(fn slot -> get_in(params, [day, slot]) == "true" end)

      {day, meals}
    end)
  end

  defp budget_attrs(params) do
    Map.new(Week.days(), fn day ->
      {day, Map.get(params, day, Integer.to_string(TimeBudgets.default_minutes()))}
    end)
  end

  # Only the groups the form actually submitted are updated. A meal type the
  # caller omitted (for example before a new column existed) keeps its stored
  # row instead of being reset to an invalid empty changeset.
  defp tunable_attrs(params) do
    VarietyTunables.meal_types()
    |> Enum.filter(&Map.has_key?(params, Atom.to_string(&1)))
    |> Map.new(fn meal_type ->
      raw = Map.get(params, Atom.to_string(meal_type), %{})

      {meal_type,
       %{
         non_repeat_window_days: integer(raw["non_repeat_window_days"]),
         protein_variety_min: integer(raw["protein_variety_min"]),
         soup_max_per_month: integer(raw["soup_max_per_month"]),
         cuisine_max_per_week: raw["cuisine_max_per_week"],
         batch_ok: raw["batch_ok"] == "true"
       }}
    end)
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp tunable(assigns, meal_type) do
    Map.get(assigns.form.tunables, meal_type, Profile.tunable_defaults(meal_type))
  end

  defp skill_label(1), do: "basic recipes"
  defp skill_label(2), do: "simple recipes"
  defp skill_label(3), do: "most weeknight recipes"
  defp skill_label(4), do: "ambitious recipes"
  defp skill_label(5), do: "anything"

  defp integer(nil), do: nil
  defp integer(""), do: nil

  defp integer(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {number, ""} -> number
      _ -> value
    end
  end

  defp integer(value), do: value

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp decimal_input(nil), do: nil
  defp decimal_input(value), do: Decimal.to_string(value, :normal)

  defp saved_message(was_visible, user, profile_params) do
    goal_fields_sent? =
      Enum.any?(
        [
          "goals_opt_in",
          "goal",
          "sex",
          "age",
          "height_cm",
          "weight_kg",
          "target_kcal",
          "target_protein_g",
          "target_carbs_g",
          "target_fat_g"
        ],
        &Map.has_key?(profile_params, &1)
      )

    if was_visible and not user.show_nutrition and goal_fields_sent? do
      "Planning profile saved. Goal fields were ignored because nutrition display is off."
    else
      "Planning profile saved."
    end
  end

  defp can_edit_member?(%Accounts.User{} = actor, %Accounts.User{} = target) do
    actor.id == target.id or Accounts.admin?(actor)
  end

  defp parse_member_id(id) when is_integer(id), do: id

  defp parse_member_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {value, ""} -> value
      _ -> -1
    end
  end

  defp parse_member_id(_id), do: -1

  defp length_plural(1, word), do: "1 #{word}"
  defp length_plural(count, word), do: "#{count} #{word}s"

  defp error_messages(%Ecto.Changeset{} = changeset) do
    Enum.map(changeset.errors, fn {field, {message, _opts}} -> "#{field} #{message}" end)
  end

  defp unauthenticated(socket) do
    {:noreply, put_flash(socket, :error, "Sign in to continue.")}
  end
end

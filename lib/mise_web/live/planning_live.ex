defmodule MiseWeb.PlanningLive do
  @moduledoc """
  The planning profile screen: skill, availability, time budgets, variety
  tunables, optional goals, and preference-statement capture.

  Two rules shape this screen:

    * **Goals are nutrition data.** The whole goals block is absent for a user
      with `show_nutrition: false`, and its fields are not read from the form
      either — a hidden input is still an input.
    * **The statement is approval-only.** Composing a draft writes nothing; the
      frozen statement appears only after the owner presses *Approve & freeze*.

  Every write handler re-authorizes against the database (`MiseWeb.LiveAuth`)
  and checks that the profile belongs to the signed-in user.
  """

  use MiseWeb, :live_view

  alias Mise.Accounts
  alias Mise.Planning
  alias Mise.Planning.{CuisineCaps, Profile, TimeBudgets, VarietyTunables}
  alias Mise.Week

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Planning profile")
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
    <Layouts.app flash={@flash} current_user={@current_user}>
      <header class="space-y-2">
        <h1 class="text-2xl font-semibold">Planning profile</h1>
        <p class="text-sm opacity-70">
          These defaults decide which meals the planner may fill and what a cook
          can realistically make. They never change on their own; weekly
          deviations live on the week plan.
        </p>
      </header>

      <p :for={message <- @errors} class="text-sm text-error">{message}</p>

      <form id="planning-profile" phx-submit="save_profile" class="space-y-4">
        <section class="card border border-base-300 bg-base-100 p-4 space-y-3">
          <h2 class="font-semibold">Cooking</h2>
          <div class="grid gap-3 sm:grid-cols-2">
            <label class="form-control">
              <span class="label-text">Skill level</span>
              <select name="profile[skill_level]" class="select select-bordered">
                <option
                  :for={level <- Profile.skill_range()}
                  value={level}
                  selected={to_string(level) == to_string(@form.skill_level)}
                >
                  {level} — {skill_label(level)}
                </option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Leftovers</span>
              <select name="profile[leftover_preference]" class="select select-bordered">
                <option
                  value="eat_leftovers"
                  selected={@form.leftover_preference == "eat_leftovers"}
                >
                  Happy to eat leftovers
                </option>
                <option value="cook_own" selected={@form.leftover_preference == "cook_own"}>
                  Prefer cooking fresh
                </option>
              </select>
            </label>
          </div>
        </section>

        <section class="card border border-base-300 bg-base-100 p-4 space-y-3">
          <h2 class="font-semibold">When you eat</h2>
          <p class="text-xs opacity-60">
            Unchecking a meal removes it from plan generation for you. Per-week
            changes belong on the week plan, not here.
          </p>
          <div class="overflow-x-auto">
            <table class="table table-sm">
              <thead>
                <tr>
                  <th>Day</th>
                  <th :for={slot <- Week.slot_types()}>{Week.slot_label(slot)}</th>
                  <th>Minutes</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={day <- Week.days()}>
                  <td class="font-medium">{Week.day_long_label(day)}</td>
                  <td :for={slot <- Week.slot_types()}>
                    <input
                      type="checkbox"
                      class="checkbox checkbox-sm"
                      name={"availability[#{day}][#{slot}]"}
                      value="true"
                      checked={slot in Map.get(@form.availability, day, [])}
                    />
                  </td>
                  <td>
                    <input
                      type="number"
                      min="0"
                      max="600"
                      step="5"
                      class="input input-bordered input-sm w-24"
                      name={"time_budget[#{day}]"}
                      value={Map.get(@form.time_budget_minutes, day)}
                    />
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </section>

        <section class="card border border-base-300 bg-base-100 p-4 space-y-4">
          <div>
            <h2 class="font-semibold">Variety</h2>
            <p class="text-xs opacity-60">
              Per meal type. Cuisine caps use the form <code>Thai: 2, Indian: 1</code>;
              leave empty for no cap.
            </p>
          </div>
          <div :for={meal_type <- VarietyTunables.meal_types()} class="space-y-2">
            <h3 class="text-sm font-semibold">{Week.slot_label(meal_type)}</h3>
            <div class="grid gap-3 sm:grid-cols-4">
              <label class="form-control">
                <span class="label-text">No repeat within (days)</span>
                <input
                  type="number"
                  min="0"
                  max="30"
                  class="input input-bordered"
                  name={"tunables[#{meal_type}][non_repeat_window_days]"}
                  value={tunable(assigns, meal_type).non_repeat_window_days}
                />
              </label>
              <label class="form-control">
                <span class="label-text">Min protein variety</span>
                <input
                  type="number"
                  min="0"
                  max="10"
                  class="input input-bordered"
                  name={"tunables[#{meal_type}][protein_variety_min]"}
                  value={tunable(assigns, meal_type).protein_variety_min}
                />
              </label>
              <label class="form-control">
                <span class="label-text">Max soups / month</span>
                <input
                  type="number"
                  min="0"
                  max="31"
                  class="input input-bordered"
                  name={"tunables[#{meal_type}][soup_max_per_month]"}
                  value={tunable(assigns, meal_type).soup_max_per_month}
                />
              </label>
              <label class="form-control">
                <span class="label-text">Cuisine caps</span>
                <input
                  type="text"
                  class="input input-bordered"
                  name={"tunables[#{meal_type}][cuisine_max_per_week]"}
                  value={CuisineCaps.format(tunable(assigns, meal_type).cuisine_max_per_week)}
                />
              </label>
            </div>
            <label class="label cursor-pointer justify-start gap-2">
              <input
                type="checkbox"
                class="checkbox checkbox-sm"
                name={"tunables[#{meal_type}][batch_ok]"}
                value="true"
                checked={tunable(assigns, meal_type).batch_ok}
              />
              <span class="label-text">Batch cooking is fine</span>
            </label>
          </div>
        </section>

        <section :if={@show_nutrition} class="card border border-base-300 bg-base-100 p-4 space-y-3">
          <div>
            <h2 class="font-semibold">Goals (optional)</h2>
            <p class="text-xs opacity-60">
              Used by the planner only when enabled. Targets are derived from your
              metrics unless you set them yourself.
            </p>
          </div>
          <label class="label cursor-pointer justify-start gap-2">
            <input
              type="checkbox"
              class="checkbox checkbox-sm"
              name="profile[goals_opt_in]"
              value="true"
              checked={@form.goals_opt_in}
            />
            <span class="label-text">Use macro targets when planning my meals</span>
          </label>
          <div class="grid gap-3 sm:grid-cols-3">
            <label class="form-control">
              <span class="label-text">Goal</span>
              <select name="profile[goal]" class="select select-bordered">
                <option value="" selected={@form.goal in [nil, ""]}>—</option>
                <option
                  :for={goal <- Profile.goal_values()}
                  value={goal}
                  selected={to_string(goal) == to_string(@form.goal)}
                >
                  {goal}
                </option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Sex (for the baseline estimate)</span>
              <select name="profile[sex]" class="select select-bordered">
                <option value="" selected={@form.sex in [nil, ""]}>—</option>
                <option
                  :for={sex <- Profile.sex_values()}
                  value={sex}
                  selected={to_string(sex) == to_string(@form.sex)}
                >
                  {sex}
                </option>
              </select>
            </label>
            <label class="form-control">
              <span class="label-text">Age</span>
              <input
                type="number"
                min="13"
                max="120"
                class="input input-bordered"
                name="profile[age]"
                value={@form.age}
              />
            </label>
            <label class="form-control">
              <span class="label-text">Height (cm)</span>
              <input
                type="number"
                step="0.1"
                class="input input-bordered"
                name="profile[height_cm]"
                value={@form.height_cm}
              />
            </label>
            <label class="form-control">
              <span class="label-text">Weight (kg)</span>
              <input
                type="number"
                step="0.1"
                class="input input-bordered"
                name="profile[weight_kg]"
                value={@form.weight_kg}
              />
            </label>
          </div>
        </section>

        <button type="submit" class="btn btn-primary">Save settings</button>
      </form>

      <section id="preference-statement" class="card border border-base-300 bg-base-100 p-4 space-y-3">
        <div>
          <h2 class="font-semibold">Preference statement</h2>
          <p class="text-xs opacity-60">
            A frozen summary of these settings. It changes only when you approve a
            new one.
          </p>
        </div>

        <div :if={@current_statement_body not in [nil, ""]} class="rounded-box bg-base-200 p-3">
          <p class="text-sm whitespace-pre-line">{@current_statement_body}</p>
          <p class="mt-2 text-xs opacity-60">
            Frozen {Calendar.strftime(@current_statement.approved_at, "%Y-%m-%d %H:%M")} UTC
            · {length_plural(@statement_count, "version")}
          </p>
        </div>
        <p :if={is_nil(@current_statement)} class="text-sm opacity-70">
          No frozen statement yet.
        </p>

        <form :if={@has_profile} phx-submit="approve_statement" class="space-y-2">
          <textarea
            name="statement[body]"
            rows="6"
            class="textarea textarea-bordered w-full"
            placeholder="Compose a draft, edit it, then approve."
          >{@draft}</textarea>
          <div class="flex flex-wrap gap-2">
            <button type="button" phx-click="compose_statement" class="btn btn-ghost">
              Compose draft
            </button>
            <button type="submit" class="btn btn-primary">Approve &amp; freeze</button>
          </div>
        </form>

        <p :if={not @has_profile} class="text-sm opacity-70">
          Save your settings first, then compose the statement.
        </p>
      </section>
    </Layouts.app>
    """
  end

  # ---------------------------------------------------------------------------
  # Handlers
  # ---------------------------------------------------------------------------

  defp save_profile(socket, user, params) do
    profile_params = params["profile"] || %{}
    nutrition_was_visible = socket.assigns.show_nutrition
    socket = assign(socket, :show_nutrition, user.show_nutrition)

    attrs =
      profile_attrs(
        profile_params,
        params["availability"] || %{},
        params["time_budget"] || %{},
        user.show_nutrition
      )

    tunables = tunable_attrs(params["tunables"] || %{})

    with {:ok, profile} <- Planning.ensure_profile(user),
         {:ok, updated} <- Planning.update_settings(profile, attrs, tunables) do
      socket =
        socket
        |> assign(:errors, [])
        |> assign(:show_nutrition, user.show_nutrition)
        |> load_lists(updated)
        |> put_flash(:info, saved_message(nutrition_was_visible, user, profile_params))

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

  defp compose_statement(socket, user) do
    socket = assign(socket, :show_nutrition, user.show_nutrition)

    case Planning.get_profile_by_user(user) do
      %Profile{} = profile ->
        {:noreply, assign(socket, :draft, Planning.draft_statement(profile))}

      nil ->
        {:noreply,
         put_flash(socket, :error, "Save your settings first, then compose the statement.")}
    end
  end

  defp approve_statement(socket, user, body) do
    socket = assign(socket, :show_nutrition, user.show_nutrition)

    case Planning.get_profile_by_user(user) do
      %Profile{} = profile ->
        case Planning.approve_preference_statement(profile, user, body) do
          {:ok, _statement} ->
            {:noreply,
             socket
             |> assign(:draft, nil)
             |> assign(:errors, [])
             |> load_lists(profile)
             |> put_flash(:info, "Preference statement frozen.")}

          {:error, :forbidden} ->
            {:noreply, put_flash(socket, :error, "You can only approve your own statement.")}

          {:error, :empty_statement} ->
            {:noreply, put_flash(socket, :error, "The statement cannot be empty.")}

          {:error, %Ecto.Changeset{} = changeset} ->
            {:noreply, assign(socket, :errors, error_messages(changeset))}
        end

      nil ->
        {:noreply, put_flash(socket, :error, "Save your settings first.")}
    end
  end

  # ---------------------------------------------------------------------------
  # Loading
  # ---------------------------------------------------------------------------

  defp load(socket) do
    user = Accounts.get_user(socket.assigns.current_user.id) || socket.assigns.current_user

    socket =
      socket
      |> assign(:current_user, user)
      |> assign(:show_nutrition, user.show_nutrition)

    case Planning.get_profile_by_user(user) do
      nil ->
        socket

      profile ->
        socket
        |> assign(:has_profile, true)
        |> assign_form(
          form_state(profile, Planning.variety_tunables(profile), user.show_nutrition)
        )
        |> load_lists(profile)
    end
  end

  defp load_lists(socket, %Profile{} = profile) do
    statement = Planning.current_statement(profile)

    socket
    |> assign(:has_profile, true)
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
        weight_kg: decimal_input(profile.weight_kg)
      })
    else
      Map.merge(base, %{
        goals_opt_in: false,
        goal: "",
        sex: "",
        age: nil,
        height_cm: nil,
        weight_kg: nil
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
        weight_kg: blank_to_nil(params["weight_kg"])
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

  defp tunable_attrs(params) do
    Map.new(VarietyTunables.meal_types(), fn meal_type ->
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
        ["goals_opt_in", "goal", "sex", "age", "height_cm", "weight_kg"],
        &Map.has_key?(profile_params, &1)
      )

    if was_visible and not user.show_nutrition and goal_fields_sent? do
      "Planning profile saved. Goal fields were ignored because nutrition display is off."
    else
      "Planning profile saved."
    end
  end

  defp length_plural(1, word), do: "1 #{word}"
  defp length_plural(count, word), do: "#{count} #{word}s"

  defp error_messages(%Ecto.Changeset{} = changeset) do
    Enum.map(changeset.errors, fn {field, {message, _opts}} -> "#{field} #{message}" end)
  end

  defp unauthenticated(socket) do
    {:noreply, put_flash(socket, :error, "Sign in to continue.")}
  end
end

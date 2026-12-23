defmodule MiseWeb.RecipeCookLive do
  @moduledoc """
  Read-only cooking checklist for one recipe.

  This is the cook surface behind a recipe: step checkboxes track progress for
  the session, and the timer panel offers durations found in the recipe plus a
  custom timer. It never edits the recipe or its ingredients.
  """

  use MiseWeb, :live_view

  alias Mise.Recipes
  alias Mise.Recipes.{CookTimers, IngredientSummary, Instructions, Recipe, RecipeIngredient}

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:recipe, nil)
     |> assign(:sections, [])
     |> assign(:ingredient_summary, [])
     |> assign(:checked, MapSet.new())
     |> assign(:timer_suggestions, [])
     |> assign(:timer_open, false)
     |> assign(:timer, nil)
     |> assign(:timer_error, nil)
     |> assign(:timer_form, %{label: "", amount: "", unit: "minutes"})
     |> assign(:page_title, "Cook")
     |> assign(:active, :recipes)}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    if connected?(socket) do
      load_recipe(socket, id)
    else
      {:noreply, socket}
    end
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  defp load_recipe(socket, id) do
    with {:ok, integer} <- parse_id(id),
         %Recipe{} = recipe <- Recipes.get_recipe(integer) do
      recipe = Recipes.preload_recipe(recipe)
      ingredients = Recipes.core_ingredients(recipe)
      sections = Instructions.sections(recipe.instructions, ingredients)

      {:noreply,
       socket
       |> assign(:recipe, recipe)
       |> assign(:sections, sections)
       |> assign(:ingredient_summary, IngredientSummary.summarize(ingredients))
       |> assign(:timer_suggestions, CookTimers.suggestions(recipe, sections))
       |> assign(:checked, MapSet.new())
       |> assign(:timer, nil)
       |> assign(:timer_open, false)
       |> assign(:timer_error, nil)
       |> assign(:page_title, "Cook #{recipe.title}")}
    else
      _other ->
        {:noreply,
         socket
         |> put_flash(:error, "That recipe no longer exists.")
         |> push_navigate(to: ~p"/recipes")}
    end
  end

  @impl true
  def handle_event("toggle_step", %{"section" => section, "step" => step}, socket) do
    authorize_event(socket, fn _user ->
      section_index = parse_index(section)
      step_index = parse_index(step)

      if valid_step?(socket.assigns.sections, section_index, step_index) do
        key = {section_index, step_index}
        checked = toggle_checked(socket.assigns.checked, key)
        {:noreply, assign(socket, :checked, checked)}
      else
        {:noreply, socket}
      end
    end)
  end

  def handle_event("toggle_timer", _params, socket) do
    authorize_event(socket, fn _user ->
      {:noreply,
       socket |> assign(:timer_open, not socket.assigns.timer_open) |> assign(:timer_error, nil)}
    end)
  end

  def handle_event("start_suggested_timer", %{"seconds" => seconds, "label" => label}, socket) do
    authorize_event(socket, fn _user ->
      case parse_positive_integer(seconds) do
        nil -> {:noreply, assign(socket, :timer_error, "That timer length is not valid.")}
        value -> {:noreply, start_timer(socket, label, value)}
      end
    end)
  end

  def handle_event("timer_form_changed", %{"timer" => params}, socket) do
    authorize_event(socket, fn _user ->
      {:noreply, assign(socket, :timer_form, merge_timer_form(socket.assigns.timer_form, params))}
    end)
  end

  def handle_event("start_custom_timer", %{"timer" => params}, socket) do
    authorize_event(socket, fn _user ->
      form = merge_timer_form(socket.assigns.timer_form, params)
      socket = assign(socket, :timer_form, form)

      case custom_timer_seconds(form) do
        {:ok, seconds} ->
          label = blank_to_default(form.label, "Timer")
          {:noreply, start_timer(socket, label, seconds)}

        {:error, message} ->
          {:noreply, assign(socket, :timer_error, message)}
      end
    end)
  end

  def handle_event("pause_timer", _params, socket) do
    authorize_event(socket, fn _user ->
      case socket.assigns.timer do
        %{running: true} = timer ->
          {:noreply, assign(socket, :timer, %{timer | running: false, token: make_ref()})}

        _other ->
          {:noreply, socket}
      end
    end)
  end

  def handle_event("resume_timer", _params, socket) do
    authorize_event(socket, fn _user ->
      case socket.assigns.timer do
        %{running: false, remaining: remaining} = timer when remaining > 0 ->
          token = make_ref()
          schedule_tick(token)
          {:noreply, assign(socket, :timer, %{timer | running: true, token: token})}

        _other ->
          {:noreply, socket}
      end
    end)
  end

  def handle_event("reset_timer", _params, socket) do
    authorize_event(socket, fn _user ->
      case socket.assigns.timer do
        nil ->
          {:noreply, socket}

        timer ->
          timer = %{timer | remaining: timer.total, running: false, token: make_ref()}
          {:noreply, assign(socket, :timer, timer)}
      end
    end)
  end

  def handle_event("cancel_timer", _params, socket) do
    authorize_event(socket, fn _user ->
      {:noreply, socket |> assign(:timer, nil) |> assign(:timer_error, nil)}
    end)
  end

  defp authorize_event(socket, fun) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> fun.(user)
      {:error, _reason} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  defp toggle_checked(checked, key) do
    if MapSet.member?(checked, key) do
      MapSet.delete(checked, key)
    else
      MapSet.put(checked, key)
    end
  end

  defp valid_step?(sections, section_index, step_index) do
    with true <- is_integer(section_index) and section_index >= 0,
         %{steps: steps} <- Enum.at(sections, section_index),
         true <- is_integer(step_index) and step_index >= 0 do
      step_index < length(steps)
    else
      _other -> false
    end
  end

  defp start_timer(socket, label, seconds) do
    token = make_ref()
    schedule_tick(token)

    timer = %{
      label: label,
      total: seconds,
      remaining: seconds,
      running: true,
      token: token
    }

    socket
    |> assign(:timer, timer)
    |> assign(:timer_error, nil)
    |> assign(:timer_open, true)
  end

  defp schedule_tick(token) do
    Process.send_after(self(), {:timer_tick, token}, 1000)
  end

  @impl true
  def handle_info({:timer_tick, token}, socket) do
    case socket.assigns.timer do
      %{token: ^token, running: true, remaining: remaining} = timer when remaining > 1 ->
        schedule_tick(token)
        {:noreply, assign(socket, :timer, %{timer | remaining: remaining - 1})}

      %{token: ^token, running: true} = timer ->
        timer = %{timer | remaining: 0, running: false}

        {:noreply,
         socket |> assign(:timer, timer) |> put_flash(:info, "#{timer.label} finished.")}

      _other ->
        {:noreply, socket}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp custom_timer_seconds(form) do
    with {amount, _rest} <- Float.parse(form.amount),
         true <- amount > 0,
         factor when is_integer(factor) <- unit_factor(form.unit),
         seconds = max(1, round(amount * factor)),
         true <- seconds <= 86_400 do
      {:ok, seconds}
    else
      _other -> {:error, "Choose a duration between 1 second and 24 hours."}
    end
  end

  defp unit_factor("seconds"), do: 1
  defp unit_factor("minutes"), do: 60
  defp unit_factor("hours"), do: 3600
  defp unit_factor(_unit), do: nil

  defp merge_timer_form(form, params) do
    %{
      label: params["label"] || form.label,
      amount: params["amount"] || form.amount,
      unit: params["unit"] || form.unit
    }
  end

  defp blank_to_default(value, default) do
    case String.trim(to_string(value || "")) do
      "" -> default
      text -> text
    end
  end

  defp parse_positive_integer(value) when is_integer(value) and value > 0, do: value

  defp parse_positive_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {number, _rest} when number > 0 -> number
      _other -> nil
    end
  end

  defp parse_positive_integer(_value), do: nil

  defp parse_index(index) when is_integer(index), do: index

  defp parse_index(index) when is_binary(index) do
    case Integer.parse(index) do
      {value, _rest} -> value
      :error -> nil
    end
  end

  defp parse_index(_index), do: nil

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {value, ""} when value > 0 -> {:ok, value}
      _other -> :error
    end
  end

  defp parse_id(id) when is_integer(id) and id > 0, do: {:ok, id}
  defp parse_id(_id), do: :error

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={@active} wide>
      <%= if @recipe do %>
        <div class="w-full space-y-6">
          <.page_header>
            <span class="flex flex-wrap items-center gap-2">
              {@recipe.title}
              <.badge tone={:info}>Cook mode</.badge>
            </span>
            <:subtitle>
              {label(@recipe.role)} · {time_summary(@recipe)} · {@recipe.servings} servings
              <span :if={@recipe.cuisine}> · {@recipe.cuisine}</span>
            </:subtitle>
            <:actions>
              <.link navigate={~p"/recipes"} class="btn btn-ghost btn-sm">All recipes</.link>
              <.link navigate={~p"/recipes/#{@recipe.id}"} class="btn btn-outline btn-sm">
                Edit recipe
              </.link>
              <.link
                :if={@recipe.public}
                href={~p"/r/#{@recipe.slug}"}
                target="_blank"
                class="btn btn-ghost btn-sm"
              >
                Public page
              </.link>
            </:actions>
          </.page_header>

          <img
            :if={@recipe.image_url}
            src={@recipe.image_url}
            alt={@recipe.title}
            class="max-h-96 w-full rounded-box object-cover"
          />

          <section
            :if={@recipe.notes}
            class="rounded-box border-l-4 border-l-primary/60 border-y border-r border-base-300 p-4 sm:p-5"
          >
            <h2 class="eyebrow mb-2">Description</h2>
            <p class="whitespace-pre-line leading-relaxed">{@recipe.notes}</p>
          </section>

          <section class="index-card p-4 sm:p-5" id="cook-progress">
            <div class="flex flex-wrap items-center justify-between gap-3">
              <div>
                <h2 class="font-display text-lg font-semibold">Cooking progress</h2>
                <p class="text-sm muted">
                  {MapSet.size(@checked)} of {total_step_count(@sections)} steps done
                </p>
              </div>
              <div class="h-2 w-full overflow-hidden rounded-full bg-base-200 sm:w-48">
                <div
                  class="h-full rounded-full bg-primary transition-all"
                  style={"width: #{progress_percent(@checked, @sections)}%"}
                >
                </div>
              </div>
            </div>
          </section>

          <section class="index-card p-4 sm:p-5" id="cook-timer">
            <div class="flex flex-wrap items-start justify-between gap-3">
              <div>
                <h2 class="font-display text-lg font-semibold">Kitchen timer</h2>
                <p class="text-sm muted">
                  Pick a time from this recipe or enter your own.
                </p>
              </div>
              <button
                type="button"
                class="btn btn-outline btn-sm"
                phx-click="toggle_timer"
                aria-expanded={to_string(@timer_open)}
              >
                <.icon name="hero-clock" class="size-4" /> Timer
              </button>
            </div>

            <div :if={@timer_open} class="mt-4 space-y-4">
              <div :if={@timer} class="rounded-field bg-base-200/60 p-4 text-center">
                <p class="eyebrow">{@timer.label}</p>
                <p class="font-display text-4xl font-semibold tabular-nums">
                  {format_timer(@timer.remaining)}
                </p>
                <p :if={@timer.remaining == 0} class="mt-1 text-sm font-medium text-success">
                  Done
                </p>
                <div class="mt-3 flex flex-wrap justify-center gap-2">
                  <button
                    :if={@timer.running and @timer.remaining > 0}
                    type="button"
                    class="btn btn-outline btn-xs"
                    phx-click="pause_timer"
                  >
                    Pause
                  </button>
                  <button
                    :if={not @timer.running and @timer.remaining > 0}
                    type="button"
                    class="btn btn-primary btn-xs"
                    phx-click="resume_timer"
                  >
                    Resume
                  </button>
                  <button type="button" class="btn btn-ghost btn-xs" phx-click="reset_timer">
                    Reset
                  </button>
                  <button type="button" class="btn btn-ghost btn-xs" phx-click="cancel_timer">
                    Clear
                  </button>
                </div>
              </div>

              <div :if={@timer_suggestions != []} class="space-y-2">
                <h3 class="text-sm font-semibold">From this recipe</h3>
                <div class="flex flex-wrap gap-2">
                  <button
                    :for={suggestion <- @timer_suggestions}
                    type="button"
                    class="btn btn-outline btn-sm"
                    phx-click="start_suggested_timer"
                    phx-value-seconds={suggestion.seconds}
                    phx-value-label={suggestion.label}
                  >
                    {suggestion.label} · {format_duration(suggestion.seconds)}
                  </button>
                </div>
              </div>

              <form
                id="custom-timer-form"
                phx-change="timer_form_changed"
                phx-submit="start_custom_timer"
                class="grid gap-2 sm:grid-cols-[minmax(0,1fr)_7rem_8rem_auto]"
              >
                <input
                  type="text"
                  name="timer[label]"
                  value={@timer_form.label}
                  placeholder="Label (optional)"
                  class="input input-bordered input-sm w-full"
                  aria-label="Timer label"
                />
                <input
                  type="number"
                  name="timer[amount]"
                  value={@timer_form.amount}
                  min="1"
                  step="any"
                  placeholder="Time"
                  required
                  class="input input-bordered input-sm w-full"
                  aria-label="Timer amount"
                />
                <select
                  name="timer[unit]"
                  class="select select-bordered select-sm"
                  aria-label="Timer unit"
                >
                  <option value="seconds" selected={@timer_form.unit == "seconds"}>Seconds</option>
                  <option value="minutes" selected={@timer_form.unit == "minutes"}>Minutes</option>
                  <option value="hours" selected={@timer_form.unit == "hours"}>Hours</option>
                </select>
                <button type="submit" class="btn btn-primary btn-sm">Start</button>
              </form>
              <p :if={@timer_error} class="text-sm text-error">{@timer_error}</p>
            </div>
          </section>

          <details
            :if={length(@sections) > 1 and @ingredient_summary != []}
            id="total-ingredients"
            class="rounded-box border border-base-300"
          >
            <summary class="flex cursor-pointer list-none items-center justify-between gap-2 px-4 py-3">
              <span class="font-display text-lg font-semibold">All ingredients</span>
              <span class="text-xs muted">{length(@ingredient_summary)} items</span>
            </summary>
            <ul class="divide-y divide-base-200 border-t border-base-300 px-4">
              <li :for={line <- @ingredient_summary} class="py-2">
                <span>{line.text}</span>
                <span :if={line.notes} class="text-sm muted"> ({line.notes})</span>
              </li>
            </ul>
          </details>

          <div :if={@sections != []} class="space-y-5">
            <section
              :for={{section, section_index} <- Enum.with_index(@sections)}
              class="overflow-hidden rounded-box border border-base-300"
            >
              <div class="flex items-center gap-3 border-b border-base-300 bg-base-200/50 px-4 py-3">
                <span class="grid size-8 shrink-0 place-items-center rounded-full bg-primary/10 font-display text-sm font-semibold text-primary">
                  {section_index + 1}
                </span>
                <h2 class="font-display text-xl font-semibold">{section.title || "Method"}</h2>
              </div>

              <div class={[
                "grid gap-5 p-4",
                (section.ingredients != [] and section.steps != []) &&
                  "lg:grid-cols-[minmax(0,22rem)_minmax(0,1fr)]"
              ]}>
                <div :if={section.ingredients != []} class="space-y-2">
                  <h3 class="text-sm font-semibold uppercase tracking-wide text-base-content/70">
                    Ingredients
                    <span class="text-xs font-normal normal-case muted">
                      ({length(section.ingredients)} lines)
                    </span>
                  </h3>
                  <ul class={[
                    "grid gap-x-6 gap-y-2 rounded-field bg-base-200/50 p-4 text-sm",
                    section.steps == [] && "sm:grid-cols-2 xl:grid-cols-3"
                  ]}>
                    <li :for={ingredient <- section.ingredients} class="flex gap-2">
                      <span
                        class="mt-2 size-1.5 shrink-0 rounded-full bg-primary/70"
                        aria-hidden="true"
                      ></span>
                      <span>{RecipeIngredient.display(ingredient)}</span>
                    </li>
                  </ul>
                </div>

                <div :if={section.steps != []} class="space-y-3">
                  <h3
                    :if={section.ingredients != []}
                    class="text-sm font-semibold uppercase tracking-wide text-base-content/70"
                  >
                    Steps
                  </h3>
                  <div
                    :for={{step, step_index} <- Enum.with_index(section.steps)}
                    class={[
                      "flex items-start gap-3 rounded-field border p-3 transition",
                      step_checked?(@checked, section_index, step_index) &&
                        "border-base-200 bg-base-200/40 opacity-60"
                    ]}
                  >
                    <input
                      type="checkbox"
                      class="checkbox checkbox-primary checkbox-sm mt-0.5"
                      checked={step_checked?(@checked, section_index, step_index)}
                      phx-click="toggle_step"
                      phx-value-section={section_index}
                      phx-value-step={step_index}
                      aria-label={"Mark step #{step_index + 1} complete"}
                    />
                    <span
                      :if={Instructions.numbering?(section) and step.numbered}
                      class="mt-0.5 grid size-7 shrink-0 place-items-center rounded-full bg-primary/10 font-display text-sm font-semibold text-primary"
                    >{step_index + 1}.</span>
                    <p class={[
                      "min-w-0 flex-1 leading-relaxed",
                      step_checked?(@checked, section_index, step_index) && "line-through"
                    ]}>
                      {step.text}
                    </p>
                  </div>
                </div>
              </div>
            </section>
          </div>

          <section :if={@sections == []} class="rounded-box border border-base-300 p-6">
            <h2 class="font-display text-xl font-semibold">No instructions yet</h2>
            <p class="mt-1 text-sm muted">Edit this recipe to add ingredients and steps.</p>
          </section>
        </div>
      <% else %>
        <div class="space-y-3" aria-busy="true" aria-live="polite">
          <p class="sr-only">Loading cook mode…</p>
          <div class="skeleton-line w-1/3"></div>
          <div class="skeleton-line w-2/3"></div>
        </div>
      <% end %>
    </Layouts.app>
    """
  end

  defp step_checked?(checked, section_index, step_index) do
    MapSet.member?(checked, {section_index, step_index})
  end

  defp total_step_count(sections) do
    sections |> Enum.map(&length(&1.steps)) |> Enum.sum()
  end

  defp progress_percent(checked, sections) do
    total = total_step_count(sections)

    if total == 0 do
      0
    else
      round(MapSet.size(checked) / total * 100)
    end
  end

  defp format_timer(seconds) when is_integer(seconds) and seconds >= 3600 do
    hours = div(seconds, 3600)
    minutes = seconds |> rem(3600) |> div(60)
    secs = rem(seconds, 60)
    "#{hours}:#{pad2(minutes)}:#{pad2(secs)}"
  end

  defp format_timer(seconds) when is_integer(seconds) do
    minutes = div(seconds, 60)
    secs = rem(seconds, 60)
    "#{pad2(minutes)}:#{pad2(secs)}"
  end

  defp format_duration(seconds) when seconds >= 3600 and rem(seconds, 3600) == 0,
    do: "#{div(seconds, 3600)} hr"

  defp format_duration(seconds) when seconds >= 60 and rem(seconds, 60) == 0,
    do: "#{div(seconds, 60)} min"

  defp format_duration(seconds) when seconds >= 60,
    do: "#{div(seconds, 60)} min #{rem(seconds, 60)} sec"

  defp format_duration(seconds), do: "#{seconds} sec"

  defp pad2(value), do: value |> Integer.to_string() |> String.pad_leading(2, "0")

  defp time_summary(recipe) do
    elapsed = Recipe.elapsed_minutes(recipe)
    active = Recipe.active_minutes(recipe)

    cond do
      elapsed > 0 and active > 0 -> "#{active} min active · #{elapsed} min elapsed"
      elapsed > 0 -> "#{elapsed} min elapsed"
      true -> "time unknown"
    end
  end

  defp label(atom), do: atom |> to_string() |> String.replace("_", " ")
end

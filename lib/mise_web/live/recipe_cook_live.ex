defmodule MiseWeb.RecipeCookLive do
  @moduledoc """
  Read-only cooking checklist for one recipe.

  This is the cook surface behind a recipe and the public recipe page at
  `/r/:slug`. Step toggles and timers stay in the LiveView session; neither
  route writes to the database. Private `/recipes/:id/cook` requires a session,
  while the public route is read-only and available without one.
  """

  use MiseWeb, :live_view

  import MiseWeb.RecipeComponents

  alias Mise.Accounts
  alias Mise.Recipes

  alias Mise.Recipes.{
    CookTimers,
    IngredientSummary,
    Instructions,
    JsonLd,
    Recipe,
    RecipeIngredient
  }

  on_mount {__MODULE__, :cook_access}

  def on_mount(:cook_access, params, session, socket) do
    public? = Map.has_key?(params, "slug")
    user = resolve_user(session)

    socket =
      socket
      |> assign(:current_user, user)
      |> assign(:public, public?)

    if public? or not is_nil(user) do
      {:cont, socket}
    else
      {:halt,
       socket
       |> put_flash(:error, "Sign in to continue.")
       |> redirect(to: "/login")}
    end
  end

  defp resolve_user(session) do
    session
    |> Map.get("user_token")
    |> Mise.Accounts.get_user_by_session_token()
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:json_ld, nil)
     |> assign(:recipe, nil)
     |> assign(:sections, [])
     |> assign(:ingredient_summary, [])
     |> assign(:components, [])
     |> assign(:recommendations, [])
     |> assign(:parent, nil)
     |> assign(:checked, MapSet.new())
     |> assign(:timer_suggestions, [])
     |> assign(:timer_open, false)
     |> assign(:timer, nil)
     |> assign(:timer_error, nil)
     |> assign(:timer_form, %{label: "", amount: "", unit: "minutes"})
     |> assign(:ratings, [])
     |> assign(:users_by_id, %{})
     |> assign(:rating_summary, %{
       average: nil,
       count: 0,
       comment_count: 0,
       praise_count: 0,
       comments: []
     })
     |> assign(:my_rating, nil)
     |> assign(:selected_rating, nil)
     |> assign(:rating_comment, "")
     |> assign(:rating_date, Date.to_iso8601(Date.utc_today()))
     |> assign(:rating_errors, [])
     |> assign(:can_delete_rating, false)
     |> assign(:page_title, "Cook")
     |> assign(:active, :recipes)}
  end

  @impl true
  def handle_params(%{"slug" => slug}, _uri, socket) when is_binary(slug) do
    maybe_load_recipe(socket, {:slug, slug})
  end

  def handle_params(%{"id" => id}, _uri, socket) do
    maybe_load_recipe(socket, {:id, id})
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  # Private cook mode keeps its skeleton on the dead render and loads on connect.
  # The public page is server-rendered so its JSON-LD and recipe text are in the
  # initial HTML for importers and no-JS clients.
  defp maybe_load_recipe(socket, lookup) do
    if connected?(socket) or socket.assigns.public do
      load_recipe(socket, lookup)
    else
      {:noreply, socket}
    end
  end

  defp load_recipe(socket, {:id, id}) do
    case parse_id(id) do
      {:ok, integer} -> load_recipe(socket, Recipes.get_recipe(integer))
      :error -> missing_recipe(socket)
    end
  end

  defp load_recipe(socket, {:slug, slug}) do
    load_recipe(socket, Recipes.get_recipe_by_slug(slug))
  end

  defp load_recipe(socket, %Recipe{} = recipe) do
    recipe = Recipes.preload_recipe(recipe)
    ingredients = Recipes.core_ingredients(recipe)
    sections = Instructions.sections(recipe.instructions, ingredients)
    components = Recipes.components(recipe)
    recommendations = Recipes.recommendations(recipe)
    parent = Recipes.parent(recipe)

    json_ld =
      if socket.assigns.public do
        recipe |> Recipes.json_ld(MiseWeb.Endpoint.url()) |> JsonLd.script()
      end

    socket =
      socket
      |> assign(:recipe, recipe)
      |> assign(:sections, sections)
      |> assign(:ingredient_summary, IngredientSummary.summarize(ingredients))
      |> assign(:components, components)
      |> assign(:recommendations, recommendations)
      |> assign(:parent, parent)
      |> assign(:timer_suggestions, CookTimers.suggestions(recipe, sections))
      |> assign(:checked, MapSet.new())
      |> assign(:timer, nil)
      |> assign(:timer_open, false)
      |> assign(:timer_error, nil)
      |> assign(:json_ld, json_ld)
      |> assign(:page_title, "Cook #{recipe.title}")

    if socket.assigns.public do
      {:noreply, socket}
    else
      {:noreply, load_rating_state(socket, recipe)}
    end
  end

  defp load_recipe(socket, _other), do: missing_recipe(socket)

  defp missing_recipe(socket) do
    {:noreply,
     socket
     |> put_flash(:error, "That recipe no longer exists.")
     |> push_navigate(to: ~p"/recipes")}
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

  def handle_event("set_rating", %{"rating" => value}, socket) do
    authorize_rating_event(socket, fn _user ->
      case parse_rating_value(value) do
        {:ok, rating} ->
          {:noreply, assign(socket, selected_rating: rating, rating_errors: [])}

        :error ->
          {:noreply, socket}
      end
    end)
  end

  def handle_event("rating_form_changed", %{"rating" => params}, socket) do
    authorize_rating_event(socket, fn _user ->
      socket =
        socket
        |> assign(:rating_comment, params["comment"] || "")
        |> assign(:rating_date, params["eaten_on"] || socket.assigns.rating_date)

      socket =
        case parse_rating_value(params["rating"]) do
          {:ok, rating} -> assign(socket, :selected_rating, rating)
          :error -> socket
        end

      {:noreply, assign(socket, :rating_errors, [])}
    end)
  end

  def handle_event("rating_form_changed", _params, socket) do
    authorize_rating_event(socket, fn _user -> {:noreply, socket} end)
  end

  def handle_event("save_rating", %{"rating" => params}, socket) do
    authorize_rating_event(socket, fn user -> save_rating(socket, user, params) end)
  end

  def handle_event("save_rating", _params, socket) do
    authorize_rating_event(socket, fn _user ->
      {:noreply, put_flash(socket, :error, "Choose a rating between 0.5 and 5 stars.")}
    end)
  end

  def handle_event("delete_rating", %{"id" => id}, socket) do
    authorize_rating_event(socket, fn user -> delete_rating(socket, user, id) end)
  end

  def handle_event("delete_rating", _params, socket) do
    authorize_rating_event(socket, fn _user ->
      {:noreply, put_flash(socket, :error, "Could not delete that rating.")}
    end)
  end

  defp authorize_event(socket, fun) do
    if socket.assigns.public do
      # Public cook events only change session-local checklist and timer state.
      fun.(socket.assigns.current_user)
    else
      case MiseWeb.LiveAuth.authorize(socket) do
        {:ok, user} -> fun.(user)
        {:error, _reason} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
      end
    end
  end

  defp authorize_rating_event(socket, fun) do
    if socket.assigns.public do
      {:noreply, put_flash(socket, :error, "Sign in to rate recipes.")}
    else
      case MiseWeb.LiveAuth.authorize(socket) do
        {:ok, user} -> fun.(user)
        {:error, _reason} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
      end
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
    <%= if @public do %>
      <Layouts.public flash={@flash} current_user={@current_user} wide>
        <%= if @recipe do %>
          <.cook_screen
            recipe={@recipe}
            sections={@sections}
            ingredient_summary={@ingredient_summary}
            components={@components}
            recommendations={@recommendations}
            parent={@parent}
            checked={@checked}
            timer_suggestions={@timer_suggestions}
            timer_open={@timer_open}
            timer={@timer}
            timer_error={@timer_error}
            timer_form={@timer_form}
            public={true}
            current_user={@current_user}
            ratings={@ratings}
            users_by_id={@users_by_id}
            rating_summary={@rating_summary}
            my_rating={@my_rating}
            selected_rating={@selected_rating}
            rating_comment={@rating_comment}
            rating_date={@rating_date}
            rating_errors={@rating_errors}
            can_delete_rating={@can_delete_rating}
          />
          {json_ld_script(@json_ld)}
        <% else %>
          <.cook_loading />
        <% end %>
      </Layouts.public>
    <% else %>
      <Layouts.app flash={@flash} current_user={@current_user} active={@active} wide>
        <%= if @recipe do %>
          <.cook_screen
            recipe={@recipe}
            sections={@sections}
            ingredient_summary={@ingredient_summary}
            components={@components}
            recommendations={@recommendations}
            parent={@parent}
            checked={@checked}
            timer_suggestions={@timer_suggestions}
            timer_open={@timer_open}
            timer={@timer}
            timer_error={@timer_error}
            timer_form={@timer_form}
            public={false}
            current_user={@current_user}
            ratings={@ratings}
            users_by_id={@users_by_id}
            rating_summary={@rating_summary}
            my_rating={@my_rating}
            selected_rating={@selected_rating}
            rating_comment={@rating_comment}
            rating_date={@rating_date}
            rating_errors={@rating_errors}
            can_delete_rating={@can_delete_rating}
          />
        <% else %>
          <.cook_loading />
        <% end %>
      </Layouts.app>
    <% end %>
    """
  end

  defp json_ld_script(nil), do: nil

  defp json_ld_script(script) do
    Phoenix.HTML.raw(~s(<script type="application/ld+json">#{script}</script>))
  end

  defp cook_loading(assigns) do
    ~H"""
    <div class="space-y-3" aria-busy="true" aria-live="polite">
      <p class="sr-only">Loading cook mode…</p>
      <div class="skeleton-line w-1/3"></div>
      <div class="skeleton-line w-2/3"></div>
    </div>
    """
  end

  attr :recipe, :any, required: true
  attr :sections, :list, required: true
  attr :ingredient_summary, :list, required: true
  attr :components, :list, required: true
  attr :recommendations, :list, required: true
  attr :parent, :any, required: true
  attr :checked, :any, required: true
  attr :timer_suggestions, :list, required: true
  attr :timer_open, :boolean, required: true
  attr :timer, :any, required: true
  attr :timer_error, :any, required: true
  attr :timer_form, :map, required: true
  attr :public, :boolean, required: true
  attr :current_user, :any, default: nil
  attr :ratings, :list, required: true
  attr :users_by_id, :map, required: true
  attr :rating_summary, :map, required: true
  attr :my_rating, :any, required: true
  attr :selected_rating, :any, required: true
  attr :rating_comment, :string, required: true
  attr :rating_date, :string, required: true
  attr :rating_errors, :list, required: true
  attr :can_delete_rating, :boolean, required: true

  defp cook_screen(assigns) do
    ~H"""
    <div class="w-full space-y-6">
      <.page_header>
        <span class="flex flex-wrap items-center gap-2">
          {@recipe.title}
          <.badge :if={not @public} tone={:info}>Cook mode</.badge>
        </span>
        <:subtitle>
          {label(@recipe.role)} · {time_summary(@recipe)} · {@recipe.servings} servings
          <span :if={@recipe.cuisine}> · {@recipe.cuisine}</span>
        </:subtitle>
        <:actions>
          <%= if @public do %>
            <.link navigate={~p"/recipes"} class="btn btn-ghost btn-sm">Browse recipes</.link>
            <.share_link_button id="public-recipe-share-button" url={public_url(@recipe)} />
            <.link
              :if={@current_user}
              navigate={~p"/recipes/#{@recipe.id}"}
              class="btn btn-outline btn-sm"
            >
              Open in app
            </.link>
          <% else %>
            <.link navigate={~p"/recipes"} class="btn btn-ghost btn-sm">All recipes</.link>
            <.link navigate={~p"/recipes/#{@recipe.id}"} class="btn btn-outline btn-sm">
              View recipe
            </.link>
          <% end %>
        </:actions>
      </.page_header>

      <p :if={@parent} class="text-sm muted">
        Part of <.recipe_link recipe={@parent} public={@public} />
      </p>

      <img
        :if={@recipe.image_url}
        src={@recipe.image_url}
        alt={@recipe.title}
        class="max-h-96 w-full rounded-box object-cover"
      />

      <section
        :if={@recipe.notes}
        class="index-card section-accent section-accent-primary p-4 sm:p-5"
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
              class="cook-progress h-full rounded-full bg-primary"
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
        class="index-card overflow-hidden"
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
          class="index-card overflow-hidden"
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

            <div :if={section.steps != []} class="space-y-1">
              <h3
                :if={section.ingredients != []}
                class="mb-2 text-sm font-semibold uppercase tracking-wide text-base-content/70"
              >
                Steps
              </h3>
              <button
                :for={{step, step_index} <- Enum.with_index(section.steps)}
                type="button"
                class={[
                  "step-row group flex w-full items-start gap-3 rounded-field px-2 py-2 text-left",
                  step_checked?(@checked, section_index, step_index) && "opacity-60"
                ]}
                phx-click="toggle_step"
                phx-value-section={section_index}
                phx-value-step={step_index}
                aria-pressed={to_string(step_checked?(@checked, section_index, step_index))}
                aria-label={"Mark step #{step_index + 1} complete"}
              >
                <span
                  class={[
                    "step-check mt-0.5 grid size-5 shrink-0 place-items-center rounded-md border",
                    if(step_checked?(@checked, section_index, step_index),
                      do: "border-primary bg-primary text-primary-content",
                      else: "border-base-300 bg-base-100 group-hover:border-primary/60"
                    )
                  ]}
                  aria-hidden="true"
                >
                  <.icon
                    :if={step_checked?(@checked, section_index, step_index)}
                    name="hero-check"
                    class="size-3.5"
                  />
                </span>
                <span
                  :if={Instructions.numbering?(section) and step.numbered}
                  class="mt-0.5 grid size-6 shrink-0 place-items-center rounded-full bg-primary/10 font-display text-sm font-semibold text-primary"
                >{step_index + 1}.</span>
                <span class={[
                  "min-w-0 flex-1 leading-relaxed",
                  step_checked?(@checked, section_index, step_index) && "line-through"
                ]}>
                  {step.text}
                </span>
              </button>
            </div>
          </div>
        </section>
      </div>

      <section :if={@sections == []} class="rounded-box border border-base-300 p-6">
        <h2 class="font-display text-xl font-semibold">No instructions yet</h2>
        <p class="mt-1 text-sm muted">Edit this recipe to add ingredients and steps.</p>
      </section>

      <section :if={@components != []} class="rounded-box border border-base-300 p-4 sm:p-5">
        <h2 class="font-display text-lg font-semibold">Made of</h2>
        <ul class="mt-2 list-disc space-y-1 pl-6">
          <li :for={component <- @components}>
            <.recipe_link recipe={component.recipe} public={@public} />
          </li>
        </ul>
      </section>

      <section
        :if={@recommendations != []}
        class="rounded-box border border-base-300 p-4 sm:p-5"
      >
        <h2 class="font-display text-lg font-semibold">Serve with</h2>
        <ul class="mt-2 list-disc space-y-1 pl-6">
          <li :for={recommendation <- @recommendations}>
            <.recommendation_target recommendation={recommendation} public={@public} />
          </li>
        </ul>
      </section>

      <section
        :if={not @public}
        id="cook-rating"
        class="index-card space-y-5 p-4 sm:p-5"
      >
        <div>
          <h2 class="font-display text-lg font-semibold">Rating</h2>
          <div class="mt-1 flex flex-wrap items-center gap-2">
            <.rating_stars rating={@rating_summary.average} />
            <span class="font-medium">{format_rating(@rating_summary.average)}</span>
            <span class="text-xs muted">{rating_count_text(@rating_summary.count)}</span>
          </div>
          <p :if={@my_rating} class="mt-1 text-xs muted">
            Your rating: {format_rating(@my_rating.rating)} · {format_date(@my_rating.rating_date)}
          </p>
          <p :if={!@my_rating} class="mt-1 text-xs muted">
            Click the stars to rate and leave a comment.
          </p>
        </div>

        <.rating_form
          my_rating={@my_rating}
          selected_rating={@selected_rating}
          rating_comment={@rating_comment}
          rating_date={@rating_date}
          rating_errors={@rating_errors}
        />

        <.rating_comments
          ratings={@ratings}
          users_by_id={@users_by_id}
          can_delete_rating={@can_delete_rating}
        />
      </section>
    </div>
    """
  end

  attr :recipe, :any, required: true
  attr :public, :boolean, required: true

  defp recipe_link(assigns) do
    ~H"""
    <%= if @public do %>
      <.link href={~p"/r/#{@recipe.slug}"} class="text-primary hover:brightness-90">
        {@recipe.title}
      </.link>
    <% else %>
      <.link navigate={~p"/recipes/#{@recipe.id}"} class="text-primary hover:brightness-90">
        {@recipe.title}
      </.link>
    <% end %>
    """
  end

  attr :recommendation, :map, required: true
  attr :public, :boolean, required: true

  defp recommendation_target(assigns) do
    ~H"""
    <%= case @recommendation.target do %>
      <% %Mise.Recipes.Recipe{} = recipe -> %>
        <.recipe_link recipe={recipe} public={@public} />
      <% %Mise.Ingredients.Ingredient{canonical_name: name} -> %>
        <span>{name}</span>
      <% _other -> %>
    <% end %>
    """
  end

  defp public_url(recipe) do
    String.trim_trailing(MiseWeb.Endpoint.url(), "/") <> ~p"/r/#{recipe.slug}"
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

  defp load_rating_state(socket, recipe) do
    user = socket.assigns.current_user
    ratings = Recipes.list_ratings(recipe.id)
    users_by_id = Map.new(Accounts.list_users(), &{&1.id, &1})
    my_rating = Enum.find(ratings, &(&1.user_id == user.id))

    rating_date =
      case my_rating do
        %{rating_date: %Date{} = date} -> date
        _other -> Date.utc_today()
      end

    socket
    |> assign(:ratings, ratings)
    |> assign(:users_by_id, users_by_id)
    |> assign(:rating_summary, Recipes.rating_summary(recipe.id))
    |> assign(:my_rating, my_rating)
    |> assign(:selected_rating, my_rating && rating_number(my_rating.rating))
    |> assign(:rating_comment, (my_rating && my_rating.comment) || "")
    |> assign(:rating_date, Date.to_iso8601(rating_date))
    |> assign(:rating_errors, [])
    |> assign(:can_delete_rating, Accounts.admin?(user) or recipe.created_by == user.id)
  end

  defp save_rating(socket, user, params) do
    case socket.assigns.recipe do
      %Recipe{} = recipe ->
        attrs = Map.take(params, ["rating", "comment", "eaten_on"])

        case Recipes.rate_recipe(recipe, user, attrs) do
          {:ok, _rating} ->
            {:noreply,
             socket
             |> load_rating_state(recipe)
             |> put_flash(:info, "Rating saved.")}

          {:error, %Ecto.Changeset{} = changeset} ->
            {:noreply,
             socket
             |> assign(:selected_rating, parse_rating_number(params["rating"]))
             |> assign(:rating_comment, params["comment"] || "")
             |> assign(:rating_date, params["eaten_on"] || socket.assigns.rating_date)
             |> assign(:rating_errors, error_messages(changeset))}
        end

      _other ->
        {:noreply, put_flash(socket, :error, "That recipe no longer exists.")}
    end
  end

  defp delete_rating(socket, user, id) do
    case parse_id(id) do
      {:ok, rating_id} ->
        case Recipes.delete_rating(rating_id, user) do
          {:ok, _deleted} ->
            {:noreply, reload_after_rating_delete(socket) |> put_flash(:info, "Rating deleted.")}

          {:error, :not_found} ->
            {:noreply,
             reload_after_rating_delete(socket)
             |> put_flash(:error, "That rating no longer exists.")}

          {:error, :forbidden} ->
            {:noreply,
             put_flash(socket, :error, "Only the recipe owner or an admin can delete a rating.")}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, "Could not delete that rating.")}
        end

      :error ->
        {:noreply, put_flash(socket, :error, "Could not delete that rating.")}
    end
  end

  defp reload_after_rating_delete(socket) do
    case socket.assigns.recipe do
      %Recipe{} = recipe -> load_rating_state(socket, recipe)
      _other -> socket
    end
  end

  defp parse_rating_value(value) do
    case parse_rating_number(value) do
      nil -> :error
      rating -> {:ok, rating}
    end
  end

  defp parse_rating_number(value) when is_binary(value) do
    case Float.parse(String.trim(value)) do
      {number, ""} -> normalize_rating_number(number)
      _error -> nil
    end
  end

  defp parse_rating_number(value) when is_number(value), do: normalize_rating_number(value * 1.0)
  defp parse_rating_number(_value), do: nil

  defp normalize_rating_number(number) when number >= 0.5 and number <= 5 do
    doubled = number * 2

    if abs(doubled - Float.round(doubled)) < 0.0001 do
      Float.round(number, 1)
    end
  end

  defp normalize_rating_number(_number), do: nil

  defp rating_number(nil), do: nil
  defp rating_number(%Decimal{} = value), do: Decimal.to_float(value)
  defp rating_number(value) when is_number(value), do: value * 1.0
  defp rating_number(value), do: parse_rating_number(value)

  defp format_rating(nil), do: "Not rated"

  defp format_rating(rating) do
    case rating_number(rating) do
      nil ->
        "Not rated"

      value ->
        if value == trunc(value) do
          Integer.to_string(trunc(value))
        else
          :erlang.float_to_binary(value, decimals: 1)
        end
    end
  end

  defp rating_count_text(0), do: "No ratings"
  defp rating_count_text(1), do: "1 rating"
  defp rating_count_text(count), do: "#{count} ratings"

  defp format_date(nil), do: nil
  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d %b %Y")

  defp error_messages(%Ecto.Changeset{} = changeset) do
    Enum.map(changeset.errors, fn {field, {message, _opts}} -> "#{field} #{message}" end)
  end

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

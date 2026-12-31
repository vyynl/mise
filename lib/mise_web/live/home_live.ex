defmodule MiseWeb.HomeLive do
  @moduledoc """
  Signed-in dashboard: nutrition (only when the owner displays it), today's
  meals, featured recipes and a compact action strip.

  The page reads through `Mise.Dashboard`; the LiveView only formats. The first
  paint is a skeleton and the summary arrives asynchronously, so mount never
  blocks on the database.
  """

  use MiseWeb, :live_view

  alias Mise.{Dashboard, Planning, Recipes}
  alias Mise.Recipes.Recipe
  alias Mise.Week

  on_mount {MiseWeb.Auth, :current_user}

  @impl true
  def mount(_params, _session, socket) do
    case socket.assigns.current_user do
      nil ->
        socket =
          socket
          |> assign(:page_title, "Recipes from our kitchen")
          |> assign(:active, :home)
          |> assign(:show_nutrition, false)

        {:ok,
         assign_async(socket, :spotlight, fn ->
           {:ok, %{spotlight: Recipes.list_public_recipes() |> Enum.take(6)}}
         end)}

      user ->
        if connected?(socket), do: Planning.subscribe(user.id)

        socket =
          socket
          |> assign(:page_title, "Home")
          |> assign(:active, :home)
          |> assign(:show_nutrition, user.show_nutrition)

        {:ok,
         assign_async(socket, :summary, fn -> {:ok, %{summary: Dashboard.summary(user)}} end)}
    end
  end

  @impl true
  def handle_info(:nutrition_changed, %{assigns: %{current_user: %{} = _user}} = socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} ->
        socket =
          socket
          |> assign(:current_user, user)
          |> assign(:show_nutrition, user.show_nutrition)

        {:noreply,
         assign_async(socket, :summary, fn -> {:ok, %{summary: Dashboard.summary(user)}} end)}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("add_discover", %{"id" => id}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} ->
        recipe_id =
          case Integer.parse(to_string(id)) do
            {n, _} -> n
            :error -> nil
          end

        next_week = Date.add(Mise.Week.start(Date.utc_today()), 7)

        case recipe_id && Mise.WeekPlans.schedule_recipe(recipe_id, next_week, :dinner, user) do
          {:ok, slot} ->
            _ = Mise.ShoppingList.sync_for_plan(slot.week_plan_id)

            {:noreply,
             socket
             |> put_flash(
               :info,
               "Added to dinner on #{Calendar.strftime(slot.date, "%a %d %b")}."
             )
             |> assign_async(:summary, fn -> {:ok, %{summary: Dashboard.summary(user)}} end)}

          _ ->
            {:noreply, put_flash(socket, :error, "Could not add that recipe to next week.")}
        end

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <%= if @current_user do %>
      <Layouts.app flash={@flash} current_user={@current_user} active={@active}>
        <.page_header>
          Good {greeting()}, {@current_user.display_name}
          <:subtitle>
            {Calendar.strftime(Date.utc_today(), "%A, %d %B")} · what's cooking at home today.
          </:subtitle>
          <:actions>
            <.link navigate={~p"/recipes/import"} class="btn btn-ghost btn-sm">
              <.icon name="hero-arrow-down-tray" class="size-4" /> Import
            </.link>
            <.link navigate={~p"/recipes/new"} class="btn btn-primary btn-sm">
              <.icon name="hero-plus" class="size-4" /> Add recipe
            </.link>
          </:actions>
        </.page_header>

        <%= if @summary.ok? do %>
          <div class="mt-6 space-y-6">
            <.nutrition_overview
              :if={@summary.result.nutrition}
              nutrition={@summary.result.nutrition}
            />
            <.today_section summary={@summary.result} />
            <.discover_section recipes={@summary.result.discover_weekly} />
            <.featured_section recipes={@summary.result.featured} />
            <.action_strip summary={@summary.result} />
          </div>
        <% else %>
          <.dashboard_skeleton />
        <% end %>
      </Layouts.app>
    <% else %>
      <Layouts.public flash={@flash} current_user={@current_user}>
        <.public_home spotlight={@spotlight} />
      </Layouts.public>
    <% end %>
    """
  end

  attr :spotlight, :any, required: true

  defp public_home(assigns) do
    ~H"""
    <div class="space-y-10">
      <section class="rounded-box border border-base-300 bg-base-200/50 p-6 sm:p-10">
        <p class="eyebrow">Household recipe notebook</p>
        <h1 class="display-xl mt-2 max-w-2xl">Recipes from our kitchen.</h1>
        <p class="mt-3 max-w-2xl text-base opacity-70">
          A small, shared collection of recipes we actually cook. Browse the public
          recipes, or sign in to plan the week and shop.
        </p>
        <form action={~p"/recipes"} method="get" class="mt-6 flex max-w-xl flex-wrap gap-2">
          <input
            type="search"
            name="q"
            aria-label="Search recipes"
            placeholder="Search recipes or cuisines"
            class="input input-bordered min-w-0 flex-1"
          />
          <button type="submit" class="btn btn-primary">Find a recipe</button>
        </form>
        <div class="mt-4 flex flex-wrap items-center gap-2">
          <.link navigate={~p"/recipes"} class="btn btn-outline btn-sm">Browse all recipes</.link>
          <.link navigate={~p"/login"} class="btn btn-ghost btn-sm">Sign in</.link>
        </div>
      </section>

      <section :if={@spotlight.ok?} class="space-y-5" aria-labelledby="spotlight-heading">
        <div class="flex flex-wrap items-end justify-between gap-2">
          <div>
            <h2 id="spotlight-heading" class="display-lg">In the spotlight</h2>
            <p class="text-sm muted">Recently published recipes from the household.</p>
          </div>
          <.link navigate={~p"/recipes"} class="btn btn-ghost btn-sm">
            All recipes <.icon name="hero-arrow-right" class="size-4" />
          </.link>
        </div>

        <div :if={@spotlight.result == []} class="card border border-base-300 p-6">
          <p class="font-medium">No published recipes yet.</p>
          <p class="mt-1 text-sm opacity-70">
            Recipes marked for public browse will appear here.
          </p>
        </div>

        <%= if @spotlight.result != [] do %>
          <% featured = List.first(@spotlight.result) %>
          <% more = Enum.drop(@spotlight.result, 1) %>

          <.link
            href={~p"/r/#{featured.slug}"}
            class="hl recipe-card index-card grid overflow-hidden lg:grid-cols-[minmax(0,1.25fr)_minmax(0,1fr)]"
          >
            <div class="min-h-64 bg-base-200">
              <img
                :if={featured.image_url}
                src={featured.image_url}
                alt={featured.title}
                class="h-full min-h-64 w-full object-cover"
              />
            </div>
            <div class="flex flex-col justify-center gap-3 p-5 sm:p-8">
              <p class="eyebrow">Featured recipe</p>
              <h3 class="font-display text-3xl font-semibold leading-tight">{featured.title}</h3>
              <p :if={featured.notes} class="line-clamp-3 text-sm opacity-75">
                {MiseWeb.Markdown.plain_text(featured.notes)}
              </p>
              <p class="text-sm opacity-70">
                {time_summary(featured)} · {featured.servings} servings
                <span :if={featured.cuisine}> · {featured.cuisine}</span>
              </p>
              <p class="text-sm font-medium text-primary">View recipe</p>
            </div>
          </.link>

          <div :if={more != []} class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
            <.link
              :for={recipe <- more}
              href={~p"/r/#{recipe.slug}"}
              class="hl recipe-card index-card overflow-hidden"
            >
              <div class="h-40 bg-base-200">
                <img
                  :if={recipe.image_url}
                  src={recipe.image_url}
                  alt={recipe.title}
                  loading="lazy"
                  class="h-full w-full object-cover"
                />
              </div>
              <div class="space-y-1 p-4">
                <h3 class="font-display text-lg font-semibold">{recipe.title}</h3>
                <p class="text-xs opacity-70">
                  {time_summary(recipe)} · {recipe.servings} servings
                  <span :if={recipe.cuisine}> · {recipe.cuisine}</span>
                </p>
                <p :if={recipe.notes} class="line-clamp-2 text-sm opacity-70">
                  {MiseWeb.Markdown.plain_text(recipe.notes)}
                </p>
              </div>
            </.link>
          </div>
        <% end %>
      </section>

      <section :if={!@spotlight.ok?} class="grid gap-4" aria-busy="true">
        <div class="skeleton h-48 w-full rounded-box"></div>
        <div class="grid gap-4 sm:grid-cols-3">
          <div :for={_ <- 1..3} class="skeleton h-40 w-full rounded-box"></div>
        </div>
      </section>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # Nutrition (owner-only; only rendered when the module returned a block)
  # ---------------------------------------------------------------------------

  attr :nutrition, :map, required: true

  defp nutrition_overview(%{nutrition: %{state: :ok}} = assigns) do
    ~H"""
    <section class="index-card p-4 sm:p-5" aria-labelledby="nutrition-heading">
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h2 id="nutrition-heading" class="font-display text-lg font-semibold">Today’s target</h2>
          <p class="text-sm muted">
            Today's planned intake against your daily targets.
          </p>
        </div>
        <.link navigate={~p"/settings/planning?section=goals"} class="btn btn-ghost btn-sm">
          Update targets
        </.link>
      </div>

      <div class="mt-4 grid gap-4 sm:grid-cols-[minmax(0,1fr)_minmax(0,1fr)]">
        <div>
          <p class="eyebrow">Daily calories</p>
          <p class="font-display text-3xl font-semibold tabular-nums">
            {format_macro(@nutrition.daily.total.kcal)}
          </p>
          <p class="text-xs muted">
            target {range_text(@nutrition.target, :kcal, "kcal")} today
          </p>
        </div>

        <div class="space-y-2 border-t border-base-200 pt-3 sm:border-0 sm:pt-0">
          <.macro_row
            label="Protein"
            value={@nutrition.daily.total.protein_g}
            target={@nutrition.target.protein_g}
            target_min={@nutrition.target[:protein_min_g]}
            target_max={@nutrition.target[:protein_max_g]}
            tone={:protein}
          />
          <.macro_row
            label="Carbs"
            value={@nutrition.daily.total.carbs_g}
            target={@nutrition.target.carbs_g}
            target_min={@nutrition.target[:carbs_min_g]}
            target_max={@nutrition.target[:carbs_max_g]}
            tone={:carbs}
          />
          <.macro_row
            label="Fat"
            value={@nutrition.daily.total.fat_g}
            target={@nutrition.target.fat_g}
            target_min={@nutrition.target[:fat_min_g]}
            target_max={@nutrition.target[:fat_max_g]}
            tone={:fat}
          />
        </div>
      </div>

      <p class="mt-3 text-xs muted">
        Includes planned meals and your assumed meals for anything not planned today.
      </p>
    </section>
    """
  end

  defp nutrition_overview(%{nutrition: %{state: state}} = assigns)
       when state in [:goals_off, :goals_incomplete, :no_profile] do
    ~H"""
    <section class="index-card p-4 sm:p-5">
      <div class="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h2 class="font-display text-lg font-semibold">Nutrition targets</h2>
          <p class="text-sm muted">
            <%= case @nutrition.state do %>
              <% :no_profile -> %>
                Set up a planning profile to plan around your goals.
              <% :goals_incomplete -> %>
                Add body metrics or explicit targets to finish setting goals.
              <% _ -> %>
                Goals are off. Turn them on to plan around daily targets.
            <% end %>
          </p>
        </div>
        <.link navigate={~p"/settings/planning?section=goals"} class="btn btn-primary btn-sm">
          Set nutrition targets
        </.link>
      </div>
    </section>
    """
  end

  defp nutrition_overview(assigns), do: ~H""

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :target, :any, required: true
  attr :target_min, :any, default: nil
  attr :target_max, :any, default: nil
  attr :unit, :string, default: "g"
  attr :tone, :atom, required: true, values: [:protein, :carbs, :fat]

  defp macro_row(assigns) do
    assigns = Map.put(assigns, :percent, macro_percent(assigns.value, assigns.target))

    ~H"""
    <div class="grid grid-cols-[4rem_minmax(0,1fr)_7rem] items-center gap-3 text-sm">
      <span class="font-medium">{@label}</span>
      <div
        class="h-1.5 min-w-0 overflow-hidden rounded-full bg-base-200"
        role="progressbar"
        aria-label={"#{@label} toward daily target"}
        aria-valuemin="0"
        aria-valuemax={format_macro(@target)}
        aria-valuenow={format_macro(@value)}
        aria-valuetext={"#{format_macro(@value)} of #{format_macro(@target)} #{@unit}"}
      >
        <div
          class={["h-full rounded-full transition-[width] duration-300", macro_bar_class(@tone)]}
          style={"width: #{@percent}%"}
        >
        </div>
      </div>
      <span class="whitespace-nowrap text-right muted tabular-nums">
        {format_macro(@value)} {@unit} / {format_range(@target_min, @target_max, @target, @unit)}
      </span>
    </div>
    """
  end

  defp macro_bar_class(:protein), do: "bg-primary"
  defp macro_bar_class(:carbs), do: "bg-warning"
  defp macro_bar_class(:fat), do: "bg-accent"

  defp macro_percent(:unknown, _target), do: 0
  defp macro_percent(nil, _target), do: 0

  defp macro_percent(value, target) do
    with {:ok, value} <- macro_decimal(value),
         {:ok, target} <- macro_decimal(target),
         :gt <- Decimal.compare(target, Decimal.new(0)),
         :gt <- Decimal.compare(value, Decimal.new(0)) do
      value
      |> Decimal.div(target)
      |> Decimal.mult(Decimal.new(100))
      |> Decimal.round(0)
      |> Decimal.to_integer()
      |> min(100)
    else
      _other -> 0
    end
  end

  defp macro_decimal(%Decimal{} = value), do: {:ok, value}
  defp macro_decimal(value) when is_integer(value), do: {:ok, Decimal.new(value)}
  defp macro_decimal(value) when is_float(value), do: {:ok, Decimal.from_float(value)}
  defp macro_decimal(_value), do: :error

  # ---------------------------------------------------------------------------
  # Today
  # ---------------------------------------------------------------------------

  attr :summary, :map, required: true

  defp today_section(assigns) do
    ~H"""
    <section class="space-y-3" aria-labelledby="today-heading">
      <div class="flex flex-wrap items-end justify-between gap-2">
        <div>
          <h2 id="today-heading" class="display-lg">Today's meals</h2>
          <p class="text-sm muted">
            {if @summary.week_plan,
              do: "This week's plan, in order.",
              else: "No plan for this week yet."}
          </p>
        </div>
        <.link
          navigate={~p"/plans/#{Date.to_iso8601(@summary.week_start)}"}
          class="btn btn-ghost btn-sm"
        >
          {if @summary.week_plan, do: "Open the week", else: "Plan this week"}
          <.icon name="hero-arrow-right" class="size-4" />
        </.link>
      </div>

      <div :if={@summary.today_meals != []} class="grid gap-3 md:grid-cols-3">
        <.meal_card :for={meal <- @summary.today_meals} meal={meal} />
      </div>

      <div
        :if={@summary.today_meals == [] and @summary.week_plan}
        class="index-card p-4 sm:p-5"
      >
        <.empty_state icon="hero-sun" title="Nothing planned for today">
          Add meals to today's slots, or generate the week.
          <:action>
            <.link
              navigate={~p"/plans/#{Date.to_iso8601(@summary.week_start)}"}
              class="btn btn-primary btn-sm"
            >
              Open today's plan
            </.link>
          </:action>
        </.empty_state>
      </div>

      <div :if={!@summary.week_plan} class="index-card p-4 sm:p-5">
        <.empty_state icon="hero-calendar-days" title="Plan this week">
          Start a week from your planning profile; you can generate a proposal and
          approve it after the waste check.
          <:action>
            <.link navigate={~p"/plans"} class="btn btn-primary btn-sm">Plan this week</.link>
          </:action>
        </.empty_state>
      </div>

      <div :if={@summary.missing_meals != [] and @summary.week_plan} class="flex flex-wrap gap-2">
        <.link
          :for={meal <- @summary.missing_meals}
          navigate={~p"/plans/#{Date.to_iso8601(@summary.week_start)}"}
          class="btn btn-outline btn-sm"
        >
          <.icon name="hero-plus" class="size-4" /> Plan {Week.slot_label(meal) |> String.downcase()}
        </.link>
      </div>
    </section>
    """
  end

  attr :meal, :map, required: true

  defp meal_card(assigns) do
    ~H"""
    <.link
      navigate={@meal.recipe && ~p"/recipes/#{@meal.recipe.id}"}
      class={[
        "hl index-card pressable flex min-w-0 gap-3 overflow-hidden p-3",
        is_nil(@meal.recipe) && "pointer-events-none"
      ]}
    >
      <div class="grid size-20 shrink-0 place-items-center overflow-hidden rounded-field bg-base-200">
        <img
          :if={@meal.recipe && @meal.recipe.image_url}
          src={@meal.recipe.image_url}
          alt=""
          loading="lazy"
          class="size-full object-cover"
        />
        <.icon
          :if={is_nil(@meal.recipe) || is_nil(@meal.recipe.image_url)}
          name="hero-photo"
          class="size-6 text-base-content/30"
        />
      </div>

      <div class="min-w-0 flex-1">
        <div class="flex items-center gap-2">
          <span class="eyebrow">{Week.slot_label(@meal.slot.slot_type)}</span>
          <.badge :if={@meal.slot.source == :leftover} tone={:muted}>leftovers</.badge>
          <.badge :if={@meal.slot.batch_size > 1} tone={:muted}>
            {@meal.slot.batch_size} batches
          </.badge>
        </div>
        <p class="truncate font-display text-lg font-semibold">
          {(@meal.recipe && @meal.recipe.title) || "No recipe yet"}
        </p>
        <p class="truncate text-xs muted">
          {meal_people(@meal)}
        </p>
        <p class="truncate text-xs muted">
          {meal_time(@meal.recipe)}
        </p>
      </div>
    </.link>
    """
  end

  # ---------------------------------------------------------------------------
  # Featured recipes
  # ---------------------------------------------------------------------------

  attr :recipes, :list, required: true

  defp discover_section(assigns) do
    ~H"""
    <section :if={@recipes != []} class="space-y-3" aria-labelledby="discover-weekly-heading">
      <div class="flex flex-wrap items-end justify-between gap-2">
        <div>
          <h2 id="discover-weekly-heading" class="display-lg">Discover Weekly</h2>
          <p class="text-sm muted">A fresh rotation of recipes ready to add to next week.</p>
        </div>
      </div>
      <div class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
        <article :for={recipe <- @recipes} class="index-card flex flex-col gap-2 p-4">
          <.link navigate={~p"/recipes/#{recipe.id}"} class="font-display text-lg font-semibold link">
            {recipe.title}
          </.link>
          <p class="text-xs muted">
            {recipe.servings} servings · {recipe.cuisine || "cuisine unknown"}
          </p>
          <p :if={recipe.notes} class="line-clamp-2 text-sm opacity-75">
            {MiseWeb.Markdown.plain_text(recipe.notes)}
          </p>
          <button
            type="button"
            class="btn btn-outline btn-sm mt-auto"
            phx-click="add_discover"
            phx-value-id={recipe.id}
          >
            Add to next week
          </button>
        </article>
      </div>
    </section>
    """
  end

  attr :recipes, :list, required: true

  defp featured_section(assigns) do
    ~H"""
    <section :if={@recipes != []} class="space-y-3" aria-labelledby="featured-heading">
      <div class="flex items-end justify-between gap-2">
        <div>
          <h2 id="featured-heading" class="display-lg">From the kitchen</h2>
          <p class="text-sm muted">Recent public recipes, minus what's already planned.</p>
        </div>
        <.link navigate={~p"/recipes"} class="btn btn-ghost btn-sm">All recipes</.link>
      </div>

      <div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <.link
          :for={recipe <- @recipes}
          navigate={~p"/recipes/#{recipe.id}"}
          class="hl recipe-card index-card pressable group overflow-hidden"
        >
          <img
            :if={recipe.image_url}
            src={recipe.image_url}
            alt=""
            loading="lazy"
            class="h-32 w-full object-cover"
          />
          <div class="space-y-1 p-3">
            <p class="line-clamp-2 font-display text-base font-semibold group-hover:text-primary">
              {recipe.title}
            </p>
            <p class="truncate text-xs muted">
              {label(recipe.role)} · {recipe.cuisine || "no cuisine"} · {time_summary(recipe)}
            </p>
          </div>
        </.link>
      </div>
    </section>
    """
  end

  # ---------------------------------------------------------------------------
  # Action strip
  # ---------------------------------------------------------------------------

  attr :summary, :map, required: true

  defp action_strip(assigns) do
    ~H"""
    <section class="index-card flex flex-wrap items-center gap-x-4 gap-y-2 px-4 py-3 text-sm">
      <.link
        navigate={~p"/shopping"}
        class="hl flex items-center gap-2 rounded-field px-1.5 py-1 font-medium"
      >
        <.icon name="hero-shopping-cart" class="size-4 text-primary" />
        <span>{@summary.shopping.to_buy} to buy</span>
        <span :if={@summary.shopping.bought > 0} class="muted">
          · {@summary.shopping.bought} bought
        </span>
      </.link>
      <span class="hidden h-4 w-px bg-base-300 sm:block" aria-hidden="true" />
      <.link
        navigate={~p"/recipes/import"}
        class="hl flex items-center gap-2 rounded-field px-1.5 py-1"
      >
        <.icon name="hero-arrow-down-tray" class="size-4" /> Import a recipe
      </.link>
      <span class="hidden h-4 w-px bg-base-300 sm:block" aria-hidden="true" />
      <.link
        navigate={~p"/settings/planning"}
        class="hl flex items-center gap-2 rounded-field px-1.5 py-1"
      >
        <.icon name="hero-adjustments-horizontal" class="size-4" /> Configure
      </.link>
    </section>
    """
  end

  defp dashboard_skeleton(assigns) do
    ~H"""
    <div class="mt-6 space-y-6" aria-busy="true" aria-live="polite">
      <p class="sr-only">Loading your dashboard…</p>
      <div class="index-card space-y-3 p-5">
        <div class="skeleton-line w-32"></div>
        <div class="skeleton-line w-2/3"></div>
        <div class="skeleton-line w-1/2"></div>
      </div>
      <div class="grid gap-3 lg:grid-cols-2">
        <div :for={_ <- 1..2} class="index-card h-28 animate-pulse"></div>
      </div>
    </div>
    """
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp greeting do
    case Time.utc_now().hour do
      hour when hour < 12 -> "morning"
      hour when hour < 18 -> "afternoon"
      _ -> "evening"
    end
  end

  defp meal_people(meal) do
    [meal.eater && "#{meal.eater} eats", meal.cook && "cooked by #{meal.cook}"]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp meal_time(nil), do: "No recipe yet"
  defp meal_time(recipe), do: time_summary(recipe)

  defp time_summary(recipe) do
    total = Recipe.elapsed_minutes(recipe)
    if total > 0, do: "#{total} min", else: "time unknown"
  end

  defp label(atom), do: atom |> to_string() |> String.replace("_", " ")

  defp range_text(target, key, unit) do
    min = target[:"#{key}_min"]
    max = target[:"#{key}_max"]
    format_range(min, max, target[key], unit)
  end

  defp format_range(%Decimal{} = min, %Decimal{} = max, _target, unit) do
    "#{format_macro(min)}–#{format_macro(max)} #{unit}"
  end

  defp format_range(_min, _max, target, unit), do: "#{format_macro(target)} #{unit}"

  defp format_macro(:unknown), do: "unknown"
  defp format_macro(nil), do: "unknown"

  defp format_macro(%Decimal{} = value),
    do: value |> Decimal.round(0) |> Decimal.to_string(:normal)

  defp format_macro(value) when is_float(value), do: :erlang.float_to_binary(value, decimals: 0)
  defp format_macro(value), do: to_string(value)
end

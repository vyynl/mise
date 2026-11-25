defmodule MiseWeb.HomeLive do
  @moduledoc """
  Signed-in dashboard: nutrition (only when the owner displays it), today's
  meals, featured recipes and a compact action strip.

  The page reads through `Mise.Dashboard`; the LiveView only formats. The first
  paint is a skeleton and the summary arrives asynchronously, so mount never
  blocks on the database.
  """

  use MiseWeb, :live_view

  alias Mise.Dashboard
  alias Mise.Planning
  alias Mise.Recipes.Recipe
  alias Mise.Week

  on_mount {MiseWeb.Auth, :require_authenticated}

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    if connected?(socket), do: Planning.subscribe(user.id)

    socket =
      socket
      |> assign(:page_title, "Home")
      |> assign(:active, :home)
      |> assign(:show_nutrition, user.show_nutrition)

    {:ok, assign_async(socket, :summary, fn -> {:ok, %{summary: Dashboard.summary(user)}} end)}
  end

  @impl true
  def handle_info(:nutrition_changed, socket) do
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
  def render(assigns) do
    ~H"""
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
          <.nutrition_overview :if={@summary.result.nutrition} nutrition={@summary.result.nutrition} />
          <.today_section summary={@summary.result} />
          <.featured_section recipes={@summary.result.featured} />
          <.action_strip summary={@summary.result} />
        </div>
      <% else %>
        <.dashboard_skeleton />
      <% end %>
    </Layouts.app>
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
            Daily calories first, then protein. Carbs and fat stay as notes.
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
            of {format_macro(@nutrition.target.kcal)} kcal today
          </p>
        </div>

        <div class="border-t border-base-200 pt-3 sm:border-0 sm:pt-0">
          <.macro_bar
            label="Protein"
            value={@nutrition.daily.total.protein_g}
            target={@nutrition.target.protein_g}
            tone="primary"
          />
          <p class="mt-2 text-xs muted">
            Carbs {format_macro(@nutrition.daily.total.carbs_g)} g <span aria-hidden="true">·</span>
            Fat {format_macro(@nutrition.daily.total.fat_g)} g
          </p>
        </div>
      </div>

      <dl class="mt-4 grid grid-cols-2 gap-3 text-sm">
        <div>
          <dt class="eyebrow">This week</dt>
          <dd>{format_macro(@nutrition.weekly.total.kcal)} kcal</dd>
        </div>
        <div>
          <dt class="eyebrow">Weekly target</dt>
          <dd>{format_macro(@nutrition.weekly.target.kcal)} kcal</dd>
        </div>
      </dl>

      <p class="mt-3 text-xs muted">
        Includes planned meals and your assumed meals for anything not planned today.
        Weekly targets are the daily target × 7.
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
  attr :tone, :string, default: "primary"

  defp macro_bar(assigns) do
    assigns = assign(assigns, :pct, percent(assigns.value, assigns.target))

    ~H"""
    <div>
      <div class="flex items-baseline justify-between gap-2 text-sm">
        <span class="font-medium">{@label}</span>
        <span class="muted tabular-nums">
          {format_macro(@value)} / {format_macro(@target)}
        </span>
      </div>
      <progress
        class={["progress mt-1 h-2", @tone == "primary" && "progress-primary"]}
        value={@pct}
        max="100"
        aria-label={"#{@label} progress"}
      >
        {@pct}%
      </progress>
    </div>
    """
  end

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

      <div :if={@summary.today_meals != []} class="grid gap-3 lg:grid-cols-2">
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
        "index-card pressable flex min-w-0 gap-3 overflow-hidden p-3",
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
          class="index-card pressable group overflow-hidden"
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
      <.link navigate={~p"/shopping"} class="flex items-center gap-2 font-medium">
        <.icon name="hero-shopping-cart" class="size-4 text-primary" />
        <span>{@summary.shopping.to_buy} to buy</span>
        <span :if={@summary.shopping.bought > 0} class="muted">
          · {@summary.shopping.bought} bought
        </span>
      </.link>
      <span class="hidden h-4 w-px bg-base-300 sm:block" aria-hidden="true" />
      <.link navigate={~p"/recipes/import"} class="flex items-center gap-2">
        <.icon name="hero-arrow-down-tray" class="size-4" /> Import a recipe
      </.link>
      <span class="hidden h-4 w-px bg-base-300 sm:block" aria-hidden="true" />
      <.link navigate={~p"/settings/planning"} class="flex items-center gap-2">
        <.icon name="hero-adjustments-horizontal" class="size-4" /> Planning
      </.link>
      <span class="hidden h-4 w-px bg-base-300 sm:block" aria-hidden="true" />
      <.link navigate={~p"/settings/security"} class="flex items-center gap-2">
        <.icon name="hero-shield-check" class="size-4" /> Security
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

  defp format_macro(%Decimal{} = value),
    do: value |> Decimal.round(0) |> Decimal.to_string(:normal)

  defp format_macro(value) when is_float(value), do: :erlang.float_to_binary(value, decimals: 0)
  defp format_macro(value), do: to_string(value)

  defp percent(value, %Decimal{} = target) do
    percent(value, Decimal.to_float(target))
  end

  defp percent(value, target) when is_number(target) and target > 0 do
    value = if is_struct(value, Decimal), do: Decimal.to_float(value), else: value
    value |> Kernel./(target) |> Kernel.*(100) |> min(100) |> round()
  end

  defp percent(_value, _target), do: 0
end

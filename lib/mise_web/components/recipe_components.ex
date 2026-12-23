defmodule MiseWeb.RecipeComponents do
  @moduledoc """
  Shared recipe card, tag-chip and layout-toggle markup.

  Used by the recipe catalog and public/signed-in cookbook pages so list and
  grid views keep one interaction and surface language.
  """

  use MiseWeb, :html

  alias Mise.Recipes.Recipe

  @doc "List/grid toggle with a remembered client-side preference."
  attr :id, :string, required: true
  attr :view, :string, required: true
  attr :view_key, :string, required: true
  attr :label, :string, default: "Recipe layout"
  attr :class, :any, default: nil

  def view_toggle(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "segmented-toggle inline-flex h-8 items-center rounded-field border border-base-300 bg-base-200/60 p-0.5",
        @class
      ]}
      role="group"
      aria-label={@label}
      phx-hook="ViewPreference"
      data-view-key={@view_key}
      data-current-view={@view}
    >
      <button
        type="button"
        phx-click="set_view"
        phx-value-view="list"
        data-view-option="list"
        class="btn btn-ghost btn-xs gap-1"
        aria-pressed={to_string(@view == "list")}
        aria-label="List view"
        title="List view"
      >
        <.icon name="hero-list-bullet" class="size-3.5" />
        <span class="hidden sm:inline">List</span>
      </button>
      <button
        type="button"
        phx-click="set_view"
        phx-value-view="grid"
        data-view-option="grid"
        class="btn btn-ghost btn-xs gap-1"
        aria-pressed={to_string(@view == "grid")}
        aria-label="Grid view"
        title="Grid view"
      >
        <.icon name="hero-squares-2x2" class="size-3.5" />
        <span class="hidden sm:inline">Grid</span>
      </button>
    </div>
    """
  end

  @doc """
  A whole-card recipe link in list or grid layout.

  Pass `show_tags` and filter state to render the clickable meal/role/cuisine
  chips used by the recipe catalog. Cookbook pages omit chips and keep cuisine
  in the metadata line instead.
  """
  attr :recipe, :any, required: true
  attr :layout, :string, required: true
  attr :mode, :atom, values: [:app, :public], required: true
  attr :show_tags, :boolean, default: false
  attr :meal_tag, :string, default: ""
  attr :role, :string, default: ""
  attr :cuisine, :string, default: ""
  attr :meta_cuisine, :boolean, default: true
  attr :heading_level, :integer, default: 2

  def recipe_card(assigns) do
    assigns =
      assigns
      |> assign(:open_path, open_path(assigns))
      |> assign(:external_path, ~p"/r/#{assigns.recipe.slug}")
      |> assign(:meal_tags, meal_tags(assigns.recipe))

    ~H"""
    <%= if @layout == "list" do %>
      <article class="recipe-card group relative flex flex-wrap items-center gap-3 rounded-field px-2 py-3">
        <.card_link
          mode={@mode}
          path={@open_path}
          title={@recipe.title}
          class="absolute inset-0 z-0 rounded-field"
        />

        <div class="pointer-events-none relative z-10 flex min-w-0 flex-1 items-center gap-3">
          <div class="grid size-14 shrink-0 place-items-center overflow-hidden rounded-field bg-base-200">
            <img
              :if={@recipe.image_url}
              src={@recipe.image_url}
              alt=""
              loading="lazy"
              class="size-full object-cover"
            />
            <.icon
              :if={!@recipe.image_url}
              name="hero-photo"
              class="size-5 text-base-content/30"
            />
          </div>

          <div class="min-w-0 flex-1 space-y-1">
            <div class="flex flex-wrap items-center gap-2">
              <.card_heading level={@heading_level} class="font-medium">
                {@recipe.title}
              </.card_heading>
              <.badge :if={@recipe.public and @mode == :app} tone={:success}>public</.badge>
              <.badge :if={@meal_tags == []} tone={:warning}>unplanned</.badge>
            </div>
            <p class="text-xs muted">
              {@recipe.servings} servings · {time_summary(@recipe)}<span :if={
                @meta_cuisine and present?(@recipe.cuisine)
              }> · {@recipe.cuisine}</span>
            </p>
            <div
              :if={@show_tags}
              class="pointer-events-auto relative z-20 flex flex-wrap gap-1 pt-0.5"
            >
              <.recipe_tag_chips
                recipe={@recipe}
                meal_tag={@meal_tag}
                role={@role}
                cuisine={@cuisine}
              />
            </div>
          </div>
        </div>

        <div :if={@recipe.public and @mode == :app} class="relative z-20 flex items-center gap-1">
          <a
            href={@external_path}
            target="_blank"
            rel="noopener"
            class="btn btn-ghost btn-sm"
            aria-label={"Open public page for #{@recipe.title} in a new tab"}
            title="Open public page in a new tab"
          >
            <.icon name="hero-arrow-top-right-on-square" class="size-4" />
          </a>
        </div>
      </article>
    <% else %>
      <article class="recipe-card group relative flex h-full flex-col overflow-hidden rounded-box border border-base-300 bg-base-100 transition hover:border-primary/50">
        <.card_link
          mode={@mode}
          path={@open_path}
          title={@recipe.title}
          class="absolute inset-0 z-0"
        />

        <div class="pointer-events-none relative z-10 flex h-full flex-col">
          <div class="h-40 bg-base-200">
            <img
              :if={@recipe.image_url}
              src={@recipe.image_url}
              alt=""
              loading="lazy"
              class="h-full w-full object-cover"
            />
          </div>
          <div class="flex flex-1 flex-col gap-2 p-4">
            <div class="flex flex-wrap items-center gap-2">
              <.card_heading
                level={@heading_level}
                class="font-display text-lg font-semibold"
              >
                {@recipe.title}
              </.card_heading>
              <.badge :if={@recipe.public and @mode == :app} tone={:success}>public</.badge>
              <.badge :if={@meal_tags == []} tone={:warning}>unplanned</.badge>
            </div>
            <p :if={@recipe.notes} class="line-clamp-2 text-sm opacity-70">{@recipe.notes}</p>
            <p class="text-xs muted">
              {@recipe.servings} servings · {time_summary(@recipe)}<span :if={
                @meta_cuisine and present?(@recipe.cuisine)
              }> · {@recipe.cuisine}</span>
            </p>
            <div
              :if={@show_tags}
              class="pointer-events-auto relative z-20 mt-auto flex flex-wrap gap-1 pt-1"
            >
              <.recipe_tag_chips
                recipe={@recipe}
                meal_tag={@meal_tag}
                role={@role}
                cuisine={@cuisine}
              />
            </div>
          </div>
        </div>

        <a
          :if={@recipe.public and @mode == :app}
          href={@external_path}
          target="_blank"
          rel="noopener"
          class="btn btn-ghost btn-xs absolute right-2 top-2 z-20 bg-base-100/90"
          aria-label={"Open public page for #{@recipe.title} in a new tab"}
          title="Open public page in a new tab"
        >
          <.icon name="hero-arrow-top-right-on-square" class="size-3.5" />
        </a>
      </article>
    <% end %>
    """
  end

  attr :mode, :atom, required: true
  attr :path, :string, required: true
  attr :title, :string, required: true
  attr :class, :any, default: nil

  defp card_link(assigns) do
    ~H"""
    <%= if @mode == :app do %>
      <.link navigate={@path} class={@class} aria-label={"Open #{@title}"}>
        <span class="sr-only">Open {@title}</span>
      </.link>
    <% else %>
      <.link href={@path} class={@class} aria-label={"Open #{@title}"}>
        <span class="sr-only">Open {@title}</span>
      </.link>
    <% end %>
    """
  end

  attr :level, :integer, default: 2
  attr :class, :any, default: nil
  slot :inner_block, required: true

  defp card_heading(assigns) do
    ~H"""
    <%= if @level == 3 do %>
      <h3 class={@class}>{render_slot(@inner_block)}</h3>
    <% else %>
      <h2 class={@class}>{render_slot(@inner_block)}</h2>
    <% end %>
    """
  end

  attr :recipe, :any, required: true
  attr :meal_tag, :string, default: ""
  attr :role, :string, default: ""
  attr :cuisine, :string, default: ""

  def recipe_tag_chips(assigns) do
    assigns = assign(assigns, :meal_tags, meal_tags(assigns.recipe))

    ~H"""
    <div class="flex flex-wrap gap-1">
      <button
        :for={tag <- @meal_tags}
        type="button"
        phx-click="filter_meal"
        phx-value-meal={meal_filter_value(tag)}
        class={tag_chip_class(meal_tag_class(tag), @meal_tag == meal_filter_value(tag))}
        aria-pressed={to_string(@meal_tag == meal_filter_value(tag))}
        title={"Filter by #{meal_label(tag)}"}
      >
        {meal_label(tag)}
      </button>
      <button
        type="button"
        phx-click="filter_role"
        phx-value-role={Atom.to_string(@recipe.role)}
        class={tag_chip_class(role_tag_class(), @role == Atom.to_string(@recipe.role))}
        aria-pressed={to_string(@role == Atom.to_string(@recipe.role))}
        title={"Filter by #{label(@recipe.role)}"}
      >
        {label(@recipe.role)}
      </button>
      <button
        :if={present?(@recipe.cuisine)}
        type="button"
        phx-click="filter_cuisine"
        phx-value-cuisine={@recipe.cuisine}
        class={tag_chip_class(cuisine_tag_class(), cuisine_active?(@cuisine, @recipe.cuisine))}
        aria-pressed={to_string(cuisine_active?(@cuisine, @recipe.cuisine))}
        title={"Filter by #{@recipe.cuisine}"}
      >
        {@recipe.cuisine}
      </button>
    </div>
    """
  end

  @doc "Read-only five-star row with half-star fill clipping."
  attr :rating, :any, default: nil

  def rating_stars(assigns) do
    ~H"""
    <span class="inline-flex items-center gap-0.5" aria-hidden="true">
      <span :for={index <- 1..5} class="relative inline-grid size-4 shrink-0 place-items-center">
        <.star_shape class="block size-4 text-base-content/25" />
        <span
          class="absolute inset-y-0 left-0 overflow-hidden"
          style={"width: #{star_fill(@rating, index)}%"}
        >
          <.star_shape filled class="block size-4 text-warning" />
        </span>
      </span>
    </span>
    """
  end

  attr :filled, :boolean, default: false
  attr :class, :any, default: nil

  defp star_shape(assigns) do
    ~H"""
    <svg
      viewBox="0 0 24 24"
      class={@class}
      fill={if @filled, do: "currentColor", else: "none"}
      stroke="currentColor"
      stroke-width="1.5"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M11.48 3.499a.562.562 0 0 1 1.04 0l2.125 5.111a.563.563 0 0 0 .475.345l5.518.442c.499.04.701.663.321.988l-4.204 3.602a.563.563 0 0 0-.182.557l1.285 5.385a.562.562 0 0 1-.84.61l-4.725-2.885a.562.562 0 0 0-.586 0L6.982 20.54a.562.562 0 0 1-.84-.61l1.285-5.386a.562.562 0 0 0-.182-.557l-4.204-3.602a.562.562 0 0 1 .321-.988l5.518-.442a.563.563 0 0 0 .475-.345L11.48 3.5Z" />
    </svg>
    """
  end

  @doc "Half-star rating picker with hover preview."
  attr :rating, :any, default: nil

  def rating_picker(assigns) do
    ~H"""
    <div
      id="recipe-rating-picker"
      class="rating-picker inline-flex items-center gap-0.5"
      role="group"
      aria-label="Choose star rating"
      phx-hook="RatingPicker"
      data-rating-current={@rating || ""}
    >
      <div :for={index <- 1..5} class="rating-star relative inline-flex">
        <span class="pointer-events-none relative inline-grid size-8 shrink-0 place-items-center">
          <.star_shape class="block size-7 text-base-content/25" />
          <span
            class="rating-fill absolute inset-y-0 left-0 overflow-hidden"
            data-star-fill
            data-star-index={index}
            style={"width: #{star_fill(@rating, index)}%"}
          >
            <.star_shape filled class="block size-7 text-warning" />
          </span>
        </span>
        <button
          type="button"
          class="absolute inset-y-0 left-0 w-1/2 cursor-pointer"
          phx-click="set_rating"
          phx-value-rating={index - 0.5}
          data-rating-value={index - 0.5}
          aria-label={"Rate #{format_rating(index - 0.5)} of 5 stars"}
          title={"Rate #{format_rating(index - 0.5)} of 5 stars"}
        ></button>
        <button
          type="button"
          class="absolute inset-y-0 right-0 w-1/2 cursor-pointer"
          phx-click="set_rating"
          phx-value-rating={index}
          data-rating-value={index}
          aria-label={"Rate #{format_rating(index)} of 5 stars"}
          title={"Rate #{format_rating(index)} of 5 stars"}
        ></button>
      </div>
    </div>
    """
  end

  @doc "Create/update rating form with eaten-on date and optional comment."
  attr :my_rating, :any, required: true
  attr :selected_rating, :any, required: true
  attr :rating_comment, :string, required: true
  attr :rating_date, :string, required: true
  attr :rating_errors, :list, required: true

  def rating_form(assigns) do
    ~H"""
    <form
      id="recipe-rating-form"
      phx-change="rating_form_changed"
      phx-submit="save_rating"
      class="space-y-3"
    >
      <div>
        <p class="text-[0.8125rem] font-medium">Your rating</p>
        <div class="mt-1.5 flex flex-wrap items-center gap-3">
          <.rating_picker rating={@selected_rating} />
          <span class="text-sm muted" data-rating-label>
            {if @selected_rating,
              do: "#{format_rating(@selected_rating)} of 5 stars",
              else: "Choose 0.5 to 5 stars"}
          </span>
        </div>
        <input
          type="hidden"
          name="rating[rating]"
          value={@selected_rating && format_rating(@selected_rating)}
        />
      </div>
      <div class="grid gap-3 sm:grid-cols-[11rem_minmax(0,1fr)] sm:items-start">
        <.field for="recipe-rating-eaten-on" label="Eaten on" hint="Defaults to today.">
          <input
            id="recipe-rating-eaten-on"
            type="date"
            name="rating[eaten_on]"
            value={@rating_date}
            max={Date.to_iso8601(Date.utc_today())}
            required
            class="input input-bordered w-full"
          />
        </.field>
        <.field for="recipe-rating-comment" label="Comment" hint="Optional.">
          <textarea
            id="recipe-rating-comment"
            name="rating[comment]"
            rows="3"
            placeholder="What did you think?"
            class="textarea textarea-bordered w-full"
          >{@rating_comment}</textarea>
        </.field>
      </div>
      <p :for={message <- @rating_errors} class="text-sm text-error">{message}</p>
      <div class="form-actions">
        <button type="submit" class="btn btn-primary btn-sm" phx-disable-with="Saving…">
          {if @my_rating, do: "Update rating", else: "Save rating"}
        </button>
      </div>
    </form>
    """
  end

  @doc "Household ratings list with optional moderation controls."
  attr :ratings, :list, required: true
  attr :users_by_id, :map, required: true
  attr :can_delete_rating, :boolean, default: false
  attr :heading, :string, default: "All ratings"
  attr :class, :any, default: nil

  def rating_comments(assigns) do
    ~H"""
    <div class={["border-t border-base-200 pt-4", @class]}>
      <h3 class="font-display text-lg font-semibold">{@heading}</h3>
      <p :if={@ratings == []} class="mt-1 text-sm muted">No ratings yet.</p>
      <ul :if={@ratings != []} class="mt-2 divide-y divide-base-200">
        <li :for={rating <- @ratings} id={"recipe-rating-#{rating.id}"} class="py-3">
          <div class="flex flex-wrap items-center justify-between gap-2">
            <span class="font-medium">{user_name(rating.user_id, @users_by_id)}</span>
            <div class="flex items-center gap-1">
              <span class="text-xs muted">{format_date(rating.rating_date)}</span>
              <button
                :if={@can_delete_rating}
                type="button"
                class="btn btn-ghost btn-xs h-6 w-6 min-h-0 min-w-0 p-0"
                phx-click="delete_rating"
                phx-value-id={rating.id}
                data-confirm="Delete this rating?"
                aria-label={"Delete rating by #{user_name(rating.user_id, @users_by_id)}"}
                title="Delete rating"
              >
                <.icon name="hero-x-mark" class="size-3.5" />
              </button>
            </div>
          </div>
          <div class="mt-1 flex items-center gap-2">
            <.rating_stars rating={rating.rating} />
            <span class="text-xs muted">{format_rating(rating.rating)}</span>
          </div>
          <p :if={rating.comment} class="mt-1 whitespace-pre-line text-sm">
            {rating.comment}
          </p>
        </li>
      </ul>
    </div>
    """
  end

  defp rating_number(nil), do: nil
  defp rating_number(%Decimal{} = value), do: Decimal.to_float(value)
  defp rating_number(value) when is_number(value), do: value * 1.0
  defp rating_number(value) when is_binary(value), do: parse_rating_number(value)
  defp rating_number(_value), do: nil

  defp parse_rating_number(value) do
    case Float.parse(String.trim(value)) do
      {number, ""} -> number
      _error -> nil
    end
  end

  defp star_fill(rating, index) do
    case rating_number(rating) do
      nil ->
        0

      value ->
        value
        |> Kernel.-(index - 1)
        |> max(0.0)
        |> min(1.0)
        |> Kernel.*(100)
        |> round()
    end
  end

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

  defp format_date(nil), do: nil
  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d %b %Y")

  defp user_name(user_id, users_by_id) do
    case Map.get(users_by_id, user_id) do
      %{display_name: name} when is_binary(name) -> name
      _other -> "Household member"
    end
  end

  defp open_path(%{mode: :app, recipe: recipe}), do: ~p"/recipes/#{recipe.id}"
  defp open_path(%{mode: :public, recipe: recipe}), do: ~p"/r/#{recipe.slug}"

  defp meal_tags(recipe) do
    [
      meal_breakfast: "Breakfast",
      meal_lunch: "Lunch",
      meal_dinner: "Dinner",
      meal_snacks: "Snacks"
    ]
    |> Enum.filter(fn {field, _label} -> Map.get(recipe, field) end)
    |> Enum.map(&elem(&1, 0))
  end

  defp meal_label(:meal_breakfast), do: "Breakfast"
  defp meal_label(:meal_lunch), do: "Lunch"
  defp meal_label(:meal_dinner), do: "Dinner"
  defp meal_label(:meal_snacks), do: "Snacks"
  defp meal_label(other), do: to_string(other)

  defp meal_filter_value(:meal_breakfast), do: "breakfast"
  defp meal_filter_value(:meal_lunch), do: "lunch"
  defp meal_filter_value(:meal_dinner), do: "dinner"
  defp meal_filter_value(:meal_snacks), do: "snacks"

  defp role_tag_class do
    "border-base-300 bg-base-200 text-base-content/80"
  end

  defp cuisine_tag_class do
    "border-violet-200 bg-violet-100 text-violet-900 dark:border-violet-700/60 dark:bg-violet-900/30 dark:text-violet-100"
  end

  defp tag_chip_class(color_class, active?) do
    [
      "chip badge badge-sm cursor-pointer whitespace-nowrap border capitalize",
      color_class,
      active? && "is-selected"
    ]
  end

  defp cuisine_active?("", _cuisine), do: false

  defp cuisine_active?(left, right) do
    String.downcase(left) == String.downcase(right)
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp time_summary(recipe) do
    total = Recipe.elapsed_minutes(recipe)
    if total > 0, do: "#{total} min", else: "time unknown"
  end

  defp label(atom), do: atom |> to_string() |> String.replace("_", " ")
end

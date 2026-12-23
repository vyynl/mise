defmodule MiseWeb.RecipeLive do
  @moduledoc """
  Signed-in recipe surfaces: preview (`/recipes/:id`), inline section editor
  (`/recipes/:id/edit`), create (`/recipes/new`), and delete behind a
  confirmation. Cook mode lives at `/recipes/:id/cook`.

  Meal tags are four explicit checkboxes, separate from the culinary `role`.
  They decide planner eligibility; the form always sends a value for each tag,
  so clearing every box really clears the tags and the page warns that the
  recipe will not be planned. New recipes start from their role's tags.
  """

  use MiseWeb, :live_view

  alias Mise.Accounts
  alias Mise.Cookbooks
  alias Mise.Ingredients.Matcher
  alias Mise.Recipes

  alias Mise.Recipes.{
    Importer,
    IngredientParser,
    IngredientSummary,
    Instructions,
    Measurement,
    Recipe,
    RecipeIngredient
  }

  alias Mise.{ShoppingList, Week, WeekPlans}

  on_mount {MiseWeb.Auth, :require_authenticated}

  @tag_fields ~w(meal_breakfast meal_lunch meal_dinner meal_snacks)

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:recipe, nil)
      |> assign(:ingredients, [])
      |> assign(:ingredient_summary, [])
      |> assign(:sections, [])
      |> assign(:edit_sections, [blank_section()])
      |> assign(:raw_baseline, %{raw_ingredients: "", instructions: ""})
      |> assign(:form, new_form())
      |> assign(:errors, [])
      |> assign(:tags_source_role, :entree)
      |> assign(:tags_touched, false)
      |> assign(:plan_add_open, false)
      |> assign(:plan_form, %{date: "", slot_type: "dinner"})
      |> assign(:plan_errors, [])
      |> assign(:plan_add_nonce, 0)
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
      |> assign(:last_cooked_on, nil)
      |> assign(:page_title, "New recipe")
      |> assign(:active, :recipes)
      |> allow_upload(:image,
        accept: ~w(.jpg .jpeg .png .webp image/jpeg image/png image/webp),
        max_entries: 1,
        max_file_size: 8_000_000
      )

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case socket.assigns.live_action do
      :new ->
        form = new_form()

        {:noreply,
         socket
         |> assign(:edit_sections, [blank_section()])
         |> assign(:raw_baseline, %{
           raw_ingredients: form.raw_ingredients,
           instructions: form.instructions
         })}

      action when action in [:show, :edit] ->
        if connected?(socket) do
          load_recipe(socket, params["id"], action)
        else
          {:noreply, socket}
        end
    end
  end

  defp load_recipe(socket, id, action) do
    with {:ok, integer} <- parse_id(id),
         %Recipe{} = recipe <- Recipes.get_recipe(integer) do
      recipe = Recipes.preload_recipe(recipe)
      ingredients = Recipes.core_ingredients(recipe)
      sections = Instructions.sections(recipe.instructions, ingredients)
      form = form_from_recipe(recipe)

      {:noreply,
       socket
       |> assign(:recipe, recipe)
       |> assign(:cookbooks, Cookbooks.list_cookbooks_for_recipe(recipe.id))
       |> assign(:ingredients, ingredients)
       |> assign(:ingredient_summary, IngredientSummary.summarize(ingredients))
       |> assign(:sections, sections)
       |> assign(:edit_sections, editor_sections_from_recipe(sections))
       |> assign(:raw_baseline, %{
         raw_ingredients: form.raw_ingredients,
         instructions: form.instructions
       })
       |> assign(:form, form)
       |> assign(:errors, [])
       |> assign(:plan_add_open, false)
       |> assign(:tags_source_role, recipe.role)
       |> assign(:tags_touched, true)
       |> assign(:page_title, if(action == :edit, do: "Edit #{recipe.title}", else: recipe.title))
       |> load_rating_state(recipe)}
    else
      _ ->
        {:noreply,
         socket
         |> put_flash(:error, "That recipe no longer exists.")
         |> push_navigate(to: ~p"/recipes")}
    end
  end

  @impl true
  def handle_event("form_changed", %{"recipe" => params}, socket) do
    form = merge_form(socket, params)
    touched = not tags_match_defaults?(form, form[:tags_source_role])
    sections = sections_from_params(params["sections"], socket.assigns.edit_sections)

    {:noreply,
     socket
     |> assign(:form, form)
     |> assign(:edit_sections, sections)
     |> assign(:tags_touched, touched)}
  end

  def handle_event("form_changed", _params, socket), do: {:noreply, socket}

  def handle_event("add_section", _params, socket) do
    authorize_state(socket, fn socket ->
      assign(socket, :edit_sections, socket.assigns.edit_sections ++ [blank_section()])
    end)
  end

  def handle_event("remove_section", %{"index" => index}, socket) do
    authorize_state(socket, fn socket ->
      sections = remove_section_at(socket.assigns.edit_sections, parse_index(index))
      assign(socket, :edit_sections, sections)
    end)
  end

  def handle_event("add_ingredient", %{"section" => section}, socket) do
    authorize_state(socket, fn socket ->
      sections =
        update_section(socket.assigns.edit_sections, parse_index(section), fn section ->
          %{section | ingredients: section.ingredients ++ [blank_ingredient_row()]}
        end)

      assign(socket, :edit_sections, sections)
    end)
  end

  def handle_event("remove_ingredient", %{"section" => section, "index" => index}, socket) do
    authorize_state(socket, fn socket ->
      sections =
        update_section(socket.assigns.edit_sections, parse_index(section), fn section ->
          %{section | ingredients: remove_ingredient_at(section.ingredients, parse_index(index))}
        end)

      assign(socket, :edit_sections, sections)
    end)
  end

  def handle_event(
        "reorder_section_ingredient",
        %{"section" => section, "from" => from, "to" => to},
        socket
      ) do
    authorize_state(socket, fn socket ->
      sections =
        update_section(socket.assigns.edit_sections, parse_index(section), fn section ->
          %{
            section
            | ingredients: move_item(section.ingredients, parse_index(from), parse_index(to))
          }
        end)

      assign(socket, :edit_sections, sections)
    end)
  end

  def handle_event("reorder_section", %{"from" => from, "to" => to}, socket) do
    authorize_state(socket, fn socket ->
      sections = move_item(socket.assigns.edit_sections, parse_index(from), parse_index(to))
      assign(socket, :edit_sections, sections)
    end)
  end

  def handle_event("open_plan_add", _params, socket) do
    case socket.assigns.recipe do
      %Recipe{} = recipe ->
        {:noreply,
         socket
         |> assign(:plan_add_open, true)
         |> assign(:plan_form, default_plan_form(recipe))
         |> assign(:plan_errors, [])
         |> assign(:plan_add_nonce, socket.assigns.plan_add_nonce + 1)}

      _other ->
        {:noreply, socket}
    end
  end

  def handle_event("close_plan_add", _params, socket) do
    {:noreply, assign(socket, :plan_add_open, false)}
  end

  def handle_event("plan_form_changed", %{"plan" => params}, socket) do
    {:noreply, assign(socket, :plan_form, merge_plan_form(socket.assigns.plan_form, params))}
  end

  def handle_event("add_to_plan", %{"plan" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> add_to_plan(socket, user, params)
      {:error, _} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_event("add_to_shopping_list", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> add_to_shopping_list(socket, user)
      {:error, _} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_event("save", %{"recipe" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> save(socket, user, params)
      {:error, _} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_event("delete", _params, socket) do
    with {:ok, _user} <- MiseWeb.LiveAuth.authorize(socket),
         %Recipe{} = recipe <- socket.assigns.recipe do
      case Recipes.delete_recipe(recipe) do
        {:ok, _deleted} ->
          {:noreply,
           socket
           |> put_flash(:info, "Deleted #{recipe.title}.")
           |> push_navigate(to: ~p"/recipes")}

        _other ->
          {:noreply, put_flash(socket, :error, "Could not delete that recipe.")}
      end
    else
      _ -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_event("set_rating", %{"rating" => value}, socket) do
    authorize_state(socket, fn socket ->
      case parse_rating_value(value) do
        {:ok, rating} -> assign(socket, selected_rating: rating, rating_errors: [])
        :error -> socket
      end
    end)
  end

  def handle_event("rating_form_changed", %{"rating" => params}, socket) do
    authorize_state(socket, fn socket ->
      socket =
        socket
        |> assign(:rating_comment, params["comment"] || "")
        |> assign(:rating_date, params["eaten_on"] || socket.assigns.rating_date)

      socket =
        case parse_rating_value(params["rating"]) do
          {:ok, rating} -> assign(socket, :selected_rating, rating)
          :error -> socket
        end

      assign(socket, :rating_errors, [])
    end)
  end

  def handle_event("rating_form_changed", _params, socket) do
    authorize_state(socket, & &1)
  end

  def handle_event("save_rating", %{"rating" => params}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> save_rating(socket, user, params)
      {:error, _reason} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_event("save_rating", _params, socket) do
    {:noreply, put_flash(socket, :error, "Choose a rating between 0.5 and 5 stars.")}
  end

  def handle_event("mark_cooked", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> mark_cooked(socket, user)
      {:error, _reason} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  defp remove_section_at(sections, position) do
    sections =
      if is_integer(position) and position >= 0 and position < length(sections) do
        List.delete_at(sections, position)
      else
        sections
      end

    if sections == [], do: [blank_section()], else: sections
  end

  defp remove_ingredient_at(rows, position) do
    if is_integer(position) and position >= 0 and position < length(rows) do
      List.delete_at(rows, position)
    else
      rows
    end
  end

  defp move_item(items, from, to)
       when is_integer(from) and is_integer(to) and from != to and
              from >= 0 and from < length(items) and to >= 0 and to < length(items) do
    {item, rest} = List.pop_at(items, from)
    List.insert_at(rest, to, item)
  end

  defp move_item(items, _from, _to), do: items

  defp update_section(sections, position, fun) do
    if is_integer(position) and position >= 0 and position < length(sections) do
      List.update_at(sections, position, fun)
    else
      sections
    end
  end

  defp authorize_state(socket, fun) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> {:noreply, fun.(socket)}
      {:error, _reason} -> {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={@active}>
      <%= cond do %>
        <% @recipe && @live_action == :edit -> %>
          <.recipe_edit_page
            recipe={@recipe}
            form={@form}
            errors={@errors}
            sections={@edit_sections}
            uploads={@uploads}
            plan_add_open={@plan_add_open}
            plan_form={@plan_form}
            plan_errors={@plan_errors}
            plan_add_nonce={@plan_add_nonce}
          />
        <% @recipe -> %>
          <.recipe_preview
            recipe={@recipe}
            cookbooks={@cookbooks}
            ingredients={@ingredients}
            ingredient_summary={@ingredient_summary}
            sections={@sections}
            ratings={@ratings}
            users_by_id={@users_by_id}
            rating_summary={@rating_summary}
            my_rating={@my_rating}
            selected_rating={@selected_rating}
            rating_comment={@rating_comment}
            rating_date={@rating_date}
            rating_errors={@rating_errors}
            last_cooked_on={@last_cooked_on}
            plan_add_open={@plan_add_open}
            plan_form={@plan_form}
            plan_errors={@plan_errors}
            plan_add_nonce={@plan_add_nonce}
          />
        <% @live_action in [:show, :edit] -> %>
          <div class="space-y-3" aria-busy="true" aria-live="polite">
            <p class="sr-only">Loading recipe…</p>
            <div class="skeleton-line w-1/3"></div>
            <div class="skeleton-line w-2/3"></div>
          </div>
        <% true -> %>
          <.recipe_form
            recipe={nil}
            form={@form}
            errors={@errors}
            sections={@edit_sections}
            uploads={@uploads}
            tags_touched={@tags_touched}
            title="New recipe"
          />
      <% end %>
    </Layouts.app>
    """
  end

  # ---------------------------------------------------------------------------
  # Preview
  # ---------------------------------------------------------------------------

  attr :recipe, :any, required: true
  attr :cookbooks, :list, required: true
  attr :ingredients, :list, required: true
  attr :ingredient_summary, :list, required: true
  attr :sections, :list, required: true
  attr :ratings, :list, required: true
  attr :users_by_id, :map, required: true
  attr :rating_summary, :map, required: true
  attr :my_rating, :any, required: true
  attr :selected_rating, :any, required: true
  attr :rating_comment, :string, required: true
  attr :rating_date, :string, required: true
  attr :rating_errors, :list, required: true
  attr :last_cooked_on, :any, required: true
  attr :plan_add_open, :boolean, required: true
  attr :plan_form, :map, required: true
  attr :plan_errors, :list, required: true
  attr :plan_add_nonce, :integer, required: true

  defp recipe_preview(assigns) do
    ~H"""
    <.page_header>
      <span class="flex flex-wrap items-center gap-2">
        {@recipe.title}
        <.badge :if={@recipe.public} tone={:success}>public</.badge>
      </span>
      <:subtitle>
        {label(@recipe.role)} · {time_summary(@recipe)} · {@recipe.servings} servings
        <span :if={@recipe.cuisine}> · {@recipe.cuisine}</span>
      </:subtitle>
      <:meta>
        <.badge
          :for={tag <- meal_tags(@recipe)}
          tone={:none}
          class={["border", meal_tag_class(tag)]}
        >
          {meal_tag_label(tag)}
        </.badge>
        <.badge :if={meal_tags(@recipe) == []} tone={:warning}>
          not eligible for planning
        </.badge>
      </:meta>
      <:actions>
        <.link navigate={~p"/recipes"} class="btn btn-ghost btn-sm">All recipes</.link>
        <.link navigate={~p"/recipes/#{@recipe.id}/cook"} class="btn btn-primary btn-sm">
          <.icon name="hero-play" class="size-4" /> Cook
        </.link>
        <.link navigate={~p"/recipes/#{@recipe.id}/edit"} class="btn btn-outline btn-sm">
          <.icon name="hero-pencil-square" class="size-4" /> Edit
        </.link>
        <.share_link_button id="recipe-share-button" url={public_url(@recipe)} />
      </:actions>
    </.page_header>

    <div class="mt-6 grid gap-6 lg:grid-cols-[minmax(0,1fr)_20rem]">
      <div class="space-y-6">
        <section :if={@recipe.image_url} class="index-card overflow-hidden">
          <img src={@recipe.image_url} alt={@recipe.title} class="max-h-96 w-full object-cover" />
        </section>

        <section
          :if={@recipe.notes}
          class="index-card section-accent section-accent-primary p-4 sm:p-5"
          aria-labelledby="recipe-description-heading"
        >
          <h2 id="recipe-description-heading" class="eyebrow mb-2">Description</h2>
          <p class="whitespace-pre-line leading-relaxed">{@recipe.notes}</p>
        </section>

        <details
          :if={length(@sections) > 1 and @ingredient_summary != []}
          id="total-ingredients"
          class="index-card overflow-hidden"
        >
          <summary class="flex cursor-pointer list-none items-center justify-between gap-2 px-4 py-3 sm:px-5">
            <span class="font-display text-lg font-semibold">All ingredients</span>
            <span class="text-xs muted">
              {length(@ingredient_summary)} {if length(@ingredient_summary) == 1,
                do: "item",
                else: "items"}
            </span>
          </summary>
          <ul class="divide-y divide-base-200 border-t border-base-200 px-4 sm:px-5">
            <li :for={line <- @ingredient_summary} class="py-2">
              <span>{line.text}</span>
              <span :if={line.notes} class="text-sm muted"> ({line.notes})</span>
            </li>
          </ul>
        </details>

        <div :if={@sections != []} class="space-y-4">
          <section
            :for={{section, section_index} <- Enum.with_index(@sections, 1)}
            class="index-card overflow-hidden"
          >
            <div class="flex items-center gap-3 border-b border-base-200 bg-base-200/40 px-4 py-3 sm:px-5">
              <span class="grid size-8 shrink-0 place-items-center rounded-full bg-primary/10 font-display text-sm font-semibold text-primary">
                {section_index}
              </span>
              <h2 class="font-display text-xl font-semibold">
                {section.title || "Method"}
              </h2>
            </div>

            <div class="space-y-5 p-4 sm:p-5">
              <div :if={section.ingredients != []} class="space-y-2">
                <h3 class="text-sm font-semibold uppercase tracking-wide text-base-content/70">
                  Ingredients
                  <span class="ml-1 text-xs font-normal normal-case muted">
                    {length(section.ingredients)} {if length(section.ingredients) == 1,
                      do: "line",
                      else: "lines"}
                  </span>
                </h3>
                <ul class="grid gap-x-6 gap-y-2 rounded-field bg-base-200/50 p-4 text-sm sm:grid-cols-2">
                  <li :for={line <- section.ingredients} class="flex gap-2">
                    <span class="mt-2 size-1.5 shrink-0 rounded-full bg-primary/70" aria-hidden="true"></span>
                    <span>{RecipeIngredient.display(line)}</span>
                  </li>
                </ul>
              </div>

              <div :if={section.steps != []} class="space-y-3">
                <h3
                  :if={section.ingredients != []}
                  class="text-sm font-semibold uppercase tracking-wide text-base-content/70"
                >
                  Method
                </h3>
                <div
                  :for={{step, index} <- Enum.with_index(section.steps, 1)}
                  class="flex items-start gap-3"
                >
                  <span
                    :if={Instructions.numbering?(section) and step.numbered}
                    class="mt-0.5 grid size-7 shrink-0 place-items-center rounded-full bg-primary/10 font-display text-sm font-semibold text-primary"
                  >{index}.</span>
                  <p class="min-w-0 flex-1 leading-relaxed">{step.text}</p>
                </div>
              </div>
            </div>
          </section>
        </div>

        <div :if={@sections == []} class="index-card space-y-4 p-4 sm:p-5">
          <p class="text-sm muted">Ingredients · {length(@ingredients)} lines</p>
          <.empty_state icon="hero-list-bullet" title="No ingredients yet">
            Edit the recipe to add one line per ingredient.
          </.empty_state>
          <p class="text-sm muted">No instructions recorded yet.</p>
        </div>
      </div>

      <aside class="space-y-4">
        <.section_card title="Rating">
          <button
            type="button"
            class="hl flex w-full flex-wrap items-center gap-2 rounded-field px-1 py-1 text-left"
            phx-click={open_drawer("recipe-ratings")}
            aria-label="Open ratings and comments"
          >
            <.rating_stars rating={@rating_summary.average} />
            <span class="font-medium">{format_rating(@rating_summary.average)}</span>
            <span class="text-xs muted">{rating_count_text(@rating_summary.count)}</span>
            <.icon name="hero-chat-bubble-left-right" class="ml-auto size-4 text-base-content/50" />
          </button>
          <p :if={@my_rating} class="mt-1 text-xs muted">
            Your rating: {format_rating(@my_rating.rating)} · {format_date(@my_rating.rating_date)}
          </p>
          <p :if={!@my_rating} class="mt-1 text-xs muted">
            Click the stars to rate and leave a comment.
          </p>
          <div class="mt-4 flex flex-wrap items-center justify-between gap-2 border-t border-base-200 pt-3">
            <div>
              <p class="eyebrow">Last cooked</p>
              <p class="text-sm font-medium">{format_date(@last_cooked_on) || "Not cooked yet"}</p>
            </div>
            <button
              type="button"
              class="btn btn-outline btn-sm"
              phx-click="mark_cooked"
              phx-disable-with="Saving…"
            >
              I cooked this
            </button>
          </div>
        </.section_card>

        <.section_card title="Details">
          <dl class="space-y-3 text-sm">
            <div>
              <dt class="eyebrow">Culinary role</dt>
              <dd class="capitalize">{label(@recipe.role)}</dd>
            </div>
            <div>
              <dt class="eyebrow">Chef / origin</dt>
              <dd>{@recipe.chef_or_origin || "—"}</dd>
            </div>
            <div>
              <dt class="eyebrow">Time</dt>
              <dd>{time_summary(@recipe)}</dd>
            </div>
            <div>
              <dt class="eyebrow">Servings</dt>
              <dd>{@recipe.servings}</dd>
            </div>
            <div>
              <dt class="eyebrow">Portion weight</dt>
              <dd>{portion_weight(@recipe)}</dd>
            </div>
            <div :if={@recipe.source_url}>
              <dt class="eyebrow">Source</dt>
              <dd class="truncate">
                <a href={@recipe.source_url} target="_blank" rel="noopener" class="link">
                  {@recipe.source_url}
                </a>
              </dd>
            </div>
            <div>
              <dt class="eyebrow">Public URL</dt>
              <dd class="truncate">
                <a href={~p"/r/#{@recipe.slug}"} target="_blank" class="link">
                  /r/{@recipe.slug}
                </a>
              </dd>
            </div>
          </dl>
          <div :if={@cookbooks != []} class="mt-4 border-t border-base-200 pt-4">
            <p class="eyebrow mb-2">Cookbooks</p>
            <div class="flex flex-wrap gap-1">
              <.link
                :for={cookbook <- @cookbooks}
                navigate={~p"/cookbooks/#{cookbook.slug}"}
                class="badge badge-outline badge-sm"
              >
                {cookbook.title}
              </.link>
            </div>
          </div>
          <div class="mt-4 grid gap-2 border-t border-base-200 pt-4">
            <button
              type="button"
              class="btn btn-primary btn-sm"
              phx-click={JS.push("open_plan_add") |> open_drawer("recipe-plan-add")}
              aria-controls="recipe-plan-add"
            >
              Add to meal plan
            </button>
            <button
              type="button"
              class="btn btn-outline btn-sm"
              phx-click="add_to_shopping_list"
            >
              Add to shopping list
            </button>
          </div>
        </.section_card>

        <.section_card title="Danger zone">
          <p class="mb-3 text-sm muted">Deleting a recipe does not change existing plan slots.</p>
          <button
            type="button"
            class="btn btn-error btn-outline btn-sm"
            phx-click="delete"
            data-confirm="Delete this recipe permanently?"
          >
            Delete recipe
          </button>
        </.section_card>
      </aside>
    </div>

    <.plan_add_drawer
      recipe={@recipe}
      plan_add_open={@plan_add_open}
      plan_form={@plan_form}
      plan_errors={@plan_errors}
      plan_add_nonce={@plan_add_nonce}
    />

    <.drawer id="recipe-ratings" title="Ratings and comments">
      <div class="space-y-5">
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

        <div class="border-t border-base-200 pt-4">
          <h3 class="font-display text-lg font-semibold">All comments</h3>
          <p :if={@ratings == []} class="mt-1 text-sm muted">No ratings or comments yet.</p>
          <ul :if={@ratings != []} class="mt-2 divide-y divide-base-200">
            <li :for={rating <- @ratings} class="py-3">
              <div class="flex flex-wrap items-center justify-between gap-2">
                <span class="font-medium">{user_name(rating.user_id, @users_by_id)}</span>
                <span class="text-xs muted">{format_date(rating.rating_date)}</span>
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
      </div>
    </.drawer>
    """
  end

  attr :rating, :any, default: nil

  defp rating_stars(assigns) do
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

  attr :rating, :any, default: nil

  defp rating_picker(assigns) do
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

  # ---------------------------------------------------------------------------
  # Edit page
  # ---------------------------------------------------------------------------

  attr :recipe, :any, required: true
  attr :form, :map, required: true
  attr :errors, :list, required: true
  attr :sections, :list, required: true
  attr :uploads, :map, required: true
  attr :plan_add_open, :boolean, required: true
  attr :plan_form, :map, required: true
  attr :plan_errors, :list, required: true
  attr :plan_add_nonce, :integer, required: true

  defp recipe_edit_page(assigns) do
    ~H"""
    <.page_header>
      <span class="flex flex-wrap items-center gap-2">
        Edit {@recipe.title}
        <.badge :if={@recipe.public} tone={:success}>public</.badge>
      </span>
      <:subtitle>
        Update the recipe, arrange sections, and save when ready.
      </:subtitle>
      <:actions>
        <.link navigate={~p"/recipes/#{@recipe.id}"} class="btn btn-ghost btn-sm">
          Back to recipe
        </.link>
        <.link navigate={~p"/recipes/#{@recipe.id}/cook"} class="btn btn-primary btn-sm">
          <.icon name="hero-play" class="size-4" /> Cook
        </.link>
      </:actions>
    </.page_header>

    <div class="mx-auto mt-6 max-w-4xl">
      <.section_card>
        <.recipe_form_body
          recipe={@recipe}
          form={@form}
          errors={@errors}
          sections={@sections}
          uploads={@uploads}
          tags_touched={true}
        />
      </.section_card>
    </div>
    """
  end

  attr :recipe, :any, required: true
  attr :plan_add_open, :boolean, required: true
  attr :plan_form, :map, required: true
  attr :plan_errors, :list, required: true
  attr :plan_add_nonce, :integer, required: true

  defp plan_add_drawer(assigns) do
    ~H"""
    <.drawer id="recipe-plan-add" title="Add to meal plan">
      <div
        :if={@plan_add_open}
        id={"recipe-plan-add-open-#{@plan_add_nonce}"}
        phx-mounted={open_drawer("recipe-plan-add")}
      >
      </div>
      <form
        id="recipe-plan-form"
        phx-change="plan_form_changed"
        phx-submit="add_to_plan"
        class="space-y-3"
      >
        <p class="text-sm muted">{@recipe.title}</p>
        <p :for={message <- @plan_errors} class="rounded-field bg-error/10 p-2 text-sm text-error">
          {message}
        </p>
        <.field for="recipe-plan-slot" label="Meal">
          <select id="recipe-plan-slot" name="plan[slot_type]" class="select select-bordered w-full">
            <option
              :for={slot_type <- Week.slot_types()}
              value={slot_type}
              selected={@plan_form.slot_type == Atom.to_string(slot_type)}
            >
              {Week.slot_label(slot_type)}
            </option>
          </select>
        </.field>
        <.field
          for="recipe-plan-date"
          label="Date"
          hint="Today or later. An existing meal that day is replaced; a new slot is locked against planner changes."
        >
          <input
            id="recipe-plan-date"
            type="date"
            name="plan[date]"
            value={@plan_form.date}
            min={Date.to_iso8601(Date.utc_today())}
            required
            class="input input-bordered w-full"
          />
        </.field>
      </form>
      <:footer>
        <div class="flex justify-end gap-2">
          <button
            type="button"
            class="btn btn-ghost btn-sm"
            phx-click={JS.push("close_plan_add") |> close_drawer("recipe-plan-add")}
          >
            Cancel
          </button>
          <button type="submit" form="recipe-plan-form" class="btn btn-primary btn-sm">
            Add to plan
          </button>
        </div>
      </:footer>
    </.drawer>
    """
  end

  # ---------------------------------------------------------------------------
  # New / form
  # ---------------------------------------------------------------------------

  attr :recipe, :any, default: nil
  attr :form, :map, required: true
  attr :errors, :list, required: true
  attr :sections, :list, required: true
  attr :uploads, :map, required: true
  attr :tags_touched, :boolean, required: true
  attr :title, :string, required: true

  defp recipe_form(assigns) do
    ~H"""
    <.page_header>
      {@title}
      <:subtitle>
        Every recipe has a public URL. Only recipes marked public appear in the
        browse catalog. Meal tags decide when the planner may use it.
      </:subtitle>
      <:actions>
        <.link navigate={~p"/recipes"} class="btn btn-ghost btn-sm">Cancel</.link>
      </:actions>
    </.page_header>

    <div class="mx-auto mt-6 max-w-reading">
      <.section_card>
        <.recipe_form_body
          recipe={@recipe}
          form={@form}
          errors={@errors}
          sections={@sections}
          uploads={@uploads}
          tags_touched={@tags_touched}
        />
      </.section_card>
    </div>
    """
  end

  attr :recipe, :any, default: nil
  attr :form, :map, required: true
  attr :errors, :list, required: true
  attr :sections, :list, required: true
  attr :uploads, :map, required: true
  attr :tags_touched, :boolean, required: true

  defp recipe_form_body(assigns) do
    ~H"""
    <form
      id="recipe-form"
      phx-change="form_changed"
      phx-submit="save"
      class="space-y-6"
    >
      <p :for={message <- @errors} class="rounded-field bg-error/10 p-2 text-sm text-error">
        {message}
      </p>

      <fieldset class="space-y-3">
        <legend class="eyebrow mb-2">Overview</legend>
        <.field for="recipe-title" label="Title">
          <input
            id="recipe-title"
            type="text"
            name="recipe[title]"
            value={field(@form, :title)}
            required
            maxlength="200"
            class="input input-bordered w-full"
          />
        </.field>

        <.field
          for="recipe-notes"
          label="Short description"
          hint="Shown under the photo on the recipe page."
        >
          <textarea
            id="recipe-notes"
            name="recipe[notes]"
            rows="3"
            class="textarea textarea-bordered w-full"
          >{field(@form, :notes)}</textarea>
        </.field>

        <div>
          <label for="recipe-image" class="block text-[0.8125rem] font-medium">Image URL</label>
          <div class="mt-1.5 flex flex-wrap items-start gap-2">
            <input
              id="recipe-image"
              type="url"
              name="recipe[image_url]"
              value={field(@form, :image_url)}
              placeholder="https://example.com/photo.jpg"
              class="input input-bordered min-w-0 flex-1"
            />
            <label class="btn btn-outline btn-sm cursor-pointer">
              <.icon name="hero-arrow-up-tray" class="size-4" />
              <span>Upload image</span>
              <.live_file_input upload={@uploads.image} class="sr-only" />
            </label>
          </div>
          <p class="mt-1 text-xs muted">
            Paste an image URL or upload a JPEG, PNG, or WebP image from this device.
          </p>
          <p :for={error <- upload_errors(@uploads.image)} class="mt-1 text-sm text-error">
            {upload_error_message(error)}
          </p>
          <ul :if={@uploads.image.entries != []} class="mt-2 space-y-2">
            <li
              :for={entry <- @uploads.image.entries}
              class="flex items-center gap-3 rounded-field border border-base-200 bg-base-200/30 p-2 text-sm"
            >
              <.live_img_preview entry={entry} class="size-16 rounded-field object-cover" />
              <div class="min-w-0 flex-1">
                <p class="truncate font-medium">{entry.client_name}</p>
                <p class="text-xs muted">{upload_progress(entry)}% uploaded</p>
              </div>
            </li>
          </ul>
          <p
            :if={field(@form, :image_url) not in [nil, ""] and @uploads.image.entries == []}
            class="mt-2"
          >
            <img
              src={field(@form, :image_url)}
              alt=""
              class="h-28 max-w-full rounded-field object-cover"
            />
          </p>
        </div>
      </fieldset>

      <fieldset class="space-y-3">
        <legend class="eyebrow mb-2">Details</legend>
        <div class="grid gap-3 sm:grid-cols-2">
          <.field for="recipe-role" label="Culinary role">
            <select id="recipe-role" name="recipe[role]" class="select select-bordered w-full">
              <option
                :for={role <- Recipe.roles()}
                value={role}
                selected={field(@form, :role) == Atom.to_string(role)}
              >
                {label(role)}
              </option>
            </select>
          </.field>

          <.field for="recipe-cuisine" label="Cuisine">
            <input
              id="recipe-cuisine"
              type="text"
              name="recipe[cuisine]"
              value={field(@form, :cuisine)}
              class="input input-bordered w-full"
            />
          </.field>

          <.field for="recipe-chef" label="Chef / origin">
            <input
              id="recipe-chef"
              type="text"
              name="recipe[chef_or_origin]"
              value={field(@form, :chef_or_origin)}
              class="input input-bordered w-full"
            />
          </.field>

          <.field for="recipe-servings" label="Servings">
            <input
              id="recipe-servings"
              type="number"
              min="1"
              name="recipe[servings]"
              value={field(@form, :servings)}
              class="input input-bordered w-full"
            />
          </.field>
        </div>

        <div class="grid gap-3 sm:grid-cols-3">
          <.field for="recipe-prep" label="Prep minutes (elapsed)">
            <input
              id="recipe-prep"
              type="number"
              min="0"
              name="recipe[prep_minutes]"
              value={field(@form, :prep_minutes)}
              class="input input-bordered w-full"
            />
          </.field>
          <.field for="recipe-cook" label="Cook minutes (elapsed)">
            <input
              id="recipe-cook"
              type="number"
              min="0"
              name="recipe[cook_minutes]"
              value={field(@form, :cook_minutes)}
              class="input input-bordered w-full"
            />
          </.field>
          <.field for="recipe-active" label="Hands-on minutes">
            <input
              id="recipe-active"
              type="number"
              min="0"
              name="recipe[active_minutes]"
              value={field(@form, :active_minutes)}
              class="input input-bordered w-full"
            />
            <p class="mt-1 text-xs muted">Oven/simmer time is elapsed, not hands-on.</p>
          </.field>
        </div>
      </fieldset>

      <fieldset class="space-y-2 border-t border-base-200 pt-5">
        <legend class="eyebrow mb-2">Meal tags</legend>
        <p class="text-sm muted">When may the planner use this recipe?</p>
        <div class="grid gap-1 sm:grid-cols-2">
          <.checkbox_field
            :for={{field_name, label} <- tag_options()}
            id={"recipe-#{field_name}"}
            name={"recipe[#{field_name}]"}
            label={label}
            checked={field(@form, String.to_existing_atom(field_name)) == "true"}
          />
        </div>
        <p
          :if={!tags_selected?(@form)}
          class="flex items-start gap-2 rounded-field bg-warning/10 p-3 text-sm text-warning"
          role="status"
        >
          <.icon name="hero-exclamation-triangle" class="mt-0.5 size-4 shrink-0" />
          No meal tags selected. This recipe will not be eligible for planning.
        </p>
      </fieldset>

      <fieldset class="space-y-3 border-t border-base-200 pt-5">
        <legend class="eyebrow mb-2">
          Sections
          <span class="ml-1 text-xs font-normal normal-case muted">
            {section_ingredient_count(@sections)} lines
          </span>
        </legend>
        <p class="text-sm muted">
          Each section has one title, its ingredient lines, and its steps. Add or remove
          sections as needed; saving keeps ingredients and instructions grouped together.
        </p>

        <div
          id="recipe-sections"
          class="space-y-4"
          phx-hook="IngredientReorder"
          data-reorder-scope
          data-reorder-event="reorder_section"
          data-reorder-items="section[data-recipe-section]"
          data-reorder-index="data-section-index"
        >
          <section
            :for={{section, index} <- Enum.with_index(@sections)}
            id={"recipe-section-#{index}"}
            data-recipe-section
            data-section-index={index}
            draggable="true"
            class="space-y-3 rounded-box border border-base-300 p-3 sm:p-4"
          >
            <% steps = preview_steps(section) %>
            <div class="flex items-start gap-1">
              <span
                class="drag-handle-hit mt-6"
                draggable="true"
                data-drag-handle
                role="button"
                tabindex="0"
                aria-label={"Drag section #{index + 1} to reorder"}
                title="Drag to reorder section"
              ></span>
              <div class="min-w-0 flex-1">
                <.field for={"recipe-section-#{index}-title"} label="Section title">
                  <input
                    id={"recipe-section-#{index}-title"}
                    type="text"
                    name={"recipe[sections][#{index}][title]"}
                    value={section.title}
                    placeholder="Section title (optional)"
                    class="input input-bordered w-full font-semibold"
                  />
                </.field>
              </div>
              <button
                type="button"
                class="btn btn-ghost btn-sm mt-6 text-error"
                phx-click="remove_section"
                phx-value-index={index}
                aria-label={"Remove section #{index + 1}"}
              >
                <.icon name="hero-trash" class="size-4" /> Remove
              </button>
            </div>

            <div class="space-y-2">
              <div class="flex items-center justify-between gap-2">
                <h3 class="text-sm font-semibold">
                  Ingredients
                  <span class="ml-1 text-xs font-normal muted">
                    {length(section.ingredients)} {if length(section.ingredients) == 1,
                      do: "line",
                      else: "lines"}
                  </span>
                </h3>
                <button
                  type="button"
                  class="btn btn-outline btn-xs"
                  phx-click="add_ingredient"
                  phx-value-section={index}
                >
                  <.icon name="hero-plus" class="size-3.5" /> Add ingredient
                </button>
              </div>

              <div
                :if={section.ingredients != []}
                id={"recipe-section-#{index}-ingredients"}
                class="space-y-2"
                phx-hook="IngredientReorder"
                data-reorder-scope
                data-reorder-event="reorder_section_ingredient"
                data-reorder-section={index}
                data-reorder-items="[data-ingredient-row]"
                data-reorder-index="data-ingredient-index"
              >
                <div
                  :for={{row, row_index} <- Enum.with_index(section.ingredients)}
                  class={[
                    "rounded-field border border-base-200 bg-base-100 p-2",
                    match_row_class(row)
                  ]}
                  data-ingredient-row
                  data-ingredient-index={row_index}
                  draggable="true"
                >
                  <div class="flex flex-wrap items-start gap-2">
                    <span
                      class="drag-handle-hit mt-5"
                      draggable="true"
                      data-drag-handle
                      role="button"
                      tabindex="0"
                      aria-label={
                        "Drag section #{index + 1} ingredient #{row_index + 1} to reorder"
                      }
                      title="Drag to reorder"
                    ></span>

                    <.field
                      for={"recipe-section-#{index}-ingredient-#{row_index}-quantity"}
                      label="Qty"
                      class="w-16"
                    >
                      <input
                        id={"recipe-section-#{index}-ingredient-#{row_index}-quantity"}
                        type="text"
                        name={"recipe[sections][#{index}][ingredients][#{row_index}][quantity]"}
                        value={decimal(row.quantity)}
                        placeholder="—"
                        class="input input-bordered input-xs w-full"
                      />
                    </.field>

                    <.field
                      for={"recipe-section-#{index}-ingredient-#{row_index}-measure"}
                      label="Measure"
                      class="w-24"
                    >
                      <input
                        id={"recipe-section-#{index}-ingredient-#{row_index}-measure"}
                        type="text"
                        name={"recipe[sections][#{index}][ingredients][#{row_index}][unit]"}
                        value={row.unit}
                        placeholder="each"
                        class="input input-bordered input-xs w-full"
                      />
                    </.field>

                    <.field
                      for={"recipe-section-#{index}-ingredient-#{row_index}-name"}
                      label="Ingredient"
                      class="min-w-32 flex-1"
                    >
                      <input
                        id={"recipe-section-#{index}-ingredient-#{row_index}-name"}
                        type="text"
                        name={"recipe[sections][#{index}][ingredients][#{row_index}][name]"}
                        value={row.name}
                        class="input input-bordered input-xs w-full"
                      />
                    </.field>

                    <.field
                      for={"recipe-section-#{index}-ingredient-#{row_index}-notes"}
                      label="Notes"
                      class="min-w-24 flex-1"
                    >
                      <input
                        id={"recipe-section-#{index}-ingredient-#{row_index}-notes"}
                        type="text"
                        name={"recipe[sections][#{index}][ingredients][#{row_index}][notes]"}
                        value={row.notes}
                        placeholder="—"
                        class="input input-bordered input-xs w-full"
                      />
                    </.field>

                    <button
                      type="button"
                      class="btn btn-ghost btn-xs mt-5 text-error"
                      phx-click="remove_ingredient"
                      phx-value-section={index}
                      phx-value-index={row_index}
                      aria-label={"Remove section #{index + 1} ingredient #{row_index + 1}"}
                      title="Remove ingredient"
                    >
                      <.icon name="hero-trash" class="size-3.5" />
                    </button>
                  </div>

                  <div class="mt-2 grid gap-2 sm:grid-cols-[minmax(0,1fr)_minmax(0,1fr)]">
                    <.field
                      for={"recipe-section-#{index}-ingredient-#{row_index}-match"}
                      label="Match"
                    >
                      <select
                        id={"recipe-section-#{index}-ingredient-#{row_index}-match"}
                        name={"recipe[sections][#{index}][ingredients][#{row_index}][match_id]"}
                        class="select select-bordered select-xs w-full"
                      >
                        <option value="new" selected={is_nil(match_id(row))}>
                          Create new ingredient
                        </option>
                        <option
                          :for={candidate <- match_candidates(row)}
                          value={candidate.ingredient_id}
                          selected={match_id(row) == candidate.ingredient_id}
                        >
                          {candidate.name} · {percent(candidate.score)}
                        </option>
                      </select>
                    </.field>
                    <p class={["self-end pb-1 text-xs", match_hint_class(row)]}>
                      {match_hint(row)}
                    </p>
                  </div>

                  <input
                    type="hidden"
                    name={"recipe[sections][#{index}][ingredients][#{row_index}][raw]"}
                    value={row.raw}
                  />
                  <input
                    type="hidden"
                    name={"recipe[sections][#{index}][ingredients][#{row_index}][original_name]"}
                    value={row.original_name}
                  />
                  <input
                    type="hidden"
                    name={"recipe[sections][#{index}][ingredients][#{row_index}][original_quantity]"}
                    value={decimal(row.original_quantity)}
                  />
                  <input
                    type="hidden"
                    name={"recipe[sections][#{index}][ingredients][#{row_index}][original_unit]"}
                    value={row.original_unit}
                  />
                  <input
                    type="hidden"
                    name={"recipe[sections][#{index}][ingredients][#{row_index}][original_notes]"}
                    value={row.original_notes}
                  />
                  <input
                    type="hidden"
                    name={"recipe[sections][#{index}][ingredients][#{row_index}][amount_dimension]"}
                    value={row.amount_dimension}
                  />
                  <input
                    type="hidden"
                    name={"recipe[sections][#{index}][ingredients][#{row_index}][measurement_kind]"}
                    value={row.measurement_kind}
                  />
                  <input
                    type="hidden"
                    name={"recipe[sections][#{index}][ingredients][#{row_index}][measurement_components]"}
                    value={Jason.encode!(row.measurement_components || [])}
                  />
                  <input
                    type="hidden"
                    name={"recipe[sections][#{index}][ingredients][#{row_index}][grams]"}
                    value={decimal(row.grams)}
                  />
                  <input
                    type="hidden"
                    name={"recipe[sections][#{index}][ingredients][#{row_index}][conversion_source]"}
                    value={row.conversion_source}
                  />
                  <input
                    type="hidden"
                    name={"recipe[sections][#{index}][ingredients][#{row_index}][match_confidence]"}
                    value={match_confidence(row)}
                  />
                  <input
                    type="hidden"
                    name={"recipe[sections][#{index}][ingredients][#{row_index}][match_reason]"}
                    value={match_reason(row)}
                  />
                </div>
              </div>
              <p :if={section.ingredients == []} class="text-xs muted">
                No ingredients in this section yet.
              </p>
            </div>

            <.field for={"recipe-section-#{index}-instructions"} label="Instructions">
              <textarea
                id={"recipe-section-#{index}-instructions"}
                name={"recipe[sections][#{index}][instructions]"}
                rows="4"
                placeholder="One step per line"
                class="textarea textarea-bordered w-full"
              >{section.instructions}</textarea>
            </.field>

            <div
              :if={steps != []}
              id={"recipe-section-#{index}-preview"}
              class="rounded-field border border-base-200 bg-base-200/40 p-3"
            >
              <p class="eyebrow mb-2">Step preview</p>
              <ol class="space-y-1 text-sm">
                <li
                  :for={{step, step_index} <- Enum.with_index(steps, 1)}
                  class="flex items-start gap-2"
                >
                  <span class="w-5 shrink-0 text-right text-xs font-semibold muted">
                    {preview_marker(section, step, step_index)}
                  </span>
                  <span class="min-w-0">{step.text}</span>
                </li>
              </ol>
            </div>
          </section>
        </div>

        <button type="button" class="btn btn-outline btn-sm" phx-click="add_section">
          <.icon name="hero-plus" class="size-4" /> Add section
        </button>

        <details class="rounded-field border border-base-200 p-3">
          <summary class="cursor-pointer text-sm font-medium">Advanced raw text</summary>
          <p class="mt-1 text-xs muted">
            These fields replace the section editor when changed. Normally edit the sections above.
          </p>
          <div class="mt-3 space-y-3">
            <.field
              for="recipe-ingredients"
              label="Raw ingredient lines"
              hint="Quantities in grams or common units parse best."
            >
              <textarea
                id="recipe-ingredients"
                name="recipe[raw_ingredients]"
                rows="5"
                class="textarea textarea-bordered w-full"
              >{field(@form, :raw_ingredients)}</textarea>
            </.field>
            <.field for="recipe-instructions" label="Raw instructions">
              <textarea
                id="recipe-instructions"
                name="recipe[instructions]"
                rows="5"
                class="textarea textarea-bordered w-full"
              >{field(@form, :instructions)}</textarea>
            </.field>
          </div>
        </details>
      </fieldset>

      <fieldset class="space-y-3 border-t border-base-200 pt-5">
        <legend class="eyebrow mb-2">Publishing</legend>
        <.checkbox_field
          id="recipe-public"
          name="recipe[public]"
          label="List in public browse"
          checked={field(@form, :public) == "true"}
          hint="The public page stays read-only either way."
        />
      </fieldset>

      <div class="form-actions pt-5">
        <button type="submit" class="btn btn-primary" phx-disable-with="Saving…">
          {if @recipe, do: "Save changes", else: "Create recipe"}
        </button>
      </div>
    </form>
    """
  end

  # ---------------------------------------------------------------------------
  # Writes
  # ---------------------------------------------------------------------------

  defp save(socket, user, params) do
    uploaded_urls =
      consume_uploaded_entries(socket, :image, fn %{path: path}, entry ->
        {:ok, store_uploaded_image(path, entry)}
      end)

    params =
      case uploaded_urls do
        [url | _] -> Map.put(params, "image_url", url)
        [] -> params
      end

    sections = sections_from_params(params["sections"], socket.assigns.edit_sections)
    socket = assign(socket, :edit_sections, sections)
    raw_override? = raw_fields_changed?(params, socket.assigns.raw_baseline)
    attrs = recipe_attrs(params, socket.assigns.raw_baseline, sections)

    attrs =
      if raw_override?, do: attrs, else: Map.put(attrs, :ingredients, structured_rows(sections))

    result =
      case socket.assigns.recipe do
        nil -> Recipes.create_recipe(attrs, user)
        %Recipe{} = recipe -> Recipes.update_recipe(recipe, attrs)
      end

    case result do
      {:ok, recipe} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           if(socket.assigns.recipe,
             do: "Saved #{recipe.title}.",
             else: "Created #{recipe.title}."
           )
         )
         |> push_navigate(to: ~p"/recipes/#{recipe.id}")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         socket
         |> assign(:form, merge_form(socket, params))
         |> assign(:errors, error_messages(changeset))}
    end
  end

  defp add_to_plan(socket, user, params) do
    socket = assign(socket, :plan_form, merge_plan_form(socket.assigns.plan_form, params))
    date = parse_iso_date(params["date"])

    with %Recipe{} = recipe <- socket.assigns.recipe,
         %Date{} = date <- date do
      case WeekPlans.schedule_recipe(recipe.id, date, params["slot_type"], user) do
        {:ok, slot} ->
          _ = ShoppingList.sync_for_plan(slot.week_plan_id)

          {:noreply,
           socket
           |> assign(:plan_add_open, false)
           |> assign(:plan_errors, [])
           |> push_event("slot-saved", %{})
           |> put_flash(
             :info,
             "Added #{recipe.title} to #{Week.slot_label(slot.slot_type)} on " <>
               Calendar.strftime(slot.date, "%a %d %b") <>
               ". Approve the week plan to add its ingredients to the shopping list."
           )}

        {:error, :past_date} ->
          {:noreply, assign(socket, :plan_errors, ["Choose today or a later date."])}

        {:error, :invalid_slot_type} ->
          {:noreply, assign(socket, :plan_errors, ["Choose a valid meal."])}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply, assign(socket, :plan_errors, error_messages(changeset))}

        {:error, :stale_reference} ->
          {:noreply,
           assign(socket, :plan_errors, ["A member or recipe was removed. Reload and try again."])}

        {:error, _reason} ->
          {:noreply,
           assign(socket, :plan_errors, ["Could not add this recipe to the meal plan."])}
      end
    else
      _ -> {:noreply, assign(socket, :plan_errors, ["Choose a valid date."])}
    end
  end

  defp add_to_shopping_list(socket, user) do
    case socket.assigns.recipe do
      %Recipe{} = recipe ->
        case ShoppingList.add_recipe_to_list(recipe.id, user) do
          {:ok, %{added: 0}} ->
            {:noreply,
             put_flash(socket, :info, "Those ingredients are already on the shopping list.")}

          {:ok, %{added: added}} ->
            {:noreply, put_flash(socket, :info, "Added #{added} item(s) to the shopping list.")}

          {:error, _reason} ->
            {:noreply,
             put_flash(socket, :error, "Could not add ingredients to the shopping list.")}
        end

      _other ->
        {:noreply, put_flash(socket, :error, "That recipe no longer exists.")}
    end
  end

  defp default_plan_form(recipe) do
    slot_type =
      cond do
        recipe.meal_dinner -> :dinner
        recipe.meal_breakfast -> :breakfast
        recipe.meal_lunch -> :lunch
        recipe.meal_snacks -> :snack
        true -> :dinner
      end

    %{date: Date.to_iso8601(Date.utc_today()), slot_type: Atom.to_string(slot_type)}
  end

  defp merge_plan_form(form, params) do
    %{
      date: params["date"] || form.date,
      slot_type: params["slot_type"] || form.slot_type
    }
  end

  defp parse_iso_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      {:error, _} -> nil
    end
  end

  defp parse_iso_date(_value), do: nil

  defp store_uploaded_image(path, entry) do
    directory = Path.join([:code.priv_dir(:mise), "static", "uploads", "recipes"])
    File.mkdir_p!(directory)

    extension = uploaded_image_extension(entry)
    filename = "#{Ecto.UUID.generate()}#{extension}"
    destination = Path.join(directory, filename)
    File.cp!(path, destination)

    "/uploads/recipes/#{filename}"
  end

  defp uploaded_image_extension(%{client_name: name, client_type: type}) do
    extension = name |> to_string() |> Path.extname() |> String.downcase()

    if extension in ~w(.jpg .jpeg .png .webp) do
      extension
    else
      case type do
        "image/jpeg" -> ".jpg"
        "image/png" -> ".png"
        "image/webp" -> ".webp"
        _other -> ".jpg"
      end
    end
  end

  defp upload_progress(%{progress: progress}) when is_integer(progress), do: progress
  defp upload_progress(_entry), do: 0

  defp upload_error_message(:too_large), do: "That image is too large (maximum 8 MB)."
  defp upload_error_message(:not_accepted), do: "Choose a JPEG, PNG, or WebP image."
  defp upload_error_message(:too_many_files), do: "Choose one image at a time."
  defp upload_error_message(_error), do: "That image could not be uploaded."

  defp recipe_attrs(params, raw_baseline, sections) do
    base = %{
      title: params["title"],
      role: params["role"],
      cuisine: blank_to_nil(params["cuisine"]),
      chef_or_origin: blank_to_nil(params["chef_or_origin"]),
      servings: integer(params["servings"]) || 2,
      prep_minutes: integer(params["prep_minutes"]),
      cook_minutes: integer(params["cook_minutes"]),
      active_minutes: integer(params["active_minutes"]),
      image_url: blank_to_nil(params["image_url"]),
      public: params["public"] == "true",
      notes: blank_to_nil(params["notes"]),
      meal_breakfast: params["meal_breakfast"] == "true",
      meal_lunch: params["meal_lunch"] == "true",
      meal_dinner: params["meal_dinner"] == "true",
      meal_snacks: params["meal_snacks"] == "true"
    }

    if raw_fields_changed?(params, raw_baseline) do
      Map.merge(base, %{
        raw_ingredients: params["raw_ingredients"] || "",
        instructions: blank_to_nil(params["instructions"])
      })
    else
      Map.merge(base, %{
        raw_ingredients: sections_raw_ingredients(sections),
        instructions: sections_instructions(sections)
      })
    end
  end

  defp raw_fields_changed?(params, baseline) do
    Map.get(params, "raw_ingredients", baseline.raw_ingredients) != baseline.raw_ingredients or
      Map.get(params, "instructions", baseline.instructions) != baseline.instructions
  end

  # Preserve typed values across a failed save. On a role change with untouched
  # tags, carry the role's default tag set forward.
  defp merge_form(socket, params) do
    previous = socket.assigns.form
    current = Map.merge(previous, normalize_form(params))

    if not socket.assigns.tags_touched and role_changed?(previous, current) do
      role = role_atom(current[:role])

      current
      |> Map.merge(tags_for_role(role))
      |> Map.put(:role, current[:role])
      |> Map.put(:tags_source_role, role)
    else
      Map.put(current, :tags_source_role, socket.assigns.tags_source_role)
    end
  end

  defp role_changed?(previous, current) do
    previous[:role] != current[:role] and not is_nil(current[:role])
  end

  defp tags_for_role(role) do
    defaults = Recipe.default_meal_tags(role)

    Map.new(@tag_fields, fn field_name ->
      key = String.to_existing_atom(field_name)
      {key, to_string(Map.get(defaults, key, false))}
    end)
  end

  defp tags_match_defaults?(form, role) do
    defaults = tags_for_role(role)
    Enum.all?(defaults, fn {key, value} -> Map.get(form, key, "false") == value end)
  end

  # Form params can include LiveView's `_target` plus arbitrary keys. Only
  # known fields become atoms; unknown keys are dropped rather than risking
  # atom exhaustion or a KeyError on `String.to_existing_atom/1`.
  defp normalize_form(params) do
    allowed = ~w(title role cuisine chef_or_origin servings prep_minutes cook_minutes
                 active_minutes image_url public raw_ingredients instructions notes
                 meal_breakfast meal_lunch meal_dinner meal_snacks)

    Enum.reduce(params, %{}, fn {key, value}, acc ->
      if key in allowed do
        Map.put(acc, String.to_existing_atom(key), value)
      else
        acc
      end
    end)
  end

  defp new_form do
    Map.merge(tags_for_role(:entree), %{
      title: "",
      role: "entree",
      cuisine: "",
      chef_or_origin: "",
      servings: "2",
      prep_minutes: "",
      cook_minutes: "",
      active_minutes: "",
      image_url: "",
      public: "false",
      raw_ingredients: "",
      instructions: "",
      notes: ""
    })
  end

  defp form_from_recipe(recipe) do
    %{
      title: recipe.title,
      role: Atom.to_string(recipe.role),
      cuisine: recipe.cuisine || "",
      chef_or_origin: recipe.chef_or_origin || "",
      servings: to_string(recipe.servings),
      prep_minutes: blank_string(recipe.prep_minutes),
      cook_minutes: blank_string(recipe.cook_minutes),
      active_minutes: blank_string(recipe.active_minutes),
      image_url: recipe.image_url || "",
      public: to_string(recipe.public),
      raw_ingredients: Enum.join(recipe.raw_ingredients || [], "\n"),
      instructions: recipe.instructions || "",
      notes: recipe.notes || "",
      meal_breakfast: to_string(recipe.meal_breakfast),
      meal_lunch: to_string(recipe.meal_lunch),
      meal_dinner: to_string(recipe.meal_dinner),
      meal_snacks: to_string(recipe.meal_snacks),
      tags_source_role: recipe.role
    }
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp tag_options do
    [
      {"meal_breakfast", "Breakfast"},
      {"meal_lunch", "Lunch"},
      {"meal_dinner", "Dinner"},
      {"meal_snacks", "Snacks"}
    ]
  end

  defp tags_selected?(form) do
    Enum.any?(@tag_fields, &(field(form, String.to_existing_atom(&1)) == "true"))
  end

  defp field(form, key), do: Map.get(form, key, "")

  defp blank_section do
    %{title: "", ingredients: [blank_ingredient_row()], instructions: ""}
  end

  defp blank_ingredient_row do
    %{
      raw: "",
      name: "",
      notes: nil,
      quantity: nil,
      unit: nil,
      amount_dimension: nil,
      measurement_components: [],
      measurement_kind: :unknown,
      grams: nil,
      conversion_source: :none,
      create_new: true,
      original_name: "",
      original_quantity: nil,
      original_unit: "",
      original_notes: "",
      match: %{
        selected_id: nil,
        selected_name: nil,
        candidates: [],
        status: :new,
        confidence: nil,
        reason: nil,
        conversions: nil
      }
    }
  end

  defp editor_sections_from_recipe(sections) do
    if sections == [] do
      [blank_section()]
    else
      Enum.map(sections, fn section ->
        rows =
          section.ingredients
          |> Enum.map(&row_from_recipe_ingredient/1)
          |> annotate_rows([])

        %{
          title: section.title || "",
          ingredients: rows,
          instructions: section_instructions_text(section)
        }
      end)
    end
  end

  defp row_from_recipe_ingredient(%RecipeIngredient{} = line) do
    parsed = IngredientParser.parse(line.raw_text || "")
    name = parsed_name(parsed, line)
    raw = line.raw_text || RecipeIngredient.display(line)
    existing = Map.get(line, :ingredient)

    %{
      raw: raw,
      name: name,
      notes: line.notes,
      quantity: line.quantity,
      unit: line.unit,
      amount_dimension: line.amount_dimension,
      measurement_components: line.measurement_components || [],
      measurement_kind: line.measurement_kind || :unknown,
      grams: line.grams,
      conversion_source: line.conversion_source,
      create_new: is_nil(line.ingredient_id),
      original_name: name,
      original_quantity: line.quantity,
      original_unit: line.unit || "",
      original_notes: line.notes || "",
      match: recipe_line_match(line, existing, name)
    }
  end

  defp recipe_line_match(line, existing, name) do
    candidate =
      if line.ingredient_id && existing do
        existing_candidate(line.ingredient_id, existing, name)
      end

    %{
      selected_id: line.ingredient_id,
      selected_name: existing && existing.canonical_name,
      candidates: if(candidate, do: [candidate], else: []),
      status: if(line.ingredient_id, do: :suggested, else: :new),
      confidence: candidate && candidate.score,
      reason: (candidate && candidate.reason) || atom(line.match_reason),
      conversions: nil
    }
  end

  defp existing_candidate(ingredient_id, existing, name) do
    score =
      case Matcher.candidates(name, ingredients: [existing], limit: 1) do
        [candidate | _] -> %{score: candidate.score, reason: candidate.reason}
        [] -> %{score: 0.0, reason: :none}
      end

    %{
      ingredient_id: ingredient_id,
      name: existing.canonical_name,
      score: score.score,
      reason: score.reason
    }
  end

  defp parsed_name(parsed, line) do
    cond do
      is_binary(parsed.name) and String.trim(parsed.name) != "" ->
        String.trim(parsed.name)

      is_binary(line.ingredient && line.ingredient.canonical_name) ->
        line.ingredient.canonical_name

      true ->
        String.trim(line.raw_text || "")
    end
  end

  defp section_instructions_text(section) do
    numbered? = Instructions.numbering?(section)

    section.steps
    |> Enum.with_index(1)
    |> Enum.map_join("\n", fn {step, index} ->
      cond do
        numbered? and step.numbered -> "#{index}. #{step.text}"
        step.numbered -> step.text
        true -> "- #{step.text}"
      end
    end)
  end

  defp sections_from_params(nil, current), do: current

  defp sections_from_params(sections, current) when is_map(sections) do
    parsed =
      sections
      |> Enum.sort_by(fn {key, _value} -> parse_index(key) || 0 end)
      |> Enum.with_index()
      |> Enum.map(fn {{_key, value}, index} ->
        section_from_params(value, Enum.at(current, index))
      end)

    if parsed == [], do: current, else: parsed
  end

  defp sections_from_params(_sections, current), do: current

  defp section_from_params(section, old_section) when is_map(section) do
    old_rows = (old_section && old_section.ingredients) || []

    rows =
      case section["ingredients"] do
        ingredients when is_map(ingredients) ->
          ingredients
          |> Enum.sort_by(fn {key, _value} -> parse_index(key) || 0 end)
          |> Enum.map(fn {_key, value} -> row_from_params(value) end)

        ingredients when is_binary(ingredients) ->
          rows_from_raw_text(ingredients)

        _other ->
          old_rows
      end

    %{
      title: to_string(section["title"] || ""),
      ingredients: annotate_rows(rows, old_rows),
      instructions: to_string(section["instructions"] || "")
    }
  end

  defp section_from_params(_section, old_section), do: old_section || blank_section()

  defp rows_from_raw_text(text) do
    text
    |> String.split("\n", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(fn raw ->
      parsed = IngredientParser.parse(raw)

      %{
        raw: raw,
        name: parsed.name || "",
        notes: parsed.notes,
        quantity: parsed.quantity,
        unit: parsed.unit,
        amount_dimension: parsed.amount_dimension,
        measurement_components: parsed.measurement_components || [],
        measurement_kind: parsed.measurement_kind || :unknown,
        grams: parsed.grams,
        conversion_source: parsed.conversion_source,
        create_new: parsed.group? == false and is_nil(parsed.name),
        original_name: parsed.name || "",
        original_quantity: parsed.quantity,
        original_unit: parsed.unit || "",
        original_notes: parsed.notes || "",
        match: %{
          selected_id: nil,
          selected_name: nil,
          candidates: [],
          status: :new,
          confidence: nil,
          reason: :created,
          conversions: nil
        }
      }
    end)
  end

  defp row_from_params(params) do
    original_name = text(params["original_name"])
    name = text(params["name"])
    original_quantity = params["original_quantity"]
    original_unit = params["original_unit"]
    original_notes = text(params["original_notes"])
    changed_core = core_changed?(params, name, original_name)

    unit = nil_if_blank(params["unit"])
    quantity = quantity(params["quantity"])
    notes = blank_to_nil(text(params["notes"]))

    raw =
      if changed_core or (notes || "") != original_notes do
        rebuild_raw(name, quantity, unit, notes)
      else
        text(params["raw"])
      end

    {selected_id, create_new, confidence, reason} = match_from_params(params)

    %{
      raw: raw,
      name: name,
      notes: notes,
      quantity: quantity,
      unit: unit,
      amount_dimension: row_dimension(params, changed_core, unit, quantity),
      measurement_components: row_components(params, changed_core, quantity, unit),
      measurement_kind: row_kind(params, changed_core),
      grams: row_grams(params, changed_core),
      conversion_source: row_conversion_source(params, changed_core),
      create_new: create_new,
      original_name: original_name,
      original_quantity: decimal_or_nil(original_quantity),
      original_unit: original_unit || "",
      original_notes: original_notes,
      match: %{
        selected_id: selected_id,
        selected_name: nil,
        candidates: [],
        status: if(create_new, do: :new, else: :suggested),
        confidence: confidence,
        reason: reason,
        conversions: nil
      }
    }
  end

  defp core_changed?(params, name, original_name) do
    name != original_name or
      text(params["quantity"]) != text(params["original_quantity"]) or
      text(params["unit"]) != text(params["original_unit"])
  end

  defp match_from_params(params) do
    case text(params["match_id"]) do
      choice when choice in ["", "new"] ->
        {nil, true, nil, :created}

      choice ->
        case Integer.parse(choice) do
          {selected_id, _rest} ->
            {selected_id, false, float(params["match_confidence"]), atom(params["match_reason"])}

          :error ->
            {nil, true, nil, :created}
        end
    end
  end

  defp annotate_rows(rows, old_rows) do
    annotated = Importer.annotate(%{ingredients: rows}).ingredients

    annotated
    |> Enum.zip(rows)
    |> Enum.with_index()
    |> Enum.map(fn {{row, original_row}, index} ->
      merge_row_match(row, Enum.at(old_rows, index), original_row)
    end)
  end

  defp merge_row_match(row, old_row, original_row) do
    previous_match = match_or_empty(old_row)
    original_match = match_or_empty(original_row)
    old_match = if map_size(previous_match) == 0, do: original_match, else: previous_match
    new_match = row.match
    selected_id = selected_match_id(row, new_match, previous_match, original_match)
    candidates = row_candidates(previous_match, original_match, new_match, selected_id, old_match)

    %{row | match: build_row_match(new_match, candidates, selected_id, old_match, row.create_new)}
  end

  defp match_or_empty(%{match: match}) when is_map(match), do: match
  defp match_or_empty(_row), do: %{}

  defp row_candidates(previous_match, original_match, new_match, selected_id, old_match) do
    merge_candidates(
      candidates_of(previous_match) ++ candidates_of(original_match),
      candidates_of(new_match),
      selected_id,
      old_match
    )
  end

  defp candidates_of(match), do: List.wrap(Map.get(match, :candidates))

  defp build_row_match(new_match, candidates, selected_id, old_match, create_new) do
    selected = Enum.find(candidates, &(&1.ingredient_id == selected_id))

    %{
      selected_id: selected_id,
      selected_name: selected && selected.name,
      candidates: candidates,
      status:
        row_match_status(
          %{create_new: create_new, match: %{selected_id: selected_id}},
          candidates
        ),
      confidence: selected && selected.score,
      reason: selected && selected.reason,
      conversions: new_match.conversions || Map.get(old_match, :conversions)
    }
  end

  defp selected_match_id(%{create_new: true}, _new_match, _previous_match, _original_match),
    do: nil

  defp selected_match_id(row, new_match, previous_match, original_match) do
    param_selected = Map.get(original_match, :selected_id)
    previous_selected = Map.get(previous_match, :selected_id)
    name_changed? = row.name != Map.get(row, :original_name, row.name)

    cond do
      is_integer(param_selected) and param_selected != previous_selected ->
        param_selected

      name_changed? ->
        new_match.selected_id || param_selected || previous_selected

      is_integer(param_selected) ->
        param_selected

      is_integer(previous_selected) ->
        previous_selected

      true ->
        new_match.selected_id
    end
  end

  defp merge_candidates(selected_candidates, new_candidates, selected_id, old_match) do
    candidates =
      (selected_candidates ++ new_candidates)
      |> Enum.uniq_by(& &1.ingredient_id)
      |> Enum.sort_by(fn candidate ->
        score = candidate.score || 0.0
        {-score, to_string(candidate.name)}
      end)

    if is_integer(selected_id) and not Enum.any?(candidates, &(&1.ingredient_id == selected_id)) do
      selected_candidate = %{
        ingredient_id: selected_id,
        name: Map.get(old_match, :selected_name) || "Current ingredient",
        score: Map.get(old_match, :confidence) || 0.0,
        reason: :current
      }

      [selected_candidate | candidates]
    else
      candidates
    end
  end

  defp row_match_status(%{create_new: true}, _candidates), do: :new

  defp row_match_status(%{match: %{selected_id: selected_id}}, candidates)
       when is_integer(selected_id) do
    case Enum.find(candidates, &(&1.ingredient_id == selected_id)) do
      %{score: score} when is_number(score) ->
        cond do
          score >= Matcher.auto_threshold() -> :auto
          score >= Matcher.suggest_threshold() -> :suggested
          true -> :review
        end

      _other ->
        :review
    end
  end

  defp row_match_status(_row, _candidates), do: :new

  defp structured_rows(sections) do
    Enum.flat_map(sections, fn section ->
      group_name = blank_to_nil(String.trim(section.title))

      section.ingredients
      |> Enum.reject(&(&1.name == "" and &1.raw == ""))
      |> Enum.map(fn row ->
        %{
          raw: row.raw,
          name: row.name,
          notes: row.notes,
          group_name: group_name,
          quantity: row.quantity,
          unit: row.unit,
          amount_dimension: row.amount_dimension,
          measurement_components: row.measurement_components,
          measurement_kind: row.measurement_kind,
          grams: row.grams,
          conversion_source: row.conversion_source,
          match: row.match,
          create_new: row.create_new
        }
      end)
    end)
  end

  defp section_ingredient_count(sections) do
    sections
    |> Enum.flat_map(fn section -> section.ingredients end)
    |> Enum.count(&(&1.name != "" or &1.raw != ""))
  end

  defp sections_raw_ingredients(sections) do
    sections
    |> Enum.flat_map(fn section ->
      title = String.trim(section.title)

      lines =
        section.ingredients
        |> Enum.reject(&(&1.name == "" and &1.raw == ""))
        |> Enum.map(&row_display_text/1)

      cond do
        lines == [] -> []
        title == "" -> lines
        true -> ["#{title}:" | lines]
      end
    end)
    |> Enum.join("\n")
  end

  defp row_display_text(row) do
    if is_binary(row.raw) and row.raw != "" do
      row.raw
    else
      rebuild_raw(row.name, row.quantity, row.unit, row.notes)
    end
  end

  defp sections_instructions(sections) do
    sections
    |> Enum.map(fn section ->
      title = String.trim(section.title)
      body = Instructions.normalize_text(section.instructions)

      cond do
        title != "" and is_binary(body) and body != "" -> "#{title}:\n#{body}"
        is_binary(body) and body != "" -> body
        true -> nil
      end
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
    |> blank_to_nil()
  end

  defp rebuild_raw(name, quantity, unit, notes) do
    amount =
      [decimal(quantity), raw_unit(unit, quantity)]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(" ")

    line =
      [amount, name]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(" ")

    case notes do
      nil -> line
      note -> if(line == "", do: note, else: "#{line} (#{note})")
    end
  end

  defp raw_unit(unit, _quantity) when unit in [nil, "", "each"], do: nil

  defp raw_unit(unit, %Decimal{} = quantity) do
    if Decimal.compare(quantity, Decimal.new(1)) in [:gt] and
         unit not in ~w(g kg mg ml l oz lb tbsp tsp) and not String.ends_with?(unit, "s") do
      unit <> "s"
    else
      unit
    end
  end

  defp raw_unit(unit, _quantity), do: unit

  defp row_dimension(_params, true, unit, quantity), do: infer_dimension(unit, quantity)
  defp row_dimension(params, false, _unit, _quantity), do: atom(params["amount_dimension"])

  defp row_components(_params, true, quantity, unit), do: primary_components(quantity, unit)

  defp row_components(params, false, _quantity, _unit),
    do: decode_components(params["measurement_components"])

  defp row_kind(_params, true), do: :unknown

  defp row_kind(params, false), do: atom(params["measurement_kind"]) || :unknown

  defp row_grams(_params, true), do: nil
  defp row_grams(params, false), do: decimal_or_nil(params["grams"])

  defp row_conversion_source(_params, true), do: :none
  defp row_conversion_source(params, false), do: atom(params["conversion_source"])

  defp match_id(%{create_new: false, match: %{selected_id: id}}) when is_integer(id), do: id
  defp match_id(_row), do: nil

  defp match_candidates(%{match: %{candidates: candidates}}) when is_list(candidates),
    do: candidates

  defp match_candidates(_row), do: []

  defp match_confidence(%{match: %{confidence: confidence}}), do: confidence
  defp match_confidence(_row), do: nil

  defp match_reason(%{match: %{reason: reason}}), do: reason
  defp match_reason(_row), do: nil

  defp match_hint(%{create_new: true, match: %{candidates: candidates}})
       when candidates != [] do
    "keeping as a new ingredient; choose a match above if one fits"
  end

  defp match_hint(%{create_new: true}) do
    "no close match; a new ingredient will be created"
  end

  defp match_hint(%{match: %{status: :auto, confidence: confidence}}) do
    "auto-linked at #{percent(confidence)}"
  end

  defp match_hint(%{match: %{status: :suggested, confidence: confidence}}) do
    "suggested (#{percent(confidence)}); confirm or create new"
  end

  defp match_hint(%{match: %{status: :review, confidence: confidence}}) do
    "saved match is weak (#{percent(confidence)}); review or choose another"
  end

  defp match_hint(_row), do: "no close match; a new ingredient will be created"

  defp match_row_class(%{match: %{status: :review}}), do: "bg-warning/5"
  defp match_row_class(_row), do: nil

  defp match_hint_class(%{match: %{status: :review}}), do: "text-warning"
  defp match_hint_class(_row), do: "muted"

  defp preview_steps(section) do
    section
    |> Map.get(:instructions, "")
    |> Instructions.parse()
    |> Enum.flat_map(& &1.steps)
  end

  defp preview_marker(section, step, index) do
    if preview_numbered?(section) and step.numbered, do: "#{index}.", else: "•"
  end

  defp preview_numbered?(section) do
    Instructions.numbering?(%Instructions.Section{title: Map.get(section, :title)})
  end

  defp percent(nil), do: "—"
  defp percent(score) when is_number(score), do: "#{round(score * 100)}%"
  defp percent(_score), do: "—"

  defp decimal(nil), do: ""
  defp decimal(%Decimal{} = value), do: Decimal.to_string(value)

  defp quantity(nil), do: nil
  defp quantity(""), do: nil
  defp quantity(value), do: decimal_or_nil(value)

  defp decimal_or_nil(nil), do: nil
  defp decimal_or_nil(""), do: nil
  defp decimal_or_nil(%Decimal{} = value), do: value

  defp decimal_or_nil(value) do
    case Measurement.number(to_string(value)) do
      {:ok, decimal} -> decimal
      :error -> nil
    end
  end

  defp infer_dimension(nil, _quantity), do: nil

  defp infer_dimension(unit, quantity) do
    case Measurement.dimension(unit) do
      nil -> if(quantity, do: :count, else: nil)
      dimension -> dimension
    end
  end

  defp primary_components(nil, _unit), do: []

  defp primary_components(quantity, unit) do
    [%{"value" => Decimal.to_string(quantity), "unit" => unit, "role" => "primary"}]
  end

  defp decode_components(nil), do: []
  defp decode_components(""), do: []

  defp decode_components(text) do
    case Jason.decode(text) do
      {:ok, list} when is_list(list) -> list
      _other -> []
    end
  end

  defp atom(nil), do: nil
  defp atom(""), do: nil
  defp atom(value) when is_atom(value), do: value

  defp atom(value) when is_binary(value) do
    String.to_existing_atom(value)
  rescue
    ArgumentError -> nil
  end

  defp atom(_value), do: nil

  defp text(nil), do: ""
  defp text(value), do: value |> to_string() |> String.trim()

  defp nil_if_blank(value), do: blank_to_nil(text(value))

  defp float(nil), do: nil
  defp float(""), do: nil

  defp float(value) do
    case Float.parse(to_string(value)) do
      {number, _rest} -> number
      :error -> nil
    end
  end

  defp parse_index(index) when is_integer(index), do: index

  defp parse_index(index) when is_binary(index) do
    case Integer.parse(index) do
      {value, _rest} -> value
      :error -> nil
    end
  end

  defp parse_index(_index), do: nil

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

  defp meal_tag_label(:meal_breakfast), do: "Breakfast"
  defp meal_tag_label(:meal_lunch), do: "Lunch"
  defp meal_tag_label(:meal_dinner), do: "Dinner"
  defp meal_tag_label(:meal_snacks), do: "Snacks"

  defp portion_weight(recipe) do
    case Recipes.portion_weight(recipe) do
      {:ok, grams} -> "#{format_grams(grams)} cooked per serving"
      :unknown -> "unknown"
    end
  end

  defp format_grams(%Decimal{} = grams), do: "#{Decimal.round(grams, 0)} g"
  defp format_grams(grams), do: "#{grams} g"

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

  defp role_atom(role) when is_atom(role) do
    if role in Recipe.roles(), do: role, else: :entree
  end

  defp role_atom(role) when is_binary(role),
    do: Enum.find(Recipe.roles(), :entree, &(Atom.to_string(&1) == role))

  defp role_atom(_role), do: :entree

  defp public_url(recipe) do
    String.trim_trailing(MiseWeb.Endpoint.url(), "/") <> ~p"/r/#{recipe.slug}"
  end

  defp blank_string(nil), do: ""
  defp blank_string(value), do: to_string(value)

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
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

  defp load_rating_state(socket, recipe) do
    user = socket.assigns.current_user
    ratings = Recipes.list_ratings(recipe.id)
    users_by_id = Map.new(Accounts.list_users(), &{&1.id, &1})
    my_rating = Enum.find(ratings, &(&1.user_id == user.id))
    last_cooked_on = max_date(recipe.last_cooked_on, WeekPlans.last_cooked_on(recipe.id))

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
    |> assign(:last_cooked_on, last_cooked_on)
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
             |> put_flash(:info, "Rating saved.")
             |> push_event("close-dialog", %{id: "recipe-ratings"})}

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

  defp mark_cooked(socket, user) do
    case socket.assigns.recipe do
      %Recipe{} = recipe ->
        case Recipes.mark_cooked(recipe, user) do
          {:ok, updated} ->
            last_cooked_on =
              max_date(updated.last_cooked_on, WeekPlans.last_cooked_on(updated.id))

            {:noreply,
             socket
             |> assign(:recipe, updated)
             |> assign(:last_cooked_on, last_cooked_on)
             |> put_flash(:info, "Marked cooked today.")}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, "Could not save that cooked date.")}
        end

      _other ->
        {:noreply, put_flash(socket, :error, "That recipe no longer exists.")}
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

  defp rating_count_text(0), do: "No ratings"
  defp rating_count_text(1), do: "1 rating"
  defp rating_count_text(count), do: "#{count} ratings"

  defp format_date(nil), do: nil
  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%d %b %Y")

  defp max_date(nil, right), do: right
  defp max_date(left, nil), do: left

  defp max_date(%Date{} = left, %Date{} = right),
    do: if(Date.compare(left, right) == :lt, do: right, else: left)

  defp user_name(user_id, users_by_id) do
    case Map.get(users_by_id, user_id) do
      %{display_name: name} when is_binary(name) -> name
      _other -> "Household member"
    end
  end

  defp error_messages(%Ecto.Changeset{} = changeset) do
    Enum.map(changeset.errors, fn {field, {message, _opts}} -> "#{field} #{message}" end)
  end

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {value, ""} when value > 0 -> {:ok, value}
      _ -> :error
    end
  end

  defp parse_id(id) when is_integer(id) and id > 0, do: {:ok, id}
  defp parse_id(_), do: :error
end

defmodule MiseWeb.RecipeLive do
  @moduledoc """
  A dedicated signed-in recipe page: create (`/recipes/new`), detail
  (`/recipes/:id`), edit in a drawer, and delete behind a confirmation.

  Meal tags are four explicit checkboxes, separate from the culinary `role`.
  They decide planner eligibility; the form always sends a value for each tag,
  so clearing every box really clears the tags and the page warns that the
  recipe will not be planned. New recipes start from their role's tags.
  """

  use MiseWeb, :live_view

  alias Mise.Recipes
  alias Mise.Recipes.{Recipe, RecipeIngredient}

  on_mount {MiseWeb.Auth, :require_authenticated}

  @tag_fields ~w(meal_breakfast meal_lunch meal_dinner meal_snacks)

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:recipe, nil)
      |> assign(:ingredients, [])
      |> assign(:form, new_form())
      |> assign(:errors, [])
      |> assign(:tags_source_role, :entree)
      |> assign(:tags_touched, false)
      |> assign(:drawer_open, false)
      |> assign(:form_version, 0)
      |> assign(:page_title, "New recipe")
      |> assign(:active, :recipes)

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    case socket.assigns.live_action do
      :new ->
        {:noreply, socket}

      :show ->
        if connected?(socket) do
          load_recipe(socket, params["id"])
        else
          {:noreply, socket}
        end
    end
  end

  defp load_recipe(socket, id) do
    with {:ok, integer} <- parse_id(id),
         %Recipe{} = recipe <- Recipes.get_recipe(integer) do
      recipe = Recipes.preload_recipe(recipe)

      {:noreply,
       socket
       |> assign(:recipe, recipe)
       |> assign(:ingredients, Recipes.core_ingredients(recipe))
       |> assign(:form, form_from_recipe(recipe))
       |> assign(:errors, [])
       |> assign(:tags_source_role, recipe.role)
       |> assign(:tags_touched, true)
       |> assign(:page_title, recipe.title)}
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

    {:noreply,
     socket
     |> assign(:form, form)
     |> assign(:tags_touched, touched)
     |> assign(:form_version, socket.assigns.form_version + 1)}
  end

  def handle_event("open_editor", _params, socket) do
    {:noreply,
     socket
     |> assign(:drawer_open, true)
     |> assign(:form_version, socket.assigns.form_version + 1)}
  end

  def handle_event("close_editor", _params, socket) do
    {:noreply, assign(socket, :drawer_open, false)}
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

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={@active}>
      <%= cond do %>
        <% @recipe -> %>
          <.recipe_detail
            recipe={@recipe}
            ingredients={@ingredients}
            form={@form}
            errors={@errors}
            drawer_open={@drawer_open}
            form_version={@form_version}
          />
        <% @live_action == :show -> %>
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
            tags_touched={@tags_touched}
            title="New recipe"
          />
      <% end %>
    </Layouts.app>
    """
  end

  # ---------------------------------------------------------------------------
  # Detail
  # ---------------------------------------------------------------------------

  attr :recipe, :any, required: true
  attr :ingredients, :list, required: true
  attr :form, :map, required: true
  attr :errors, :list, required: true
  attr :drawer_open, :boolean, required: true
  attr :form_version, :integer, required: true

  defp recipe_detail(assigns) do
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
        <.badge :for={tag <- meal_tags(@recipe)} tone={:primary}>{meal_tag_label(tag)}</.badge>
        <.badge :if={meal_tags(@recipe) == []} tone={:warning}>
          not eligible for planning
        </.badge>
      </:meta>
      <:actions>
        <.link navigate={~p"/recipes"} class="btn btn-ghost btn-sm">All recipes</.link>
        <button
          type="button"
          class="btn btn-outline btn-sm"
          phx-click={JS.push("open_editor") |> open_drawer("recipe-edit")}
          aria-controls="recipe-edit"
        >
          Edit
        </button>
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

    <div class="mt-6 grid gap-6 lg:grid-cols-[minmax(0,1fr)_20rem]">
      <div class="space-y-6">
        <section :if={@recipe.image_url} class="index-card overflow-hidden">
          <img src={@recipe.image_url} alt={@recipe.title} class="max-h-96 w-full object-cover" />
        </section>

        <.section_card title="Ingredients" subtitle={"#{length(@ingredients)} lines"}>
          <div :if={@ingredients != []} class="space-y-4">
            <div :for={{group, lines} <- grouped_ingredients(@ingredients)} class="space-y-1">
              <h3 :if={group} class="eyebrow">{group}</h3>
              <ul class="divide-y divide-base-200">
                <li
                  :for={line <- lines}
                  class="flex flex-wrap items-baseline justify-between gap-2 py-2"
                >
                  <span>{RecipeIngredient.display(line)}</span>
                  <span :if={line.notes} class="text-xs muted">{line.notes}</span>
                  <span :if={line.grams} class="shrink-0 text-xs muted">
                    {format_grams(line.grams)}
                  </span>
                </li>
              </ul>
            </div>
          </div>
          <.empty_state :if={@ingredients == []} icon="hero-list-bullet" title="No ingredients yet">
            Edit the recipe to add one line per ingredient.
          </.empty_state>
        </.section_card>

        <.section_card title="Instructions">
          <div :if={steps(@recipe.instructions) != []} class="space-y-3">
            <p
              :for={{step, index} <- Enum.with_index(steps(@recipe.instructions), 1)}
              class="whitespace-pre-line leading-relaxed"
            >
              <span class="mr-2 font-display text-lg font-semibold text-primary">{index}.</span>{step}
            </p>
          </div>
          <p :if={steps(@recipe.instructions) == []} class="text-sm muted">
            No instructions recorded yet.
          </p>
        </.section_card>
      </div>

      <aside class="space-y-4">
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

    <.drawer id="recipe-edit" title="Edit recipe">
      <div
        :if={@drawer_open}
        id={"recipe-editor-open-#{@form_version}"}
        phx-mounted={open_drawer("recipe-edit")}
      >
      </div>
      <.recipe_form_body
        recipe={@recipe}
        form={@form}
        errors={@errors}
        tags_touched={true}
      />
      <:footer>
        <div class="flex justify-end gap-2">
          <button
            type="button"
            class="btn btn-ghost btn-sm"
            phx-click={JS.push("close_editor") |> close_drawer("recipe-edit")}
          >
            Cancel
          </button>
          <button type="submit" form="recipe-form" class="btn btn-primary btn-sm">Save changes</button>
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
          tags_touched={@tags_touched}
        />
      </.section_card>
    </div>
    """
  end

  attr :recipe, :any, default: nil
  attr :form, :map, required: true
  attr :errors, :list, required: true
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
        <legend class="eyebrow mb-2">Basics</legend>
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
          No meal tags selected — this recipe will not be eligible for planning.
        </p>
      </fieldset>

      <fieldset class="space-y-3 border-t border-base-200 pt-5">
        <legend class="eyebrow mb-2">Ingredients</legend>
        <.field
          for="recipe-ingredients"
          label="One ingredient per line"
          hint="Quantities in grams or common units parse best."
        >
          <textarea
            id="recipe-ingredients"
            name="recipe[raw_ingredients]"
            rows="6"
            class="textarea textarea-bordered w-full"
          >{field(@form, :raw_ingredients)}</textarea>
        </.field>
      </fieldset>

      <fieldset class="space-y-3 border-t border-base-200 pt-5">
        <legend class="eyebrow mb-2">Instructions</legend>
        <.field for="recipe-instructions" label="Method">
          <textarea
            id="recipe-instructions"
            name="recipe[instructions]"
            rows="8"
            class="textarea textarea-bordered w-full"
          >{field(@form, :instructions)}</textarea>
        </.field>
      </fieldset>

      <fieldset class="space-y-3 border-t border-base-200 pt-5">
        <legend class="eyebrow mb-2">Publishing</legend>
        <.field for="recipe-image" label="Image URL">
          <input
            id="recipe-image"
            type="url"
            name="recipe[image_url]"
            value={field(@form, :image_url)}
            class="input input-bordered w-full"
          />
        </.field>
        <.checkbox_field
          id="recipe-public"
          name="recipe[public]"
          label="List in public browse"
          checked={field(@form, :public) == "true"}
          hint="The public page stays read-only either way."
        />
      </fieldset>

      <div class="flex flex-wrap items-center justify-end gap-2 border-t border-base-200 pt-5">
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
    attrs = recipe_attrs(params)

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
         |> assign(:drawer_open, true)
         |> assign(:form_version, socket.assigns.form_version + 1)
         |> assign(:errors, error_messages(changeset))}
    end
  end

  defp recipe_attrs(params) do
    %{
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
      raw_ingredients: params["raw_ingredients"] || "",
      instructions: blank_to_nil(params["instructions"]),
      meal_breakfast: params["meal_breakfast"] == "true",
      meal_lunch: params["meal_lunch"] == "true",
      meal_dinner: params["meal_dinner"] == "true",
      meal_snacks: params["meal_snacks"] == "true"
    }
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
                 active_minutes image_url public raw_ingredients instructions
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
      instructions: ""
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

  defp steps(nil), do: []
  defp steps(text), do: text |> String.split(~r/\n\s*\n/, trim: true) |> Enum.map(&String.trim/1)

  defp grouped_ingredients(lines), do: RecipeIngredient.grouped(lines)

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

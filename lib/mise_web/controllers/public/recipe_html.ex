defmodule MiseWeb.Public.RecipeHTML do
  @moduledoc "Public recipe page and 404."
  use MiseWeb, :html

  alias Mise.Recipes.{Instructions, Recipe, RecipeIngredient}

  def show(assigns) do
    ~H"""
    <Layouts.public flash={%{}} current_user={assigns[:current_user]} wide>
      <article class="w-full space-y-8">
        <header class="space-y-2">
          <p class="text-xs uppercase tracking-wide opacity-60">
            <.link navigate={~p"/recipes"} class="link link-hover">Browse recipes</.link>
            <span :if={@recipe.cuisine}> · {@recipe.cuisine}</span>
          </p>
          <h1 class="display-xl">{@recipe.title}</h1>
          <p class="text-sm opacity-70">
            {servings(@recipe)} · {time(@recipe)} · <span class="capitalize">{role(@recipe)}</span>
            <span :if={@recipe.chef_or_origin}> · {@recipe.chef_or_origin}</span>
          </p>
          <.link
            :if={@parent}
            href={~p"/r/#{@parent.slug}"}
            class="text-sm link link-hover opacity-70"
          >
            Part of {@parent.title}
          </.link>
        </header>

        <img
          :if={@recipe.image_url}
          src={@recipe.image_url}
          alt={@recipe.title}
          class="w-full rounded-box object-cover"
        />

        <p
          :if={@recipe.notes}
          class="border-l-4 border-l-primary/60 pl-4 leading-relaxed opacity-80"
        >
          {@recipe.notes}
        </p>

        <details
          :if={length(@sections) > 1 and @ingredient_summary != []}
          id="total-ingredients"
          class="rounded-box border border-base-300"
        >
          <summary class="flex cursor-pointer list-none items-center justify-between gap-2 px-4 py-3">
            <span class="text-lg font-semibold">All ingredients</span>
            <span class="text-xs opacity-60">{length(@ingredient_summary)} items</span>
          </summary>
          <ul class="list-disc space-y-1 border-t border-base-300 px-6 py-3">
            <li :for={line <- @ingredient_summary}>
              {line.text}
              <span :if={line.notes} class="text-sm opacity-60"> ({line.notes})</span>
            </li>
          </ul>
        </details>

        <div :if={@sections != []} class="space-y-6">
          <section
            :for={{section, section_index} <- Enum.with_index(@sections, 1)}
            class="overflow-hidden rounded-box border border-base-300"
          >
            <div class="flex items-center gap-3 border-b border-base-300 bg-base-200/50 px-4 py-3">
              <span class="grid size-8 shrink-0 place-items-center rounded-full bg-primary/10 font-display text-sm font-semibold text-primary">
                {section_index}
              </span>
              <h2 class="text-xl font-semibold">{section.title || "Method"}</h2>
            </div>

            <div class={[
              "grid gap-5 p-4",
              (section.ingredients != [] and section.steps != []) &&
                "lg:grid-cols-[minmax(0,22rem)_minmax(0,1fr)]"
            ]}>
              <div :if={section.ingredients != []} class="space-y-2">
                <h3 class="text-sm font-semibold uppercase tracking-wide opacity-70">
                  Ingredients
                  <span class="text-xs font-normal normal-case opacity-60">
                    ({length(section.ingredients)} lines)
                  </span>
                </h3>
                <ul class={[
                  "grid gap-x-6 gap-y-2 rounded-field bg-base-200/50 p-4 text-sm",
                  section.steps == [] && "sm:grid-cols-2 xl:grid-cols-3"
                ]}>
                  <li :for={ingredient <- section.ingredients} class="flex gap-2">
                    <span class="mt-2 size-1.5 shrink-0 rounded-full bg-primary/70" aria-hidden="true"></span>
                    <span>{RecipeIngredient.display(ingredient)}</span>
                  </li>
                </ul>
              </div>

              <div :if={section.steps != []} class="space-y-3">
                <h3
                  :if={section.ingredients != []}
                  class="text-sm font-semibold uppercase tracking-wide opacity-70"
                >
                  Method
                </h3>
                <div
                  :for={{step, index} <- Enum.with_index(section.steps, 1)}
                  class="flex items-start gap-3"
                >
                  <span
                    :if={Instructions.numbering?(section) and step.numbered}
                    class="mt-0.5 grid size-7 shrink-0 place-items-center rounded-full bg-primary/10 text-sm font-semibold text-primary"
                  >{index}.</span>
                  <p class="min-w-0 flex-1 leading-relaxed">{step.text}</p>
                </div>
              </div>
            </div>
          </section>
        </div>

        <section :if={@sections == []} class="space-y-2">
          <h2 class="text-xl font-semibold">Ingredients</h2>
          <p class="text-sm opacity-70">No ingredient lines recorded.</p>
        </section>

        <section :if={@components != []} class="space-y-2">
          <h2 class="text-xl font-semibold">Made of</h2>
          <ul class="list-disc space-y-1 pl-6">
            <li :for={component <- @components}>
              <.link href={~p"/r/#{component.recipe.slug}"} class="link link-hover">
                {component.recipe.title}
              </.link>
            </li>
          </ul>
        </section>

        <section :if={@recommendations != []} class="space-y-2">
          <h2 class="text-xl font-semibold">Serve with</h2>
          <ul class="list-disc space-y-1 pl-6">
            <li :for={recommendation <- @recommendations}>{target(recommendation)}</li>
          </ul>
        </section>

        <script type="application/ld+json">
          <%= Phoenix.HTML.raw(@json_ld) %>
        </script>
      </article>
    </Layouts.public>
    """
  end

  def not_found(assigns) do
    ~H"""
    <Layouts.public flash={%{}} current_user={assigns[:current_user]}>
      <div class="page-reading space-y-2 py-12 text-center">
        <h1 class="text-2xl font-semibold">Recipe not found</h1>
        <p class="text-sm opacity-70">The link may be stale, or the recipe was removed.</p>
        <.link navigate={~p"/browse"} class="btn btn-ghost">Browse recipes</.link>
      </div>
    </Layouts.public>
    """
  end

  defp servings(recipe), do: "#{recipe.servings} servings"

  defp time(recipe) do
    elapsed = Recipe.elapsed_minutes(recipe)
    active = Recipe.active_minutes(recipe)

    cond do
      elapsed > 0 and active > 0 -> "#{active} min active · #{elapsed} min elapsed"
      elapsed > 0 -> "#{elapsed} min elapsed"
      true -> "time unknown"
    end
  end

  defp role(recipe), do: recipe.role |> Atom.to_string() |> String.replace("_", " ")

  defp target(%{target: %Mise.Recipes.Recipe{} = recipe}) do
    assigns = %{recipe: recipe}

    ~H"""
    <.link href={~p"/r/#{@recipe.slug}"} class="link link-hover">{@recipe.title}</.link>
    """
  end

  defp target(%{target: %Mise.Ingredients.Ingredient{} = ingredient}) do
    assigns = %{ingredient: ingredient}

    ~H"""
    <span>{@ingredient.canonical_name}</span>
    """
  end

  defp target(_recommendation), do: ""
end

defmodule MiseWeb.Public.RecipeHTML do
  @moduledoc "Public recipe page and 404."
  use MiseWeb, :html

  alias Mise.Recipes.Recipe
  alias Mise.Recipes.RecipeIngredient

  def show(assigns) do
    ~H"""
    <Layouts.public flash={%{}} current_user={assigns[:current_user]}>
      <article class="page-reading space-y-8">
        <header class="space-y-2">
          <p class="text-xs uppercase tracking-wide opacity-60">
            <.link navigate={~p"/browse"} class="link link-hover">Browse recipes</.link>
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

        <section class="space-y-2">
          <h2 class="text-xl font-semibold">Ingredients</h2>
          <div :for={{group, lines} <- grouped(@ingredients)} class="space-y-1">
            <h3 :if={group} class="text-sm font-semibold uppercase tracking-wide opacity-60">
              {group}
            </h3>
            <ul class="list-disc space-y-1 pl-6">
              <li :for={ingredient <- lines}>
                {RecipeIngredient.display(ingredient)}
                <span :if={ingredient.notes} class="text-sm opacity-60">
                  ({ingredient.notes})
                </span>
              </li>
            </ul>
          </div>
          <p :if={@ingredients == []} class="text-sm opacity-70">No ingredient lines recorded.</p>

          <div :if={@components != []} class="pt-2">
            <h3 class="text-sm font-semibold uppercase tracking-wide opacity-60">
              Made of
            </h3>
            <ul class="list-disc space-y-1 pl-6">
              <li :for={component <- @components}>
                <.link href={~p"/r/#{component.recipe.slug}"} class="link link-hover">
                  {component.recipe.title}
                </.link>
              </li>
            </ul>
          </div>

          <div :if={@recommendations != []} class="pt-2">
            <h3 class="text-sm font-semibold uppercase tracking-wide opacity-60">
              Serve with
            </h3>
            <ul class="list-disc space-y-1 pl-6">
              <li :for={recommendation <- @recommendations}>{target(recommendation)}</li>
            </ul>
          </div>
        </section>

        <section class="space-y-3">
          <h2 class="text-xl font-semibold">Instructions</h2>
          <p :for={step <- steps(@recipe.instructions)} class="whitespace-pre-line leading-relaxed">
            {step}
          </p>
          <p :if={steps(@recipe.instructions) == []} class="text-sm opacity-70">
            No instructions recorded.
          </p>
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

  defp steps(nil), do: []

  defp steps(text) do
    text |> String.split(~r/\n\s*\n/, trim: true) |> Enum.map(&String.trim/1)
  end

  defp grouped(lines), do: RecipeIngredient.grouped(lines)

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

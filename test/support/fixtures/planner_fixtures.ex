defmodule Mise.PlannerFixtures do
  @moduledoc "Fixtures for planner recipes, ingredients, slots and candidates."

  alias Mise.Ingredients
  alias Mise.Ingredients.Ingredient
  alias Mise.PlanningFixtures
  alias Mise.Recipes

  @doc "Seeds the default purchase-unit catalog (onion, cabbage, herbs, …)."
  def seed_ingredients, do: Ingredients.seed_defaults()

  @doc "A catalog ingredient with a unique name unless one is supplied."
  def ingredient_fixture(attrs \\ %{}) do
    attrs = Map.new(attrs)
    unique = System.unique_integer([:positive])

    attrs =
      Map.merge(
        %{
          canonical_name: "planner ingredient #{unique}",
          category: :produce,
          is_perishable: true,
          default_unit: "each",
          default_grams_per_unit: 100
        },
        attrs
      )

    {:ok, ingredient} = Ingredients.create_ingredient(attrs)
    ingredient
  end

  @doc """
  Creates a recipe whose structured ingredient lines come from raw strings.

  Use gram lines ("150 g onion") or unit lines ("1 each onion") so the parser
  and purchase-unit math are exercised end to end.
  """
  def recipe_fixture(user, attrs \\ %{}, lines \\ []) do
    attrs = Map.new(attrs)

    attrs =
      Map.merge(
        %{
          title: "Planner recipe #{System.unique_integer([:positive])}",
          role: :entree,
          servings: 2,
          raw_ingredients: Enum.join(lines, "\n")
        },
        attrs
      )

    {:ok, recipe} = Recipes.create_recipe(attrs, user)
    recipe
  end

  @doc "Loads the planner's recipe/ingredient context maps for an audit."
  def audit_context(recipes) do
    recipes = List.wrap(recipes)

    %{
      recipes: Map.new(recipes, &{&1.id, &1}),
      ingredients: Map.new(recipes, &{&1.id, Recipes.core_ingredients(&1)})
    }
  end

  @doc "A candidate map for the solver, defaulting to a catalog recipe."
  def candidate_fixture(recipe, attrs \\ %{}) do
    Map.merge(
      %{
        recipe_id: recipe.id,
        recipe: recipe,
        title: recipe.title,
        role: recipe.role,
        cuisine: recipe.cuisine,
        servings: recipe.servings,
        est_skill_required: 1,
        est_time_minutes: 30,
        core_proteins: [],
        source: :catalog
      },
      Map.new(attrs)
    )
  end

  @doc "A booked week plan with slots the planner can fill."
  def plan_with_slots(
        users,
        week_start \\ PlanningFixtures.week_start_fixture(1),
        slot_types \\ [:dinner]
      ) do
    plan = PlanningFixtures.week_plan_fixture(%{week_start_date: week_start})
    date = week_start

    slots =
      for user <- users,
          slot_type <- slot_types do
        PlanningFixtures.slot_fixture(plan, user, %{date: date, slot_type: slot_type})
      end

    {plan, slots}
  end

  @doc "A perishable ingredient with a resolvable catalog row."
  def catalog_ingredient(name) do
    Ingredients.get_by_name(name) || ingredient_fixture(%{canonical_name: name})
  end

  @doc "Sets a purchase unit on an existing ingredient, for adversarial cases."
  def with_purchase_unit(%Ingredient{} = ingredient, unit, grams) do
    {:ok, updated} =
      Ingredients.update_ingredient(ingredient, %{
        default_unit: unit,
        default_grams_per_unit: Decimal.new(grams)
      })

    updated
  end
end

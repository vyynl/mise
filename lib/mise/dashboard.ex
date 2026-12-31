defmodule Mise.Dashboard do
  @moduledoc """
  Read-only composition for the signed-in home dashboard.

  The LiveView renders this struct; it performs no queries of its own. Every
  read goes through a context: week slots and plans through `Mise.WeekPlans`,
  recipes through `Mise.Recipes`, shopping counts through `Mise.ShoppingList`,
  and nutrition targets/fallbacks through `Mise.Planning`.

  ## Nutrition is owner-only and display-gated

  `summary/2` only computes the nutrition block when the signed-in user has
  `show_nutrition: true`. When goals are off or incomplete it returns a state
  marker, never numbers. The block is never placed in any other field, so the
  template cannot accidentally render it for a hidden-nutrition user. Fallback
  macros are used silently in the weekly/daily totals and never listed by name
  outside the planning settings.

  Weekly targets are the daily target × 7 for v1; there is no second target
  store.
  """

  alias Mise.Accounts
  alias Mise.Planner.{AssumedIntake, Macros}
  alias Mise.Planning
  alias Mise.Planning.InternalApi, as: PlanningApi
  alias Mise.Recipes
  alias Mise.ShoppingList
  alias Mise.Week
  alias Mise.WeekPlans

  @doc """
  Builds the dashboard summary for `user`.

  Options: `:today` (test seam), `:week_plan`, `:users` (test seams).
  """
  def summary(%Accounts.User{} = user, opts \\ []) do
    today = Keyword.get(opts, :today, Date.utc_today())
    week_start = Week.start(today)
    users = Keyword.get_lazy(opts, :users, fn -> Accounts.list_users() end)
    users_by_id = Map.new(users, &{&1.id, &1})

    plan =
      Keyword.get_lazy(opts, :week_plan, fn ->
        WeekPlans.get_week_plan_by_week_start(week_start)
      end)

    slots = if plan, do: WeekPlans.list_slots(plan), else: []
    dishes = if plan, do: WeekPlans.list_dishes(plan), else: %{}

    recipe_ids =
      (Enum.map(slots, & &1.recipe_id) ++
         Enum.flat_map(dishes, fn {_slot_id, rows} -> Enum.map(rows, & &1.recipe_id) end))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    recipes = Recipes.list_recipes_by_ids(recipe_ids)
    today_slots = Enum.filter(slots, &(&1.date == today))

    %{
      today: today,
      week_start: week_start,
      week_plan: plan,
      approved?: WeekPlans.approved?(plan),
      today_slots: today_slots,
      today_meals: today_meals(today_slots, slots, recipes, users_by_id, dishes),
      missing_meals: missing_meals(slots, today_slots, user, today),
      shopping: shopping_counts(),
      featured: featured_recipes(slots, dishes),
      discover_weekly: discover_weekly(user, slots, dishes, week_start),
      users_by_id: users_by_id,
      nutrition: nutrition(user, slots, recipes, today, week_start, dishes)
    }
  end

  defp today_meals(today_slots, all_slots, recipes, users_by_id, dishes) do
    today_slots
    |> Enum.reject(&(&1.source == :skip))
    |> Enum.sort_by(&{Week.meal_index(&1.slot_type), &1.user_id})
    |> Enum.map(fn slot ->
      recipe_ids = eaten_recipe_ids(slot, all_slots, dishes)
      slot_recipes = Enum.map(recipe_ids, &Map.get(recipes, &1)) |> Enum.reject(&is_nil/1)

      %{
        slot: slot,
        recipe: List.first(slot_recipes),
        recipes: slot_recipes,
        eater: user_name(slot.user_id, users_by_id),
        cook: user_name(slot.cook_user_id, users_by_id)
      }
    end)
  end

  # Empty planned meal types for the signed-in user's own day. When they have a
  # profile, only meals they normally eat are offered; without one, the three
  # core meals are the sane default.
  defp missing_meals(_slots, today_slots, user, today) do
    meals =
      case Planning.get_profile_by_user(user) do
        nil -> [:breakfast, :lunch, :dinner]
        profile -> Enum.filter(Week.slot_types(), &Planning.available?(profile, today, &1))
      end

    present =
      today_slots
      |> Enum.filter(&(&1.user_id == user.id and &1.source != :skip))
      |> Enum.map(& &1.slot_type)

    Enum.reject(meals, &(&1 in present))
  end

  defp shopping_counts do
    items = ShoppingList.list_items()
    %{to_buy: Enum.count(items, &(not &1.checked)), bought: Enum.count(items, & &1.checked)}
  end

  @doc "Deterministic weekly rotation of ready-to-add recipes."
  def discover_weekly(%Accounts.User{} = user, opts \\ []) do
    week_start = Keyword.get(opts, :week_start, Week.start(Date.utc_today()))

    slots =
      Keyword.get_lazy(opts, :slots, fn ->
        case WeekPlans.get_week_plan_by_week_start(week_start) do
          nil -> []
          plan -> WeekPlans.list_slots(plan)
        end
      end)

    dishes = Keyword.get(opts, :dishes, %{})
    discover_weekly(user, slots, dishes, week_start)
  end

  defp discover_weekly(user, slots, dishes, week_start) do
    slot_ids = slots |> Enum.flat_map(&eaten_recipe_ids(&1, slots, dishes))
    dish_ids = Enum.flat_map(dishes, fn {_id, rows} -> Enum.map(rows, & &1.recipe_id) end)
    planned_ids = MapSet.new(slot_ids ++ dish_ids)

    cutoff = Date.add(week_start, -7)

    candidates =
      Recipes.list_recipes()
      |> Enum.filter(fn recipe ->
        not MapSet.member?(planned_ids, recipe.id) and
          (is_nil(recipe.last_cooked_on) or Date.compare(recipe.last_cooked_on, cutoff) == :lt) and
          (recipe.meal_dinner || recipe.role in [:entree, :side])
      end)

    start_index = :erlang.phash2({user.id, Date.to_iso8601(week_start)})

    candidates =
      if candidates == [] do
        []
      else
        offset = rem(start_index, length(candidates))
        Enum.drop(candidates, offset) ++ Enum.take(candidates, offset)
      end

    Enum.take(candidates, 3)
  end

  defp featured_recipes(slots, dishes) do
    planned_ids =
      slots
      |> Enum.flat_map(&eaten_recipe_ids(&1, slots, dishes))
      |> MapSet.new()

    public = Recipes.list_public_recipes()

    chosen =
      public
      |> Enum.reject(&MapSet.member?(planned_ids, &1.id))
      |> with_images()
      |> take(4)

    cond do
      chosen != [] -> chosen
      (fallback = public |> with_images() |> take(4)) != [] -> fallback
      true -> Recipes.list_recipes() |> with_images() |> take(4)
    end
  end

  defp with_images(recipes), do: Enum.filter(recipes, &present?(&1.image_url))

  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(_value), do: false

  defp nutrition(user, slots, recipes, today, week_start, dishes) do
    if user.show_nutrition do
      case Planning.get_profile_by_user(user) do
        nil -> %{state: :no_profile}
        profile -> profile_nutrition(profile, slots, recipes, today, week_start, dishes)
      end
    end
  end

  defp profile_nutrition(profile, slots, recipes, today, week_start, dishes) do
    case PlanningApi.macro_targets(profile) do
      {:ok, target} ->
        macros = recipe_macros(recipes)
        user_id = profile.user_id

        %{
          state: :ok,
          target: target,
          daily: day_intake(user_id, today, slots, macros, profile, dishes),
          weekly: week_intake(user_id, week_start, slots, macros, profile, target, dishes)
        }

      :disabled ->
        %{state: :goals_off}

      :incomplete ->
        %{state: :goals_incomplete}
    end
  end

  # One ingredient read per recipe, reused by the daily and weekly totals.
  defp recipe_macros(recipes) do
    Map.new(recipes, fn {id, recipe} ->
      {id, Macros.for_recipe(recipe, Recipes.core_ingredients(recipe))}
    end)
  end

  defp week_intake(user_id, week_start, slots, macros, profile, target, dishes) do
    total =
      Week.dates(week_start)
      |> Enum.reduce(Macros.zero(), fn date, acc ->
        intake = day_intake(user_id, date, slots, macros, profile, dishes)
        Macros.add(acc, intake.total)
      end)

    %{target: multiply(target, 7), total: total}
  end

  defp day_intake(user_id, date, slots, macros, profile, dishes) do
    day_slots = Enum.filter(slots, &(&1.user_id == user_id and &1.date == date))

    {planned, consumed} =
      Enum.reduce(day_slots, {Macros.zero(), MapSet.new()}, fn slot, {acc, eaten} ->
        recipe_ids = eaten_recipe_ids(slot, slots, dishes)

        if recipe_ids == [] do
          {acc, eaten}
        else
          {add_recipe_macros(acc, recipe_ids, macros), MapSet.put(eaten, slot.slot_type)}
        end
      end)

    assumed = AssumedIntake.for_day(consumed, PlanningApi.fallback_meals(profile))

    %{
      planned: planned,
      assumed: assumed.macros,
      assumed_types: assumed.assumed,
      total: Macros.add(planned, assumed.macros)
    }
  end

  defp add_recipe_macros(acc, recipe_ids, macros) do
    Enum.reduce(recipe_ids, acc, fn recipe_id, acc ->
      Macros.add(acc, Map.get(macros, recipe_id, Macros.zero()))
    end)
  end

  defp eaten_recipe_ids(%{source: :planned} = slot, _slots, dishes) do
    rows = Map.get(dishes || %{}, slot.id, [])

    ids =
      rows
      |> Enum.map(& &1.recipe_id)
      |> Enum.reject(&is_nil/1)

    cond do
      ids != [] -> ids
      not is_nil(slot.recipe_id) -> [slot.recipe_id]
      true -> []
    end
  end

  defp eaten_recipe_ids(%{source: :skip}, _slots, _dishes), do: []

  defp eaten_recipe_ids(%{source: :leftover, leftover_of_slot_id: id}, slots, dishes)
       when not is_nil(id) do
    case Enum.find(slots, &(&1.id == id)) do
      nil -> []
      producer -> eaten_recipe_ids(%{producer | source: :planned}, slots, dishes)
    end
  end

  defp eaten_recipe_ids(_slot, _slots, _dishes), do: []

  defp multiply(target, factor) do
    target
    |> Map.drop([:strictness])
    |> Map.new(fn {key, value} ->
      if match?(%Decimal{}, value),
        do: {key, Decimal.mult(value, Decimal.new(factor))},
        else: {key, value}
    end)
  end

  defp user_name(nil, _users_by_id), do: nil

  defp user_name(user_id, users_by_id) do
    case Map.get(users_by_id, user_id) do
      nil -> nil
      user -> user.display_name
    end
  end

  defp take(list, count), do: Enum.take(list, count)
end

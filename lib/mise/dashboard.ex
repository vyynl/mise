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
    week_start = Week.monday(today)
    users = Keyword.get_lazy(opts, :users, fn -> Accounts.list_users() end)
    users_by_id = Map.new(users, &{&1.id, &1})

    plan =
      Keyword.get_lazy(opts, :week_plan, fn ->
        WeekPlans.get_week_plan_by_week_start(week_start)
      end)

    slots = if plan, do: WeekPlans.list_slots(plan), else: []

    recipes = Recipes.list_recipes_by_ids(Enum.map(slots, & &1.recipe_id))
    today_slots = Enum.filter(slots, &(&1.date == today))

    %{
      today: today,
      week_start: week_start,
      week_plan: plan,
      approved?: WeekPlans.approved?(plan),
      today_slots: today_slots,
      today_meals: today_meals(today_slots, slots, recipes, users_by_id),
      missing_meals: missing_meals(slots, today_slots, user, today),
      shopping: shopping_counts(),
      featured: featured_recipes(slots),
      users_by_id: users_by_id,
      nutrition: nutrition(user, slots, recipes, today, week_start)
    }
  end

  defp today_meals(today_slots, all_slots, recipes, users_by_id) do
    today_slots
    |> Enum.reject(&(&1.source == :skip))
    |> Enum.sort_by(&{Week.meal_index(&1.slot_type), &1.user_id})
    |> Enum.map(fn slot ->
      %{
        slot: slot,
        recipe: Map.get(recipes, eaten_recipe(slot, all_slots)),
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

  defp featured_recipes(slots) do
    planned_ids =
      slots
      |> Enum.map(&eaten_recipe(&1, slots))
      |> Enum.reject(&is_nil/1)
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

  defp nutrition(user, slots, recipes, today, week_start) do
    if user.show_nutrition do
      case Planning.get_profile_by_user(user) do
        nil -> %{state: :no_profile}
        profile -> profile_nutrition(profile, slots, recipes, today, week_start)
      end
    end
  end

  defp profile_nutrition(profile, slots, recipes, today, week_start) do
    case PlanningApi.macro_targets(profile) do
      {:ok, target} ->
        macros = recipe_macros(recipes)
        user_id = profile.user_id

        %{
          state: :ok,
          target: target,
          daily: day_intake(user_id, today, slots, macros, profile),
          weekly: week_intake(user_id, week_start, slots, macros, profile, target)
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

  defp week_intake(user_id, week_start, slots, macros, profile, target) do
    total =
      Week.dates(week_start)
      |> Enum.reduce(%{kcal: 0.0, protein_g: 0.0, carbs_g: 0.0, fat_g: 0.0}, fn date, acc ->
        intake = day_intake(user_id, date, slots, macros, profile)
        add_macros(acc, intake.total)
      end)

    %{target: multiply(target, 7), total: total}
  end

  defp day_intake(user_id, date, slots, macros, profile) do
    day_slots = Enum.filter(slots, &(&1.user_id == user_id and &1.date == date))

    {planned, consumed} =
      Enum.reduce(day_slots, {Macros.zero(), MapSet.new()}, fn slot, {acc, eaten} ->
        case eaten_recipe(slot, slots) do
          nil ->
            {acc, eaten}

          recipe_id ->
            {add_macros(acc, Map.get(macros, recipe_id, Macros.zero())),
             MapSet.put(eaten, slot.slot_type)}
        end
      end)

    assumed = AssumedIntake.for_day(consumed, PlanningApi.fallback_meals(profile))

    %{
      planned: planned,
      assumed: assumed.macros,
      assumed_types: assumed.assumed,
      total: add_macros(planned, assumed.macros)
    }
  end

  defp eaten_recipe(%{source: :planned, recipe_id: id}, _slots) when not is_nil(id), do: id
  defp eaten_recipe(%{source: :skip}, _slots), do: nil

  defp eaten_recipe(%{source: :leftover, leftover_of_slot_id: id}, slots) when not is_nil(id) do
    case Enum.find(slots, &(&1.id == id)) do
      nil -> nil
      producer -> producer.recipe_id
    end
  end

  defp eaten_recipe(_slot, _slots), do: nil

  defp multiply(target, factor) do
    Map.new([:kcal, :protein_g, :carbs_g, :fat_g], fn key ->
      {key, Decimal.mult(Map.fetch!(target, key), Decimal.new(factor))}
    end)
  end

  defp add_macros(left, right) do
    %{
      kcal: left.kcal + right.kcal,
      protein_g: left.protein_g + right.protein_g,
      carbs_g: left.carbs_g + right.carbs_g,
      fat_g: left.fat_g + right.fat_g
    }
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

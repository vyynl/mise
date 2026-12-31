defmodule Mise.Planner.Waste do
  @moduledoc """
  The perishable-waste and batch-surplus audit.

  This module is the single source of truth for the planner's primary
  objective. It reads **slots**, not a solver-specific structure, so the solver,
  the waste panel and the approval gate all see the same numbers
  (`mise-spec.md` §5, "Waste audit").

  ## Perishable partials

  For every planned slot with a recipe, each core ingredient line contributes
  `grams * batch_size` to that ingredient's requirement. Perishable ingredients
  are purchased in whole `default_grams_per_unit` units:

      units      = ceil(required_g / grams_per_unit)
      purchased  = units * grams_per_unit
      waste      = purchased - required_g

  A positive waste is a `:perishable_partial` entry: the plan uses a fraction of
  a purchase unit. This is the "half onion" failure. Non-perishables are ignored
  because they keep, and an ingredient with `waste_tracked: false` is ignored
  because the household treats it as a pantry staple (garlic, for example).

  A perishable line whose grams or purchase unit is unknown becomes an
  `:unknown_quantity` warning. It never guesses a weight and does not block
  approval by itself; the UI shows "weight unknown".

  ## Batch surplus

  Slot portions are whole numbers. A producing slot cooks
  `batch_size * servings` portions and feeds:

    * its own eater (one portion), and
    * every `leftover` slot that points at it (one portion each).

  `surplus = batch_size * servings - eaters`. Positive surplus is a
  `:batch_surplus` entry until a leftover consumer claims it; negative surplus is
  `:overbooked_leftovers`. Both block approval.

  Entry fingerprints include the amount, so an acknowledgement only resolves the
  exact plan it was given for. Editing the plan reopens the panel.
  """

  alias Mise.Nutrition
  alias Mise.Recipes.Measurement

  defmodule Entry do
    @moduledoc """
    One waste-panel row.

    `:perishable_partial`, `:batch_surplus` and `:overbooked_leftovers` block
    approval until acknowledged or fixed. `:unknown_quantity` is informational.
    """

    @type kind ::
            :perishable_partial | :batch_surplus | :overbooked_leftovers | :unknown_quantity

    @type t :: %__MODULE__{
            kind: kind(),
            fingerprint: String.t(),
            blocking?: boolean(),
            message: String.t(),
            ingredient_id: integer() | nil,
            ingredient_name: String.t() | nil,
            dimension: :mass | :count | :volume | nil,
            required_g: Decimal.t() | nil,
            purchased_g: Decimal.t() | nil,
            waste_g: Decimal.t() | nil,
            required_count: Decimal.t() | nil,
            purchased_count: Decimal.t() | nil,
            waste_count: Decimal.t() | nil,
            unit: String.t() | nil,
            units: integer() | nil,
            producer_slot_id: integer() | nil,
            prep_session_ref: integer() | String.t() | nil,
            batch_size: integer() | nil,
            servings: integer() | nil,
            eaters: integer() | nil,
            surplus: integer() | nil,
            acknowledged?: boolean(),
            acknowledgement_reason: String.t() | nil,
            acknowledged_by: integer() | nil
          }

    defstruct [
      :kind,
      :fingerprint,
      :message,
      :ingredient_id,
      :ingredient_name,
      :dimension,
      :required_g,
      :purchased_g,
      :waste_g,
      :required_count,
      :purchased_count,
      :waste_count,
      :unit,
      :units,
      :producer_slot_id,
      :prep_session_ref,
      :batch_size,
      :servings,
      :eaters,
      :surplus,
      :acknowledgement_reason,
      :acknowledged_by,
      blocking?: true,
      acknowledged?: false
    ]
  end

  @type audit :: %{
          entries: [Entry.t()],
          blocking: [Entry.t()],
          warnings: [Entry.t()],
          waste_g: non_neg_integer(),
          count_waste: Decimal.t(),
          surplus_portions: non_neg_integer()
        }

  @doc """
  Audits `slots` against recipe and ingredient data.

  Options:

    * `:recipes`: `%{recipe_id => %Mise.Recipes.Recipe{}}`
    * `:ingredients`: `%{recipe_id => [%Mise.Recipes.RecipeIngredient{}]}` with
      the catalog `:ingredient` preloaded.
    * `:prep_sessions`: batch-prep producers. Consumers are slots whose
      `prep_session_id`/`prep_session_ref` matches the producer.
  """
  @spec audit([struct() | map()], Keyword.t()) :: audit()
  def audit(slots, opts \\ []) do
    recipes = Keyword.get(opts, :recipes, %{})
    ingredients = Keyword.get(opts, :ingredients, %{})
    prep_sessions = Keyword.get(opts, :prep_sessions, [])
    dishes = Keyword.get(opts, :dishes, %{})

    producers = producers(slots)
    leftovers = leftovers_by_producer(slots)
    prep_consumers = prep_consumers_by_key(slots)

    surplus_entries =
      Enum.flat_map(producers, &surplus_entries(&1, leftovers, recipes, dishes)) ++
        Enum.flat_map(prep_sessions, &prep_surplus_entries(&1, prep_consumers, recipes))

    ingredient_entries = perishable_entries(producers ++ prep_sessions, ingredients, dishes)

    entries = surplus_entries ++ ingredient_entries
    blocking = Enum.filter(entries, & &1.blocking?)
    warnings = Enum.reject(entries, & &1.blocking?)

    %{
      entries: entries,
      blocking: blocking,
      warnings: warnings,
      waste_g: waste_total(entries),
      count_waste: count_waste_total(entries),
      surplus_portions: surplus_total(entries)
    }
  end

  @doc "Total perishable waste in whole grams (rounded up, never negative)."
  def waste_total(entries) do
    entries
    |> Enum.filter(&(&1.kind == :perishable_partial and &1.dimension != :count))
    |> Enum.reduce(Decimal.new(0), fn entry, acc ->
      Decimal.add(acc, entry.waste_g || Decimal.new(0))
    end)
    |> Decimal.round(0, :up)
    |> Decimal.to_integer()
  end

  @doc "Total count-unit waste (half an onion, a quarter head of cabbage)."
  def count_waste_total(entries) do
    entries
    |> Enum.filter(&(&1.kind == :perishable_partial and &1.dimension == :count))
    |> Enum.reduce(Decimal.new(0), fn entry, acc ->
      Decimal.add(acc, entry.waste_count || Decimal.new(0))
    end)
  end

  @doc "Total unclaimed surplus portions across producing slots."
  def surplus_total(entries) do
    entries
    |> Enum.filter(&(&1.kind == :batch_surplus))
    |> Enum.reduce(0, fn entry, acc -> acc + max(entry.surplus || 0, 0) end)
  end

  @doc "Entries that block approval."
  def blocking(entries), do: Enum.filter(entries, & &1.blocking?)

  @doc """
  Zero-padded sort key so two audits compare deterministically.

  Waste comes first, then surplus, then the number of blocking rows. Callers add
  their own tie-breakers (overlap, variety, time).
  """
  def objective(%{waste_g: waste_g, surplus_portions: surplus} = audit) do
    {waste_g, surplus, audit[:count_waste] || Decimal.new(0), 0}
  end

  defp producers(slots) do
    Enum.filter(slots, fn slot ->
      slot.source == :planned and not is_nil(slot.recipe_id)
    end)
  end

  defp leftovers_by_producer(slots) do
    slots
    |> Enum.filter(&(&1.source == :leftover and not is_nil(&1.leftover_of_slot_id)))
    |> Enum.group_by(& &1.leftover_of_slot_id)
  end

  defp surplus_entries(slot, leftovers, recipes, dishes) do
    eaters = 1 + length(Map.get(leftovers, slot.id, []))
    slot_dishes = cooked_dishes(slot, dishes)
    multi? = length(slot_dishes) > 1

    Enum.flat_map(slot_dishes, fn dish ->
      recipe = Map.get(recipes, dish.recipe_id)
      servings = if recipe, do: recipe.servings || 1, else: 1
      batch_size = dish.batch_size || 1
      surplus = batch_size * servings - eaters
      capacity = batch_size * servings

      dish_suffix =
        if multi? or dish.recipe_id != slot.recipe_id, do: ":#{dish.recipe_id}", else: ""

      cond do
        surplus > 0 ->
          [
            %Entry{
              kind: :batch_surplus,
              fingerprint: "batch:#{slot.id}#{dish_suffix}:#{surplus}",
              blocking?: true,
              producer_slot_id: slot.id,
              batch_size: batch_size,
              servings: servings,
              eaters: eaters,
              surplus: surplus,
              message:
                "the batch cooks #{capacity} portions but only #{eaters} are eaten; " <>
                  "#{surplus} would be wasted"
            }
          ]

        surplus < 0 ->
          [
            %Entry{
              kind: :overbooked_leftovers,
              fingerprint: "overbooked:#{slot.id}#{dish_suffix}:#{eaters}",
              blocking?: true,
              producer_slot_id: slot.id,
              batch_size: batch_size,
              servings: servings,
              eaters: eaters,
              surplus: surplus,
              message: "#{eaters} portions are claimed but the batch only cooks #{capacity}"
            }
          ]

        true ->
          []
      end
    end)
  end

  defp cooked_dishes(slot, dishes) do
    rows = Map.get(dishes || %{}, slot.id, [])

    if rows == [] do
      if is_nil(slot.recipe_id) do
        []
      else
        [%{recipe_id: slot.recipe_id, batch_size: slot.batch_size || 1, source: :cooked}]
      end
    else
      rows
      |> Enum.filter(&(&1.source == :cooked and not is_nil(&1.recipe_id)))
      |> Enum.map(fn dish ->
        %{recipe_id: dish.recipe_id, batch_size: dish.batch_size || 1, source: :cooked}
      end)
    end
  end

  defp prep_surplus_entries(prep, prep_consumers, recipes) do
    recipe = Map.get(recipes, Map.get(prep, :recipe_id))
    servings = if recipe, do: recipe.servings || 1, else: 1
    batch_size = Map.get(prep, :batch_size) || 1
    key = prep_key(prep)
    eaters = length(Map.get(prep_consumers, key, []))
    surplus = batch_size * servings - eaters
    capacity = batch_size * servings

    cond do
      is_nil(recipe) ->
        []

      surplus > 0 ->
        [
          %Entry{
            kind: :batch_surplus,
            fingerprint: "prep:#{key}:#{surplus}",
            blocking?: true,
            prep_session_ref: key,
            batch_size: batch_size,
            servings: servings,
            eaters: eaters,
            surplus: surplus,
            message:
              "the prep session cooks #{capacity} portions but only #{eaters} are eaten; " <>
                "#{surplus} would be wasted"
          }
        ]

      surplus < 0 ->
        [
          %Entry{
            kind: :overbooked_leftovers,
            fingerprint: "prep:#{key}:#{eaters}",
            blocking?: true,
            prep_session_ref: key,
            batch_size: batch_size,
            servings: servings,
            eaters: eaters,
            surplus: surplus,
            message: "#{eaters} portions are claimed but the prep session cooks #{capacity}"
          }
        ]

      true ->
        []
    end
  end

  defp prep_consumers_by_key(slots) do
    slots
    |> Enum.filter(&(&1.source == :leftover))
    |> Enum.group_by(fn slot -> slot.prep_session_id || Map.get(slot, :prep_session_ref) end)
    |> Map.delete(nil)
  end

  defp prep_key(prep) do
    Map.get(prep, :id) || Map.get(prep, :ref) || Map.get(prep, "id") || Map.get(prep, "ref")
  end

  defp perishable_entries(producers, ingredients, dishes) do
    {requirements, unknown} =
      Enum.reduce(producers, {%{}, %{}}, fn slot, {requirements, unknown} ->
        lines_with_batch = slot_lines_with_batch(slot, ingredients, dishes)

        Enum.reduce(lines_with_batch, {requirements, unknown}, fn {line, batch_size},
                                                                  {reqs, unknown} ->
          add_line(line, batch_size, reqs, unknown)
        end)
      end)

    partials =
      requirements
      |> Enum.map(fn {_key, requirement} -> purchase_partial(requirement) end)
      |> Enum.reject(&is_nil/1)

    partials ++ Map.values(unknown)
  end

  defp slot_lines_with_batch(slot, ingredients, dishes) do
    if Map.has_key?(slot, :slot_type) do
      slot
      |> cooked_dishes(dishes)
      |> Enum.flat_map(&dish_lines(&1, ingredients))
    else
      Map.get(ingredients, Map.get(slot, :recipe_id), [])
      |> Enum.map(&{&1, Map.get(slot, :batch_size) || 1})
    end
  end

  defp dish_lines(dish, ingredients) do
    Map.get(ingredients, dish.recipe_id, [])
    |> Enum.map(&{&1, dish.batch_size || 1})
  end

  defp add_line(%{ingredient: nil} = line, _batch_size, reqs, unknown) do
    raw = Map.get(line, :raw_text) || "ingredient"
    display = safe_name(raw)
    key = {:raw, raw}

    entry = %Entry{
      kind: :unknown_quantity,
      fingerprint: "unknown:raw:#{hash(raw)}",
      blocking?: false,
      ingredient_name: display,
      message: "#{display} has no catalog ingredient; weight unknown"
    }

    {reqs, Map.put_new(unknown, key, entry)}
  end

  defp add_line(%{ingredient: ingredient} = line, batch_size, reqs, unknown) do
    if not ingredient.is_perishable or not ingredient.waste_tracked do
      {reqs, unknown}
    else
      dispatch_line(line, ingredient, batch_size, reqs, unknown)
    end
  end

  defp dispatch_line(line, ingredient, batch_size, reqs, unknown) do
    cond do
      Map.get(line, :amount_dimension) == :count and not is_nil(Map.get(line, :quantity)) ->
        add_count_line(line, ingredient, batch_size, reqs, unknown)

      is_nil(line.grams) ->
        {reqs, put_unknown(unknown, ingredient, "has no gram amount")}

      is_nil(ingredient.default_grams_per_unit) or is_nil(ingredient.default_unit) ->
        {reqs, put_unknown(unknown, ingredient, "has no purchase unit")}

      Decimal.compare(line.grams, Decimal.new(0)) != :gt ->
        {reqs, unknown}

      true ->
        add_mass_line(line, ingredient, batch_size, reqs, unknown)
    end
  end

  defp add_mass_line(line, ingredient, batch_size, reqs, unknown) do
    required = Decimal.mult(line.grams, Decimal.new(batch_size))
    key = {:mass, ingredient.id}

    updated =
      Map.update(
        reqs,
        key,
        %{
          ingredient: ingredient,
          dimension: :mass,
          unit: ingredient.default_unit,
          required_g: required
        },
        fn existing ->
          %{existing | required_g: Decimal.add(existing.required_g, required)}
        end
      )

    {updated, unknown}
  end

  defp add_count_line(line, ingredient, batch_size, reqs, unknown) do
    unit = Map.get(line, :unit) || ingredient.default_unit
    per_unit = count_per_purchase_unit(ingredient, unit)

    cond do
      is_nil(per_unit) ->
        {reqs, put_unknown(unknown, ingredient, "has no count purchase unit")}

      Decimal.compare(per_unit, Decimal.new(0)) != :gt ->
        {reqs, put_unknown(unknown, ingredient, "has an invalid count purchase unit")}

      true ->
        required = Decimal.mult(line.quantity, Decimal.new(batch_size))
        key = {:count, ingredient.id, unit}

        updated =
          Map.update(
            reqs,
            key,
            %{
              ingredient: ingredient,
              dimension: :count,
              unit: unit,
              required_count: required,
              count_per_purchase_unit: per_unit
            },
            fn existing ->
              %{
                existing
                | required_count: Decimal.add(existing.required_count, required)
              }
            end
          )

        {updated, unknown}
    end
  end

  defp count_per_purchase_unit(ingredient, unit) do
    cond do
      not is_nil(ingredient.count_per_purchase_unit) and
          Decimal.compare(ingredient.count_per_purchase_unit, Decimal.new(0)) == :gt ->
        ingredient.count_per_purchase_unit

      ingredient.default_unit == unit and Measurement.dimension(unit) == :count ->
        Decimal.new(1)

      true ->
        nil
    end
  end

  defp put_unknown(unknown, ingredient, reason) do
    name = safe_name(ingredient.canonical_name)

    Map.put_new(unknown, ingredient.id, %Entry{
      kind: :unknown_quantity,
      fingerprint: "unknown:#{ingredient.id}",
      blocking?: false,
      ingredient_id: ingredient.id,
      ingredient_name: name,
      message: "#{name} #{reason}; weight unknown"
    })
  end

  defp purchase_partial(%{dimension: :count} = requirement) do
    count_partial(requirement)
  end

  defp purchase_partial(%{ingredient: ingredient, required_g: required}) do
    per_unit = ingredient.default_grams_per_unit
    ratio = Decimal.div(required, per_unit)
    units = ratio |> Decimal.round(0, :up) |> Decimal.to_integer()
    purchased = Decimal.mult(per_unit, Decimal.new(units))
    waste = Decimal.sub(purchased, required)

    if Decimal.compare(waste, Decimal.new(0)) == :gt do
      name = safe_name(ingredient.canonical_name)

      %Entry{
        kind: :perishable_partial,
        fingerprint: "ingredient:#{ingredient.id}:#{grams(waste)}",
        blocking?: true,
        ingredient_id: ingredient.id,
        ingredient_name: name,
        dimension: :mass,
        required_g: required,
        purchased_g: purchased,
        waste_g: waste,
        unit: ingredient.default_unit,
        units: units,
        message:
          "#{name}: needs #{format_g(required)} g, " <>
            "buys #{units} #{ingredient.default_unit}(s) = #{format_g(purchased)} g, " <>
            "#{format_g(waste)} g wasted"
      }
    end
  end

  defp count_partial(requirement) do
    %{
      ingredient: ingredient,
      required_count: required,
      unit: unit,
      count_per_purchase_unit: per_unit
    } =
      requirement

    ratio = Decimal.div(required, per_unit)
    units = ratio |> Decimal.round(0, :up) |> Decimal.to_integer()
    purchased = Decimal.mult(per_unit, Decimal.new(units))
    waste = Decimal.sub(purchased, required)

    if Decimal.compare(waste, Decimal.new(0)) == :gt do
      name = safe_name(ingredient.canonical_name)

      %Entry{
        kind: :perishable_partial,
        fingerprint: "ingredient:#{ingredient.id}:#{unit}:#{format_count(waste)}",
        blocking?: true,
        ingredient_id: ingredient.id,
        ingredient_name: name,
        dimension: :count,
        required_count: required,
        purchased_count: purchased,
        waste_count: waste,
        unit: unit,
        units: units,
        message:
          "#{name}: needs #{format_count(required)} #{unit}, " <>
            "buys #{format_count(purchased)} #{unit}, " <>
            "#{format_count(waste)} #{unit} wasted"
      }
    end
  end

  defp grams(decimal) do
    decimal |> Decimal.round(0, :up) |> Decimal.to_integer()
  end

  # Ingredient names and raw lines can be user- or import-supplied. Waste rows
  # are rendered in the panel, so neutralise them here with the same fail-closed
  # rule the narrative uses for recipe titles.
  defp safe_name(name) when is_binary(name) do
    case Nutrition.filter(name, show_nutrition: false) do
      {:ok, filtered} -> filtered
      {:blocked, _reason} -> "ingredient"
    end
  end

  defp safe_name(_name), do: "ingredient"

  defp hash(value) do
    :crypto.hash(:sha256, value)
    |> Base.encode16(case: :lower)
    |> binary_part(0, 12)
  end

  defp format_g(decimal) do
    decimal
    |> Decimal.round(1)
    |> Decimal.normalize()
    |> Decimal.to_string(:normal)
  end

  defp format_count(decimal) do
    decimal
    |> Decimal.round(2)
    |> Decimal.normalize()
    |> Decimal.to_string(:normal)
  end
end

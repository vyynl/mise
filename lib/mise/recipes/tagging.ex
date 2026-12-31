defmodule Mise.Recipes.Tagging do
  @moduledoc """
  Deterministic recipe tags used by imports, chat discovery and the fallback
  tagging path when no model key is configured.

  Manual edits are tracked by `Recipe.manual_tags`; callers apply these tags
  through `Mise.Recipes.apply_auto_tags/3`, which never overwrites a locked tag.
  """

  alias Mise.Recipes.Recipe

  @cuisine_keywords %{
    "italian" => ["pasta", "risotto", "pesto", "parmesan", "parmigiano", "marinara", "lasagna"],
    "mexican" => ["taco", "salsa", "enchilada", "chipotle", "carnitas", "tortilla", "guacamole"],
    "thai" => ["thai", "coconut curry", "green curry", "red curry", "fish sauce", "pad thai"],
    "indian" => ["curry", "masala", "tikka", "garam masala", "paneer", "dal", "chana"],
    "japanese" => ["miso", "teriyaki", "tonkatsu", "sushi", "ramen", "katsu", "panko"],
    "chinese" => ["stir-fry", "stir fry", "soy sauce", "fried rice", "dumpling", "kung pao"],
    "mediterranean" => ["mediterranean", "hummus", "feta", "tahini", "falafel", "greek"],
    "middle eastern" => ["shawarma", "kofta", "za'atar", "zaatar", "sumac", "pita", "falafel"],
    "american" => ["bbq", "barbecue", "burger", "mac and cheese", "chili", "pancake"],
    "french" => ["french", "ratatouille", "quiche", "croissant", "béchamel", "bechamel"],
    "greek" => ["greek", "feta", "tzatziki", "souvlaki"],
    "korean" => ["kimchi", "gochujang", "bibimbap", "bulgogi"],
    "vietnamese" => ["pho", "banh mi", "fish sauce", "vietnamese"],
    "spanish" => ["paella", "tapas", "chorizo", "spanish"]
  }

  @protein_keywords [
    {"chicken", ["chicken"]},
    {"beef", ["beef", "steak", "brisket", "ground beef"]},
    {"pork", ["pork", "bacon", "ham", "prosciutto", "sausage"]},
    {"lamb", ["lamb", "mutton"]},
    {"turkey", ["turkey"]},
    {"fish", ["salmon", "cod", "tuna", "tilapia", "halibut", "trout", "fish", "sardine"]},
    {"seafood", ["shrimp", "prawn", "crab", "lobster", "mussel", "clam", "scallop", "squid"]},
    {"tofu", ["tofu", "tempeh", "seitan"]},
    {"legumes",
     ["chickpea", "chick pea", "lentil", "bean", "black bean", "kidney bean", "hummus"]},
    {"eggs", ["egg", "eggs"]}
  ]

  @advanced_techniques ~w(braise proof temper emulsify caramelize poach deep-fry deep\ fry
                          confit debone truss ferment laminate)

  @vegetable_words ~w(onion onion\ powder garlic carrot celery broccoli cauliflower cabbage
                      spinach kale lettuce tomato tomato\ paste pepper bell\ pepper zucchini
                      cucumber eggplant mushroom potato sweet\ potato pea peas green\ bean
                      beans corn leek scallion shallot asparagus brussels\ sprout beet radish
                      squash pumpkin artichoke okra bok\ choy ginger chilli chili jalapeno)

  def vegetable_words, do: @vegetable_words

  @doc """
  Infers deterministic tags from recipe attributes or a `Recipe` struct.
  Missing values are left out so callers can merge only what is known.
  """
  def infer(recipe_or_attrs) do
    text = searchable_text(recipe_or_attrs)
    role = fetch(recipe_or_attrs, :role) || :entree
    role = normalize_role(role)
    cuisine = blank(fetch(recipe_or_attrs, :cuisine)) || infer_cuisine(text)
    protein = infer_protein(text)
    skill = infer_skill(recipe_or_attrs, text)
    meal = meal_tags(role)

    %{}
    |> maybe_put(:cuisine, cuisine)
    |> maybe_put(:main_protein, protein)
    |> maybe_put(:skill_level, skill)
    |> Map.merge(meal)
  end

  def infer_cuisine(text) when is_binary(text) do
    down = String.downcase(text)

    Enum.find_value(@cuisine_keywords, fn {cuisine, words} ->
      if Enum.any?(words, &String.contains?(down, &1)), do: title_case(cuisine)
    end)
  end

  def infer_cuisine(_text), do: nil

  def infer_protein(text) when is_binary(text) do
    down = String.downcase(text)

    Enum.find_value(@protein_keywords, fn {protein, words} ->
      if Enum.any?(words, &String.contains?(down, &1)), do: protein
    end) || "vegetarian"
  end

  def infer_protein(_text), do: nil

  def infer_skill(recipe_or_attrs, text) do
    active = recipe_active_minutes(recipe_or_attrs)
    elapsed = recipe_elapsed_minutes(recipe_or_attrs)
    base = skill_base(elapsed, instruction_step_count(recipe_or_attrs), active)
    base = maybe_advance_skill(base, text)
    min(max(base, 1), 5)
  end

  defp recipe_active_minutes(recipe_or_attrs) do
    integer_or_nil(fetch(recipe_or_attrs, :active_minutes)) ||
      integer_or_nil(fetch(recipe_or_attrs, :prep_minutes)) ||
      integer_or_nil(fetch(recipe_or_attrs, :cook_minutes)) || 0
  end

  defp recipe_elapsed_minutes(recipe_or_attrs) do
    integer(fetch(recipe_or_attrs, :prep_minutes)) +
      integer(fetch(recipe_or_attrs, :cook_minutes))
  end

  defp maybe_advance_skill(base, text) do
    if advanced_technique?(text) and base < 5, do: base + 1, else: base
  end

  defp instruction_step_count(recipe_or_attrs) do
    Regex.scan(
      ~r/\n\s*(?:\d+[.)]|[-*•])\s+/u,
      to_string(fetch(recipe_or_attrs, :instructions) || "")
    )
    |> length()
  end

  defp advanced_technique?(text) do
    down = String.downcase(to_string(text))
    Enum.any?(@advanced_techniques, &String.contains?(down, &1))
  end

  defp skill_base(elapsed, steps, active) do
    cond do
      expert?(elapsed, steps) -> 5
      advanced?(elapsed, steps) -> 4
      moderate?(elapsed, steps, active) -> 3
      easy?(elapsed, steps, active) -> 2
      true -> 1
    end
  end

  defp expert?(elapsed, steps), do: elapsed >= 120 or steps >= 14
  defp advanced?(elapsed, steps), do: elapsed >= 75 or steps >= 10
  defp moderate?(elapsed, steps, active), do: elapsed >= 40 or steps >= 7 or active >= 30
  defp easy?(elapsed, steps, active), do: elapsed >= 20 or steps >= 4 or active >= 15

  def meal_tags(role) do
    Recipe.default_meal_tags(role)
    |> Map.put_new(:meal_breakfast, false)
    |> Map.put_new(:meal_lunch, false)
    |> Map.put_new(:meal_dinner, false)
    |> Map.put_new(:meal_snacks, false)
  end

  def meal_tag_defaults(role), do: Recipe.default_meal_tags(role)

  @doc "True when text mentions a vegetable ingredient."
  def vegetable_text?(text) when is_binary(text) do
    down = String.downcase(text)
    Enum.any?(@vegetable_words, &String.contains?(down, &1))
  end

  def vegetable_text?(_text), do: false

  defp searchable_text(recipe_or_attrs) do
    [
      fetch(recipe_or_attrs, :title),
      fetch(recipe_or_attrs, :cuisine),
      fetch(recipe_or_attrs, :notes),
      fetch(recipe_or_attrs, :instructions),
      raw_ingredient_text(recipe_or_attrs)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.map_join("\n", &to_string/1)
  end

  defp raw_ingredient_text(recipe_or_attrs) do
    case fetch(recipe_or_attrs, :raw_ingredients) do
      list when is_list(list) -> Enum.join(list, "\n")
      text when is_binary(text) -> text
      _ -> ""
    end
  end

  defp fetch(map, key) when is_map(map) do
    Map.get(map, key) || Map.get(map, Atom.to_string(key))
  end

  defp fetch(_map, _key), do: nil

  defp integer(nil), do: 0
  defp integer(value), do: integer_or_nil(value) || 0

  defp integer_or_nil(nil), do: nil
  defp integer_or_nil(value) when is_integer(value), do: value
  defp integer_or_nil(value) when is_float(value), do: round(value)

  defp integer_or_nil(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp integer_or_nil(_value), do: nil

  defp normalize_role(role) when is_atom(role), do: role

  defp normalize_role(role) when is_binary(role) do
    Enum.find(Recipe.roles(), :entree, &(Atom.to_string(&1) == role))
  end

  defp normalize_role(_), do: :entree

  defp blank(nil), do: nil

  defp blank(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank(_), do: nil

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp title_case(value) do
    value
    |> String.split(" ")
    |> Enum.map_join(" ", &String.capitalize/1)
  end
end

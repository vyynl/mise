defmodule Mise.Categories do
  @moduledoc """
  Category inference for ingredients created by recipe imports.

  Heuristics only: a human can always re-categorise an ingredient, and imported
  records are marked `:generic_pending_review` precisely so they get reviewed.
  """

  @produce ~w(
    onion garlic shallot tomato potato carrot cabbage lettuce spinach kale arugula
    celery cucumber zucchini courgette eggplant aubergine bell_pepper pepper chilli
    chili broccoli cauliflower mushroom asparagus green_bean pea corn avocado lemon
    lime orange apple banana berry strawberry blueberry raspberry ginger turmeric
    basil parsley cilantro coriander dill mint rosemary thyme oregano sage bay_leaf
    scallion spring_onion leek fennel radish beet turnip pumpkin squash
  )

  @meat ~w(chicken beef pork lamb turkey duck bacon sausage ham steak mince ground_meat fish salmon tuna cod shrimp prawn anchovy)

  @cold ~w(milk cream yogurt yoghurt butter cheese egg tofu tempeh sour_cream creme_fraiche)

  @freezer ~w(frozen ice_cream peas_berl)

  @spices ~w(
    salt pepper_black black_pepper white_pepper paprika cumin coriander_seed cinnamon
    nutmeg clove cardamom saffron turmeric_powder chilli_powder chili_powder cayenne
    curry_powder garam_masala oregano_dried thyme_dried bay leaves allspice
    fennel_seed mustard_seed star_anise sumac za_atar
  )

  @dry_goods ~w(rice basmati_jasmine pasta noodle flour sugar lentil bean chickpea quinoa couscous oat cereal stock broth oil vinegar soy_sauce)

  @baking ~w(baking_powder baking_soda yeast cornstarch corn_flour cocoa chocolate vanilla extract gelatin)

  @drinks ~w(water juice coffee tea wine beer soda)

  @snacks ~w(cracker chip biscuit cookie nut almond cashew peanut raisin)

  @health_beauty ~w(shampoo soap lotion toothpaste deodorant)

  @spice_words ~w(
    salt pepper pepper_black black_pepper white_pepper paprika cumin coriander
    coriander_seed cinnamon nutmeg clove cardamom saffron turmeric turmeric_powder
    chilli_powder chili_powder cayenne curry_powder garam_masala oregano oregano_dried
    thyme thyme_dried basil dill rosemary sage bay bay_leaf leaves allspice fennel_seed
    mustard_seed star_anise sumac za_atar zaatar chili_flakes chilli_flakes
  )

  @groups [
    {:spices, @spices},
    {:meat, @meat},
    {:cold, @cold},
    {:freezer, @freezer},
    {:produce, @produce},
    {:baking, @baking},
    {:dry_goods, @dry_goods},
    {:drinks, @drinks},
    {:snacks, @snacks},
    {:health_beauty, @health_beauty}
  ]

  def categories do
    [
      :produce,
      :meat,
      :cold,
      :freezer,
      :spices,
      :dry_goods,
      :baking,
      :drinks,
      :snacks,
      :health_beauty,
      :misc
    ]
  end

  @doc "Display label for a category. The stored enum value stays stable."
  def label(:spices), do: "herbs and spices"

  def label(category) when is_atom(category),
    do: category |> Atom.to_string() |> String.replace("_", " ")

  def label(category) when is_binary(category) do
    case category_atom(category) do
      nil -> String.replace(category, "_", " ")
      atom -> label(atom)
    end
  end

  def label(category), do: to_string(category) |> String.replace("_", " ")

  defp category_atom(category) do
    Enum.find(categories(), &(Atom.to_string(&1) == category))
  end

  @doc "True when a free-text ingredient name looks like a spice or herb."
  def spice?(name) when is_binary(name) do
    key = name |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "_")
    Enum.any?(@spice_words, &matches_word?(key, &1))
  end

  def spice?(_), do: false

  @doc "Best-effort category for a free-text ingredient name."
  def infer(name) when is_binary(name) do
    key = name |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "_")

    if spice_key?(key) do
      :spices
    else
      Enum.find_value(@groups, :misc, &group_match(&1, key))
    end
  end

  def infer(_), do: :misc

  defp spice_key?(key), do: Enum.any?(@spice_words, &matches_word?(key, &1))
  defp group_match({category, words}, key), do: if(matches?(key, words), do: category)

  @doc "Whether a category is assumed perishable when unknown."
  def perishable?(:produce), do: true
  def perishable?(:meat), do: true
  def perishable?(:cold), do: true
  def perishable?(:freezer), do: true
  def perishable?(_), do: false

  defp matches?(key, words) do
    Enum.any?(words, fn word -> matches_word?(key, word) end)
  end

  # Match whole words/phrases so short tokens such as "ham" do not classify
  # "shampoo"; allow the common English plural forms for ingredient names.
  defp matches_word?(key, word) do
    padded = "_" <> key <> "_"

    word_variants(word)
    |> Enum.any?(fn variant -> String.contains?(padded, "_" <> variant <> "_") end)
  end

  defp word_variants(word) do
    plural =
      if String.ends_with?(word, "y") do
        [String.trim_trailing(word, "y") <> "ies", word <> "s"]
      else
        [word <> "s", word <> "es"]
      end

    [word | plural]
  end
end

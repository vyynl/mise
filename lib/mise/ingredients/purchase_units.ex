defmodule Mise.Ingredients.PurchaseUnits do
  @moduledoc """
  Purchase-unit defaults the planner uses for waste math.

  The spec deliberately leaves exact defaults to the implementation; these are
  sensible starters that a user can edit per ingredient (`default_unit`,
  `default_grams_per_unit`). Grams are approximate edible yield.
  """

  @defaults [
    %{
      name: "onion",
      aliases: ["yellow onion", "red onion", "white onion"],
      category: :produce,
      unit: "each",
      grams: 150
    },
    %{name: "garlic", aliases: ["garlic clove"], category: :produce, unit: "clove", grams: 3},
    %{
      name: "cabbage",
      aliases: ["green cabbage", "red cabbage"],
      category: :produce,
      unit: "head",
      grams: 900
    },
    %{name: "carrot", aliases: ["carrots"], category: :produce, unit: "each", grams: 80},
    %{
      name: "potato",
      aliases: ["potatoes", "russet potato"],
      category: :produce,
      unit: "each",
      grams: 170
    },
    %{name: "tomato", aliases: ["tomatoes"], category: :produce, unit: "each", grams: 120},
    %{
      name: "bell pepper",
      aliases: ["red pepper", "green pepper"],
      category: :produce,
      unit: "each",
      grams: 150
    },
    %{name: "lemon", aliases: ["lemons"], category: :produce, unit: "each", grams: 60},
    %{name: "lime", aliases: ["limes"], category: :produce, unit: "each", grams: 45},
    %{name: "cucumber", aliases: ["cucumbers"], category: :produce, unit: "each", grams: 200},
    %{name: "basil", aliases: ["fresh basil"], category: :produce, unit: "bunch", grams: 30},
    %{
      name: "parsley",
      aliases: ["fresh parsley", "flat-leaf parsley"],
      category: :produce,
      unit: "bunch",
      grams: 30
    },
    %{
      name: "cilantro",
      aliases: ["coriander leaves", "fresh cilantro"],
      category: :produce,
      unit: "bunch",
      grams: 30
    },
    %{
      name: "chicken breast",
      aliases: ["chicken breasts"],
      category: :meat,
      unit: "pack",
      grams: 500
    }
  ]

  def defaults, do: @defaults
end

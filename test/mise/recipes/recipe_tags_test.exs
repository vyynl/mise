defmodule Mise.Recipes.RecipeTagsTest do
  use ExUnit.Case, async: true

  alias Mise.Recipes.Recipe

  test "role-derived defaults, eligibility and slot roles" do
    assert Recipe.default_meal_tags(:breakfast) == %{meal_breakfast: true}
    assert Recipe.default_meal_tags(:snack) == %{meal_lunch: true, meal_snacks: true}
    assert Recipe.default_meal_tags(:entree) == %{meal_dinner: true}
    assert Recipe.default_meal_tags(:side) == %{meal_dinner: true}
    assert Recipe.default_meal_tags(:sauce) == %{meal_dinner: true}

    assert Recipe.default_meal_tags(:bread) == %{
             meal_breakfast: true,
             meal_lunch: true,
             meal_dinner: true
           }

    assert Recipe.default_meal_tags(:drink) == %{
             meal_breakfast: true,
             meal_lunch: true,
             meal_dinner: true
           }

    assert Recipe.default_meal_tags(:dessert) == %{meal_snacks: true}
    assert Recipe.default_meal_tags(:component) == %{}
    assert Recipe.default_meal_tags(:unknown) == %{}

    recipe = %Recipe{
      meal_breakfast: true,
      meal_lunch: true,
      meal_dinner: true,
      meal_snacks: true
    }

    assert Recipe.slot_compatible?(recipe, :breakfast)
    assert Recipe.slot_compatible?(recipe, :lunch)
    assert Recipe.slot_compatible?(recipe, :dinner)
    assert Recipe.slot_compatible?(recipe, :snack)
    refute Recipe.slot_compatible?(recipe, :brunch)

    empty = %Recipe{}
    refute Recipe.slot_compatible?(empty, :breakfast)
    refute Recipe.slot_compatible?(empty, :lunch)
    refute Recipe.slot_compatible?(empty, :dinner)
    refute Recipe.slot_compatible?(empty, :snack)

    assert Recipe.slot_compatible?(:breakfast, :breakfast)
    assert Recipe.slot_compatible?(:snack, :snack)
    refute Recipe.slot_compatible?(:entree, :lunch)
    refute Recipe.slot_compatible?(:entree, :brunch)
    refute Recipe.slot_compatible?("entree", :dinner)

    assert Recipe.slot_roles(:breakfast) == [:breakfast, :bread, :drink, :side]
    assert Recipe.slot_roles(:lunch) == [:entree, :side, :sauce, :snack]
    assert Recipe.slot_roles(:dinner) == [:entree, :side, :sauce]
    assert Recipe.slot_roles(:snack) == [:snack, :dessert, :side]
    assert Recipe.slot_roles(:other) == [:entree]
  end

  test "meal tags, manual tags and legacy review detection" do
    recipe = %Recipe{
      meal_breakfast: true,
      meal_lunch: true,
      meal_dinner: false,
      meal_snacks: true,
      manual_tags: ["cuisine"]
    }

    assert Recipe.meal_tags(recipe) == [:breakfast, :lunch, :snacks]
    assert Recipe.manual_tag?(recipe, :cuisine)
    refute Recipe.manual_tag?(recipe, :skill_level)
    refute Recipe.manual_tag?(nil, :cuisine)

    legacy = %Recipe{meal_tag_default_version: 1, meal_lunch: true, role: :entree}
    assert Recipe.meal_tags_need_review?(legacy)
    refute Recipe.meal_tags_need_review?(%{legacy | meal_tag_default_version: 2})
    refute Recipe.meal_tags_need_review?(%{legacy | role: :breakfast})
  end
end

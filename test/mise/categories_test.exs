defmodule Mise.CategoriesTest do
  use ExUnit.Case, async: true

  alias Mise.Categories

  test "categories and labels" do
    assert :produce in Categories.categories()
    assert Enum.uniq(Categories.categories()) == Categories.categories()
    assert Categories.label(:spices) == "herbs and spices"
    assert Categories.label(:dry_goods) == "dry goods"
    assert Categories.label("cold") == "cold"
    assert Categories.label("unknown_thing") == "unknown thing"
    assert Categories.label(:misc) == "misc"
  end

  test "spice? and infer" do
    assert Categories.spice?("chilli powder")
    assert Categories.spice?("black pepper")
    refute Categories.spice?("onion")
    refute Categories.spice?(nil)

    assert Categories.infer("green onion") == :produce
    assert Categories.infer("chicken breast") == :meat
    assert Categories.infer("frozen peas") == :freezer
    assert Categories.infer("olive oil") == :dry_goods
    assert Categories.infer("shampoo") == :health_beauty
    assert Categories.infer("mystery goo") == :misc
    assert Categories.infer(nil) == :misc
  end

  test "perishable categories" do
    for category <- [:produce, :meat, :cold, :freezer] do
      assert Categories.perishable?(category)
    end

    for category <- [:spices, :dry_goods, :misc] do
      refute Categories.perishable?(category)
    end
  end
end

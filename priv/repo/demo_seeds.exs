defmodule Mise.DemoSeed do
  import Ecto.Query

  alias Mise.{Accounts, Cookbooks, Ingredients, Planning, Recipes, Repo, ShoppingList, Week}
  alias Mise.Ingredients.{Ingredient, IngredientUnitConversion}
  alias Mise.Planning.Profile
  alias Mise.Planner.WasteAcknowledgement
  alias Mise.Recipes.{Recipe, RecipeIngredient, RecipeLink, RecipeRating}
  alias Mise.ShoppingList.{Item, MasterItem}
  alias Mise.WeekPlans
  alias Mise.WeekPlans.{PrepSession, Slot, WeekPlan}

  @recipe_images %{
    "Lemon Chicken with Onions" =>
      "https://images.unsplash.com/photo-1586530844517-791ce35ad21d?auto=format&fit=crop&w=1200&q=80",
    "Thai Green Curry Chicken" =>
      "https://images.unsplash.com/photo-1616278842935-f36557148755?auto=format&fit=crop&w=1200&q=80",
    "Beef & Broccoli Stir-Fry" =>
      "https://images.unsplash.com/photo-1760504526069-ff0f8bf6e4ca?auto=format&fit=crop&w=1200&q=80",
    "Spaghetti Aglio e Olio" =>
      "https://images.unsplash.com/photo-1622973536968-3ead9e780960?auto=format&fit=crop&w=1200&q=80",
    "Mushroom Risotto" =>
      "https://images.unsplash.com/photo-1609770424775-39ec362f2d94?auto=format&fit=crop&w=1200&q=80",
    "Pork Carnitas Tacos" =>
      "https://images.unsplash.com/photo-1613514785940-daed07799d9b?auto=format&fit=crop&w=1200&q=80",
    "Chickpea Curry" =>
      "https://images.unsplash.com/photo-1516714435131-44d6b64dc6a2?auto=format&fit=crop&w=1200&q=80",
    "Miso Glazed Salmon" =>
      "https://images.unsplash.com/photo-1523218689796-d4c2ef4f3d72?auto=format&fit=crop&w=1200&q=80",
    "Vegetable Fried Rice" =>
      "https://images.unsplash.com/photo-1603133872878-684f208fb84b?auto=format&fit=crop&w=1200&q=80",
    "Chicken Shawarma Bowls" =>
      "https://images.unsplash.com/photo-1666599028424-e316d4e34aa6?auto=format&fit=crop&w=1200&q=80",
    "Hearty Lentil Soup" =>
      "https://images.unsplash.com/photo-1648455320791-a667c8aab7e4?auto=format&fit=crop&w=1200&q=80",
    "Beef and Bean Chili" =>
      "https://images.unsplash.com/photo-1666819632298-fe15dc7d4c34?auto=format&fit=crop&w=1200&q=80",
    "Pesto Pasta with Cherry Tomatoes" =>
      "https://images.unsplash.com/photo-1617474019977-0e105d1b430e?auto=format&fit=crop&w=1200&q=80",
    "Baked Eggplant Parmesan" =>
      "https://images.unsplash.com/photo-1792354079048-dd65bc74a9b8?auto=format&fit=crop&w=1200&q=80",
    "Honey Garlic Pork Chops" =>
      "https://images.unsplash.com/photo-1612871689527-2a6145cc9e86?auto=format&fit=crop&w=1200&q=80",
    "Coconut Chickpea & Spinach Stew" =>
      "https://images.unsplash.com/photo-1582576163090-09d3b6f8a969?auto=format&fit=crop&w=1200&q=80",
    "Greek Yogurt Parfait" =>
      "https://images.unsplash.com/photo-1571230389215-b34a89739ef1?auto=format&fit=crop&w=1200&q=80",
    "Spinach and Feta Omelette" =>
      "https://images.unsplash.com/photo-1677844592730-ce9c936d8f1a?auto=format&fit=crop&w=1200&q=80",
    "Overnight Oats with Berries" =>
      "https://images.unsplash.com/photo-1552842016-443bcee0667b?auto=format&fit=crop&w=1200&q=80",
    "Banana Oat Pancakes" =>
      "https://images.unsplash.com/photo-1528207776546-365bb710ee93?auto=format&fit=crop&w=1200&q=80",
    "Shakshuka" =>
      "https://images.unsplash.com/photo-1590412200988-a436970781fa?auto=format&fit=crop&w=1200&q=80",
    "Breakfast Burritos" =>
      "https://images.unsplash.com/photo-1711488735428-27c6757beb5c?auto=format&fit=crop&w=1200&q=80",
    "Avocado Toast with Egg" =>
      "https://images.unsplash.com/photo-1525351484163-7529414344d8?auto=format&fit=crop&w=1200&q=80",
    "Chia Seed Pudding" =>
      "https://images.unsplash.com/photo-1651256785597-4efe48fd71f9?auto=format&fit=crop&w=1200&q=80",
    "Cabbage and Carrot Slaw" =>
      "https://images.unsplash.com/photo-1630409350018-0e06ea178b92?auto=format&fit=crop&w=1200&q=80",
    "Herb Potato Salad" =>
      "https://images.unsplash.com/photo-1633959639799-6d3f66e05710?auto=format&fit=crop&w=1200&q=80",
    "Garlic Roasted Broccoli" =>
      "https://images.unsplash.com/photo-1614336215203-05a588f74627?auto=format&fit=crop&w=1200&q=80",
    "Coconut Rice" =>
      "https://images.unsplash.com/photo-1733414717515-d997dafb7341?auto=format&fit=crop&w=1200&q=80",
    "Hummus with Cucumber" =>
      "https://images.unsplash.com/photo-1753364547864-679728b22c31?auto=format&fit=crop&w=1200&q=80",
    "Lemon Yogurt Cake" =>
      "https://images.unsplash.com/photo-1691242720281-9269de4d9f86?auto=format&fit=crop&w=1200&q=80"
  }

  @recipe_notes %{
    "Lemon Chicken with Onions" =>
      "Pan-seared chicken with **caramelized onions**, lemon and oregano.",
    "Thai Green Curry Chicken" =>
      "A fragrant coconut curry with chicken, peppers and green beans, finished with lime and cilantro.",
    "Beef & Broccoli Stir-Fry" =>
      "Quick, glossy beef and broccoli with garlic, ginger, soy and honey over rice.",
    "Spaghetti Aglio e Olio" =>
      "Garlic, chili flakes, olive oil and parsley tossed with spaghetti and a squeeze of lemon.",
    "Mushroom Risotto" => "Slow-stirred creamy risotto with mushrooms, onion and parmesan.",
    "Pork Carnitas Tacos" =>
      "Slow-braised pork shoulder shredded into warm tortillas with onion, lime and cilantro.",
    "Chickpea Curry" =>
      "A tomato-coconut chickpea curry with spinach and warm spices, served with rice.",
    "Miso Glazed Salmon" => "Roasted salmon with a sweet-savory miso glaze, broccoli and rice.",
    "Vegetable Fried Rice" =>
      "Day-old rice stir-fried with eggs, onion, carrot, zucchini and soy sauce.",
    "Chicken Shawarma Bowls" =>
      "Spiced, charred chicken over rice with cucumber, tomato, parsley and yogurt.",
    "Hearty Lentil Soup" => "A rustic lentil and tomato soup with carrot, garlic and cumin.",
    "Beef and Bean Chili" => "A deep, smoky beef chili with black beans and warm spices.",
    "Pesto Pasta with Cherry Tomatoes" =>
      "Basil-almond pesto folded through pasta with sweet cherry tomatoes.",
    "Baked Eggplant Parmesan" =>
      "Roasted eggplant layered with tomato, mozzarella, parmesan and basil.",
    "Honey Garlic Pork Chops" =>
      "Seared pork chops glazed with honey, garlic and soy, with green beans.",
    "Coconut Chickpea & Spinach Stew" =>
      "A creamy coconut-tomato stew with chickpeas, ginger and wilted spinach.",
    "Greek Yogurt Parfait" => "Layered yogurt, berries, toasted oats, almonds and honey.",
    "Spinach and Feta Omelette" =>
      "A soft, quick omelette with wilted spinach and crumbled feta.",
    "Overnight Oats with Berries" =>
      "Creamy oats with chia, yogurt and vanilla, topped with berries and banana.",
    "Banana Oat Pancakes" => "Easy oat pancakes sweetened with banana and finished with honey.",
    "Shakshuka" => "Eggs baked in a spiced tomato and pepper sauce, finished with cilantro.",
    "Breakfast Burritos" =>
      "Scrambled eggs, black beans, cheese and avocado rolled into warm tortillas.",
    "Avocado Toast with Egg" =>
      "Toasted bread with smashed avocado, a fried egg and chili flakes.",
    "Chia Seed Pudding" => "Coconut chia pudding with vanilla, cinnamon and berries.",
    "Cabbage and Carrot Slaw" => "Crunchy cabbage and carrot slaw with lemon, parsley and honey.",
    "Herb Potato Salad" => "Warm potato salad with olive oil, lemon, onion and parsley.",
    "Garlic Roasted Broccoli" => "Crisp roasted broccoli with garlic, chili flakes and lemon.",
    "Coconut Rice" => "Fluffy rice simmered with coconut milk and a pinch of salt.",
    "Hummus with Cucumber" =>
      "Smooth chickpea-tahini hummus with lemon, cumin and cucumber sticks.",
    "Lemon Yogurt Cake" => "A tender lemon-yogurt cake with a bright citrus crumb."
  }

  @cookbook_covers %{
    "weeknight-favorites" =>
      "https://images.unsplash.com/photo-1536392706976-e486e2ba97af?auto=format&fit=crop&w=1400&q=80",
    "recipes-from-our-shelf" =>
      "https://images.unsplash.com/photo-1761319114933-38b381ae431c?auto=format&fit=crop&w=1400&q=80"
  }

  def run do
    unless Mise.demo_mode?() do
      raise "Refusing to reset demo data without DEMO_MODE=true"
    end

    user = demo_user()
    {:ok, user} = Accounts.update_user_profile(user, %{show_nutrition: true})
    clean()
    seed_ingredients()
    recipes = seed_recipes(user)
    seed_links(recipes)
    seed_ratings(user, recipes)
    configure_profile(user)
    {:ok, plan} = WeekPlans.ensure_week(Date.utc_today())
    seed_plan(user, plan, recipes)
    seed_cookbooks(user, recipes)
    seed_manual_items(user)
    verify!(recipes, plan)

    IO.puts(
      "Seeded #{map_size(recipes)} recipes, #{length(Ingredients.list_ingredients())} ingredients."
    )

    IO.puts("Current week plan #{plan.week_start_date}: #{length(plan.slots)} slots.")
    IO.puts("Cookbooks: #{Enum.map_join(Cookbooks.list_cookbooks(), ", ", & &1.title)}")
  end

  defp demo_user do
    Accounts.get_user_by_email("demo@example.com") ||
      case Accounts.create_user(%{
             email: "demo@example.com",
             display_name: "Demo",
             role: "member",
             show_nutrition: false
           }) do
        {:ok, user} ->
          user

        {:error, changeset} ->
          raise "could not create demo user: #{inspect(changeset.errors)}"
      end
  end

  defp clean do
    Enum.each(Cookbooks.list_cookbooks(), &Cookbooks.delete_cookbook/1)

    {:ok, _} =
      Repo.transaction(fn ->
        Repo.delete_all(WasteAcknowledgement)
        Repo.delete_all(Slot)
        Repo.delete_all(PrepSession)
        Repo.delete_all(WeekPlan)
        Repo.delete_all(Item)
        Repo.delete_all(MasterItem)
        Repo.delete_all(RecipeRating)
        Repo.delete_all(RecipeLink)
        Repo.delete_all(RecipeIngredient)
        Repo.delete_all(Recipe)
        Repo.delete_all(IngredientUnitConversion)
        Repo.delete_all(Ingredient)
      end)
  end

  # ---------------------------------------------------------------------------
  # Ingredients
  # ---------------------------------------------------------------------------

  defp dec(value) when is_binary(value), do: value
  defp dec(value) when is_float(value), do: :erlang.float_to_binary(value, decimals: 2)
  defp dec(value), do: to_string(value)

  defp macros({kcal, protein, carbs, fat}) do
    %{kcal: dec(kcal), protein_g: dec(protein), carbs_g: dec(carbs), fat_g: dec(fat)}
  end

  defp ingredient!(name, attrs) do
    attrs = Map.merge(%{canonical_name: name, source: :manual}, attrs)

    case Ingredients.create_ingredient(attrs) do
      {:ok, ingredient} ->
        ingredient

      {:error, %Ecto.Changeset{} = changeset} ->
        raise "ingredient #{name} failed: #{inspect(changeset.errors)}"
    end
  end

  defp produce(name, unit, grams, macros, extra \\ %{}) do
    ingredient!(
      name,
      Map.merge(
        %{
          category: :produce,
          is_perishable: true,
          default_unit: unit,
          default_grams_per_unit: dec(grams),
          grams_per_count_unit: dec(grams)
        },
        Map.merge(macros(macros), extra)
      )
    )
  end

  defp meat(name, category, unit, grams, macros, extra \\ %{}) do
    ingredient!(
      name,
      Map.merge(
        %{
          category: category,
          is_perishable: true,
          default_unit: unit,
          default_grams_per_unit: dec(grams),
          grams_per_count_unit: dec(grams)
        },
        Map.merge(macros(macros), extra)
      )
    )
  end

  defp pantry(name, category, unit, grams, macros, extra \\ %{}) do
    ingredient!(
      name,
      Map.merge(
        %{
          category: category,
          is_perishable: false,
          default_unit: unit,
          default_grams_per_unit: dec(grams),
          grams_per_count_unit: dec(grams)
        },
        Map.merge(macros(macros), extra)
      )
    )
  end

  defp spice(name, macros, extra \\ %{}) do
    ingredient!(
      name,
      Map.merge(
        %{
          category: :spices,
          is_perishable: false,
          default_unit: "tsp",
          default_grams_per_unit: "3",
          grams_per_count_unit: "3",
          density_g_per_ml: "0.5"
        },
        Map.merge(macros(macros), extra)
      )
    )
  end

  defp seed_ingredients do
    # Produce
    produce("onion", "each", 150, {40, 1.1, 9.3, 0.1}, %{aliases: ["yellow onion", "red onion"]})
    produce("garlic", "clove", 3, {149, 6.4, 33, 0.5}, %{aliases: ["garlic clove"]})
    produce("cabbage", "head", 900, {25, 1.3, 5.8, 0.1}, %{aliases: ["green cabbage"]})
    produce("carrot", "each", 80, {41, 0.9, 9.6, 0.2}, %{aliases: ["carrots"]})
    produce("potato", "each", 170, {77, 2, 17, 0.1}, %{aliases: ["potatoes"]})
    produce("tomato", "each", 120, {18, 0.9, 3.9, 0.2}, %{aliases: ["tomatoes"]})
    produce("cherry tomatoes", "punnet", 250, {18, 0.9, 3.9, 0.2}, %{aliases: ["cherry tomato"]})

    produce("bell pepper", "each", 150, {26, 1, 6, 0.3}, %{
      aliases: ["red pepper", "green pepper"]
    })

    produce("lemon", "each", 60, {29, 1.1, 9.3, 0.3}, %{aliases: ["lemons"]})
    produce("lime", "each", 45, {30, 0.7, 11, 0.2}, %{aliases: ["limes"]})
    produce("cucumber", "each", 200, {15, 0.7, 3.6, 0.1}, %{aliases: ["cucumbers"]})
    produce("basil", "bunch", 30, {23, 3.2, 2.6, 0.6}, %{aliases: ["fresh basil"]})
    produce("parsley", "bunch", 30, {36, 3, 6, 0.8}, %{aliases: ["fresh parsley"]})

    produce("cilantro", "bunch", 30, {23, 2.1, 3.7, 0.5}, %{
      aliases: ["coriander", "fresh cilantro"]
    })

    produce("spinach", "bag", 200, {23, 2.9, 3.6, 0.4})
    produce("broccoli", "head", 500, {34, 2.8, 7, 0.4})
    produce("sweet potato", "each", 200, {86, 1.6, 20, 0.1}, %{aliases: ["sweet potatoes"]})
    produce("avocado", "each", 150, {160, 2, 9, 15}, %{aliases: ["avocados"]})
    produce("mushroom", "pack", 250, {22, 3.1, 3.3, 0.3}, %{aliases: ["mushrooms"]})
    produce("zucchini", "each", 200, {17, 1.2, 3.1, 0.3}, %{aliases: ["courgette"]})
    produce("green beans", "bag", 300, {31, 1.8, 7, 0.2})
    produce("eggplant", "each", 300, {25, 1, 6, 0.2}, %{aliases: ["aubergine"]})
    produce("ginger", "knob", 20, {80, 1.8, 18, 0.8}, %{aliases: ["fresh ginger"]})
    produce("banana", "each", 120, {89, 1.1, 23, 0.3}, %{aliases: ["bananas"]})

    produce("mixed berries", "punnet", 250, {50, 1, 12, 0.3}, %{
      aliases: ["berries", "frozen berries"]
    })

    # Meat, fish and chilled items
    meat("chicken breast", :meat, "pack", 500, {165, 31, 0, 3.6}, %{
      aliases: ["chicken breasts"],
      count_per_purchase_unit: "4",
      grams_per_count_unit: "125"
    })

    meat("chicken thighs", :meat, "pack", 500, {209, 26, 0, 11}, %{
      aliases: ["chicken thigh"],
      count_per_purchase_unit: "4",
      grams_per_count_unit: "125"
    })

    meat("ground beef", :meat, "pack", 500, {250, 26, 0, 15}, %{aliases: ["beef mince"]})

    meat("beef steak", :meat, "pack", 400, {200, 26, 0, 10}, %{
      aliases: ["flank steak", "steak"],
      count_per_purchase_unit: "2",
      grams_per_count_unit: "200"
    })

    meat("pork shoulder", :meat, "pack", 1000, {242, 27, 0, 14}, %{aliases: ["pork"]})

    meat("pork chop", :meat, "pack", 400, {231, 26, 0, 14}, %{
      aliases: ["pork chops"],
      count_per_purchase_unit: "2",
      grams_per_count_unit: "200"
    })

    meat("salmon fillet", :meat, "pack", 300, {208, 20, 0, 13}, %{
      aliases: ["salmon fillets", "salmon"],
      count_per_purchase_unit: "2",
      grams_per_count_unit: "150"
    })

    meat("egg", :cold, "carton", 600, {143, 13, 1, 10}, %{
      aliases: ["eggs"],
      count_per_purchase_unit: "12",
      grams_per_count_unit: "50",
      serving_size_g: "50",
      serving_units: "1",
      servings_per_container: "12"
    })

    meat("greek yogurt", :cold, "tub", 500, {59, 10, 3.6, 0.4}, %{
      aliases: ["yogurt", "plain yogurt"],
      serving_size_g: "100",
      serving_units: "100",
      servings_per_container: "5"
    })

    meat("feta cheese", :cold, "block", 200, {264, 14, 4, 21}, %{aliases: ["feta"]})
    meat("parmesan", :cold, "wedge", 150, {392, 36, 3, 27}, %{aliases: ["parmesan cheese"]})
    meat("mozzarella", :cold, "ball", 125, {280, 28, 3, 17}, %{aliases: ["fresh mozzarella"]})
    meat("cheddar cheese", :cold, "block", 200, {403, 25, 1, 33}, %{aliases: ["cheddar"]})

    # Pantry
    pantry("olive oil", :dry_goods, "bottle", 750, {884, 0, 0, 100}, %{
      aliases: ["extra virgin olive oil"],
      density_g_per_ml: "0.91",
      serving_size_g: "15",
      serving_units: "15",
      servings_per_container: "50"
    })

    pantry("rice", :dry_goods, "kg", 1000, {365, 7, 80, 0.7}, %{
      aliases: ["basmati rice", "jasmine rice", "long-grain rice"]
    })

    pantry("pasta", :dry_goods, "pack", 500, {371, 13, 75, 1.5}, %{
      aliases: ["spaghetti", "penne"]
    })

    pantry("tortilla", :dry_goods, "pack", 300, {300, 8, 50, 7}, %{
      aliases: ["tortillas", "flour tortilla"],
      count_per_purchase_unit: "10",
      grams_per_count_unit: "30"
    })

    pantry("bread", :baking, "loaf", 500, {265, 9, 49, 3}, %{
      aliases: ["sliced bread", "sourdough bread"],
      count_per_purchase_unit: "12",
      grams_per_count_unit: "40"
    })

    pantry("flour", :baking, "kg", 1000, {364, 10, 76, 1}, %{aliases: ["all-purpose flour"]})

    pantry("rolled oats", :dry_goods, "kg", 1000, {389, 17, 66, 7}, %{
      aliases: ["oats", "oatmeal"]
    })

    pantry("brown lentils", :dry_goods, "bag", 500, {352, 25, 63, 1}, %{aliases: ["lentils"]})

    pantry("chickpeas", :dry_goods, "can", 240, {164, 9, 27, 2.6}, %{
      aliases: ["canned chickpeas"]
    })

    pantry("black beans", :dry_goods, "can", 240, {132, 9, 24, 0.5}, %{
      aliases: ["canned black beans"]
    })

    pantry("canned tomatoes", :dry_goods, "can", 400, {32, 1.6, 7, 0.3}, %{
      aliases: ["chopped tomatoes", "diced tomatoes"]
    })

    pantry("coconut milk", :dry_goods, "can", 400, {197, 2, 2.5, 20}, %{
      density_g_per_ml: "0.95"
    })

    pantry("vegetable broth", :dry_goods, "carton", 1000, {4, 0.2, 0.8, 0}, %{
      aliases: ["stock", "chicken broth"],
      density_g_per_ml: "1.0"
    })

    pantry("soy sauce", :dry_goods, "bottle", 300, {53, 8, 5, 0}, %{
      aliases: ["light soy sauce", "tamari"],
      density_g_per_ml: "1.15"
    })

    pantry("honey", :baking, "bottle", 340, {304, 0.3, 82, 0}, %{
      density_g_per_ml: "1.42"
    })

    pantry("sugar", :baking, "kg", 1000, {387, 0, 100, 0}, %{aliases: ["granulated sugar"]})
    pantry("baking powder", :baking, "jar", 200, {53, 0, 28, 0}, %{density_g_per_ml: "0.9"})

    pantry("vanilla extract", :baking, "bottle", 120, {288, 0, 13, 0}, %{
      aliases: ["vanilla"],
      density_g_per_ml: "0.88"
    })

    pantry("chia seeds", :dry_goods, "bag", 200, {486, 17, 42, 31}, %{aliases: ["chia"]})
    pantry("almonds", :dry_goods, "bag", 200, {579, 21, 22, 50}, %{aliases: ["almond"]})

    pantry("green curry paste", :dry_goods, "jar", 200, {100, 3, 15, 4}, %{
      aliases: ["thai green curry paste"],
      density_g_per_ml: "1.0"
    })

    pantry("white miso", :dry_goods, "jar", 200, {198, 12, 26, 6}, %{
      aliases: ["miso paste", "shiro miso"],
      density_g_per_ml: "1.1"
    })

    pantry("tahini", :dry_goods, "jar", 300, {595, 17, 21, 53}, %{
      aliases: ["sesame paste"],
      density_g_per_ml: "1.1"
    })

    # Spices (planner macros are zeroed by the Ingredient module)
    tsp = fn grams -> %{default_grams_per_unit: grams, grams_per_count_unit: grams} end

    spice("curry powder", {325, 14, 58, 14}, Map.put(tsp.("3.0"), :density_g_per_ml, "0.6"))

    spice(
      "cumin",
      {375, 18, 44, 22},
      Map.merge(tsp.("2.25"), %{aliases: ["ground cumin"], density_g_per_ml: "0.45"})
    )

    spice(
      "paprika",
      {282, 14, 54, 13},
      Map.merge(tsp.("2.5"), %{aliases: ["smoked paprika"], density_g_per_ml: "0.5"})
    )

    spice(
      "chili flakes",
      {318, 12, 49, 17},
      Map.merge(tsp.("2.0"), %{
        aliases: ["red pepper flakes", "chilli flakes"],
        density_g_per_ml: "0.4"
      })
    )

    spice("cinnamon", {247, 4, 81, 1.2}, Map.merge(tsp.("2.6"), %{density_g_per_ml: "0.52"}))

    spice(
      "oregano",
      {265, 9, 69, 4},
      Map.merge(tsp.("1.5"), %{aliases: ["dried oregano"], density_g_per_ml: "0.3"})
    )

    spice(
      "salt",
      {0, 0, 0, 0},
      Map.merge(tsp.("5.0"), %{aliases: ["sea salt", "kosher salt"], density_g_per_ml: "1.0"})
    )

    spice(
      "black pepper",
      {251, 10, 64, 3},
      Map.merge(tsp.("2.5"), %{
        aliases: ["pepper", "ground black pepper"],
        density_g_per_ml: "0.5"
      })
    )
  end

  # ---------------------------------------------------------------------------
  # Recipes
  # ---------------------------------------------------------------------------

  defp role_tags(:breakfast),
    do: %{meal_breakfast: true, meal_lunch: false, meal_dinner: false, meal_snacks: false}

  defp role_tags(:side),
    do: %{meal_breakfast: false, meal_lunch: true, meal_dinner: true, meal_snacks: false}

  defp role_tags(:entree),
    do: %{meal_breakfast: false, meal_lunch: true, meal_dinner: true, meal_snacks: false}

  defp role_tags(:snack),
    do: %{meal_breakfast: false, meal_lunch: false, meal_dinner: false, meal_snacks: true}

  defp role_tags(:dessert),
    do: %{meal_breakfast: false, meal_lunch: false, meal_dinner: false, meal_snacks: true}

  defp role_tags(_),
    do: %{meal_breakfast: false, meal_lunch: false, meal_dinner: false, meal_snacks: false}

  defp recipe!(user, title, attrs, lines) do
    attrs = Map.new(attrs)
    role = Map.fetch!(attrs, :role)
    tags = role_tags(role)

    attrs =
      attrs
      |> Map.put_new(:image_url, Map.get(@recipe_images, title))
      |> Map.put_new(:notes, Map.get(@recipe_notes, title))
      |> Map.put(:title, title)
      |> Map.put(:raw_ingredients, lines)
      |> then(&Map.merge(tags, &1))

    case Recipes.create_recipe(attrs, user) do
      {:ok, recipe} ->
        recipe

      {:error, %Ecto.Changeset{} = changeset} ->
        raise "recipe #{title} failed: #{inspect(changeset.errors)}"

      {:error, reason} ->
        raise "recipe #{title} failed: #{inspect(reason)}"
    end
  end

  defp seed_recipes(user) do
    recipes = [
      recipe!(
        user,
        "Lemon Chicken with Onions",
        %{
          role: :entree,
          cuisine: "Mediterranean",
          servings: 2,
          prep_minutes: 10,
          cook_minutes: 25,
          active_minutes: 10,
          public: true,
          cooked_weight_per_serving_g: "350",
          instructions:
            "Season the chicken. Sear it in olive oil until golden, then add sliced onion, garlic, lemon juice and oregano. Simmer until cooked through."
        },
        [
          "500 g chicken breast",
          "1 each lemon",
          "3 clove garlic",
          "1 each onion",
          "2 tbsp olive oil",
          "1 tsp oregano",
          "0.5 tsp salt",
          "0.25 tsp black pepper"
        ]
      ),
      recipe!(
        user,
        "Thai Green Curry Chicken",
        %{
          role: :entree,
          cuisine: "Thai",
          servings: 4,
          prep_minutes: 15,
          cook_minutes: 25,
          active_minutes: 20,
          public: true,
          cooked_weight_per_serving_g: "450",
          instructions:
            "Fry the curry paste with garlic and ginger, add chicken and coconut milk, then simmer with the vegetables. Finish with lime and cilantro and serve with rice."
        },
        [
          "500 g chicken thighs",
          "1 can coconut milk",
          "3 tbsp green curry paste",
          "1 each bell pepper",
          "200 g green beans",
          "1 each onion",
          "2 clove garlic",
          "1 knob ginger",
          "200 g rice",
          "1 bunch cilantro",
          "1 each lime",
          "1 tbsp olive oil"
        ]
      ),
      recipe!(
        user,
        "Beef & Broccoli Stir-Fry",
        %{
          role: :entree,
          cuisine: "Chinese",
          servings: 4,
          prep_minutes: 15,
          cook_minutes: 15,
          active_minutes: 20,
          public: true,
          raw_weight_per_serving_g: "300",
          yield_multiplier_cooked: "0.85",
          instructions:
            "Slice the beef thinly and stir-fry in a hot pan. Add broccoli, garlic, ginger, soy sauce and honey; toss until glossy and serve over rice."
        },
        [
          "400 g beef steak",
          "1 head broccoli",
          "2 tbsp soy sauce",
          "1 tbsp honey",
          "2 clove garlic",
          "1 knob ginger",
          "200 g rice",
          "1 tbsp olive oil"
        ]
      ),
      recipe!(
        user,
        "Spaghetti Aglio e Olio",
        %{
          role: :entree,
          cuisine: "Italian",
          servings: 2,
          prep_minutes: 5,
          cook_minutes: 15,
          active_minutes: 15,
          public: true,
          cooked_weight_per_serving_g: "320",
          instructions:
            "Cook the pasta. Gently fry sliced garlic and chili flakes in olive oil, toss with the drained pasta, lemon juice and parsley."
        },
        [
          "400 g pasta",
          "4 clove garlic",
          "3 tbsp olive oil",
          "1 tsp chili flakes",
          "1 bunch parsley",
          "0.5 each lemon",
          "1 tsp salt"
        ]
      ),
      recipe!(
        user,
        "Mushroom Risotto",
        %{
          role: :entree,
          cuisine: "Italian",
          servings: 4,
          prep_minutes: 10,
          cook_minutes: 35,
          active_minutes: 30,
          public: true,
          cooked_weight_per_serving_g: "400",
          instructions:
            "Saute onion, garlic and mushrooms. Add rice, then ladle in warm broth while stirring until creamy. Finish with parmesan and pepper."
        },
        [
          "300 g mushroom",
          "300 g rice",
          "1 each onion",
          "2 clove garlic",
          "750 ml vegetable broth",
          "60 g parmesan",
          "2 tbsp olive oil",
          "1 tsp salt",
          "0.5 tsp black pepper"
        ]
      ),
      recipe!(
        user,
        "Pork Carnitas Tacos",
        %{
          role: :entree,
          cuisine: "Mexican",
          servings: 6,
          prep_minutes: 20,
          cook_minutes: 90,
          active_minutes: 25,
          passive_minutes: 90,
          passive_note: "braise low and slow",
          public: true,
          cooked_weight_per_serving_g: "380",
          instructions:
            "Rub pork shoulder with cumin, oregano and salt. Braise with garlic and lime until tender, shred, and serve in warm tortillas with onion and cilantro."
        },
        [
          "1000 g pork shoulder",
          "2 each lime",
          "1 each onion",
          "1 bunch cilantro",
          "12 each tortilla",
          "2 tsp cumin",
          "1 tsp oregano",
          "1 tsp salt",
          "2 tbsp olive oil",
          "2 clove garlic"
        ]
      ),
      recipe!(
        user,
        "Chickpea Curry",
        %{
          role: :entree,
          cuisine: "Indian",
          servings: 4,
          prep_minutes: 10,
          cook_minutes: 30,
          active_minutes: 20,
          public: true,
          cooked_weight_per_serving_g: "430",
          instructions:
            "Soften onion, garlic and ginger, bloom the spices, then add tomatoes, coconut milk and chickpeas. Simmer and fold in spinach; serve with rice."
        },
        [
          "2 can chickpeas",
          "1 can canned tomatoes",
          "1 can coconut milk",
          "1 each onion",
          "2 clove garlic",
          "1 knob ginger",
          "2 tsp curry powder",
          "1 tsp cumin",
          "200 g spinach",
          "200 g rice",
          "1 tbsp olive oil",
          "0.5 tsp salt"
        ]
      ),
      recipe!(
        user,
        "Miso Glazed Salmon",
        %{
          role: :entree,
          cuisine: "Japanese",
          servings: 2,
          prep_minutes: 10,
          cook_minutes: 15,
          active_minutes: 10,
          public: true,
          cooked_weight_per_serving_g: "420",
          instructions:
            "Whisk miso, soy sauce, honey and lime. Brush over salmon and roast until glazed. Serve with steamed broccoli and rice."
        },
        [
          "2 each salmon fillet",
          "2 tbsp white miso",
          "1 tbsp soy sauce",
          "1 tbsp honey",
          "1 each lime",
          "1 head broccoli",
          "200 g rice",
          "1 tbsp olive oil"
        ]
      ),
      recipe!(
        user,
        "Vegetable Fried Rice",
        %{
          role: :entree,
          cuisine: "Chinese",
          servings: 4,
          prep_minutes: 15,
          cook_minutes: 10,
          active_minutes: 15,
          public: true,
          cooked_weight_per_serving_g: "350",
          instructions:
            "Scramble the eggs and set aside. Stir-fry onion, carrot, zucchini and pepper, add cold rice and soy sauce, then fold the eggs back in."
        },
        [
          "300 g rice",
          "2 each egg",
          "1 each carrot",
          "1 each bell pepper",
          "1 each zucchini",
          "1 each onion",
          "2 clove garlic",
          "2 tbsp soy sauce",
          "2 tbsp olive oil"
        ]
      ),
      recipe!(
        user,
        "Chicken Shawarma Bowls",
        %{
          role: :entree,
          cuisine: "Middle Eastern",
          servings: 4,
          prep_minutes: 20,
          cook_minutes: 20,
          active_minutes: 30,
          public: true,
          raw_weight_per_serving_g: "380",
          yield_multiplier_cooked: "0.8",
          instructions:
            "Toss chicken with cumin, paprika, garlic, lemon and olive oil; cook until charred. Build bowls with rice, cucumber, tomato, parsley and yogurt."
        },
        [
          "500 g chicken breast",
          "200 g rice",
          "1 each cucumber",
          "2 each tomato",
          "1 each onion",
          "1 bunch parsley",
          "200 g greek yogurt",
          "1 each lemon",
          "2 tsp cumin",
          "1 tsp paprika",
          "1 tsp salt",
          "2 tbsp olive oil"
        ]
      ),
      recipe!(
        user,
        "Hearty Lentil Soup",
        %{
          role: :entree,
          cuisine: "Mediterranean",
          servings: 6,
          prep_minutes: 10,
          cook_minutes: 40,
          active_minutes: 15,
          public: true,
          cooked_weight_per_serving_g: "450",
          instructions:
            "Soften onion, carrot and garlic, add spices, lentils, tomatoes and broth. Simmer until the lentils are tender and season to taste."
        },
        [
          "250 g brown lentils",
          "2 each carrot",
          "1 each onion",
          "2 clove garlic",
          "1 can canned tomatoes",
          "750 ml vegetable broth",
          "1 tsp cumin",
          "1 tsp paprika",
          "2 tbsp olive oil",
          "1 tsp salt"
        ]
      ),
      recipe!(
        user,
        "Beef and Bean Chili",
        %{
          role: :entree,
          cuisine: "American",
          servings: 6,
          prep_minutes: 15,
          cook_minutes: 60,
          active_minutes: 25,
          public: false,
          cooked_weight_per_serving_g: "400",
          instructions:
            "Brown the beef with onion and garlic. Add pepper, spices, tomatoes and beans, then simmer gently for at least 40 minutes."
        },
        [
          "500 g ground beef",
          "1 can black beans",
          "1 can canned tomatoes",
          "1 each onion",
          "2 clove garlic",
          "1 each bell pepper",
          "2 tsp cumin",
          "2 tsp paprika",
          "1 tsp chili flakes",
          "2 tbsp olive oil",
          "1 tsp salt"
        ]
      ),
      recipe!(
        user,
        "Pesto Pasta with Cherry Tomatoes",
        %{
          role: :entree,
          cuisine: "Italian",
          servings: 4,
          prep_minutes: 10,
          cook_minutes: 15,
          active_minutes: 15,
          public: true,
          cooked_weight_per_serving_g: "380",
          instructions:
            "Cook pasta. Blend basil, almonds, garlic, parmesan and olive oil into a rough pesto; toss with pasta and halved cherry tomatoes."
        },
        [
          "400 g pasta",
          "200 g cherry tomatoes",
          "1 bunch basil",
          "40 g parmesan",
          "2 clove garlic",
          "3 tbsp olive oil",
          "30 g almonds",
          "0.5 tsp salt"
        ]
      ),
      recipe!(
        user,
        "Baked Eggplant Parmesan",
        %{
          role: :entree,
          cuisine: "Italian",
          servings: 6,
          prep_minutes: 25,
          cook_minutes: 40,
          active_minutes: 30,
          public: false,
          cooked_weight_per_serving_g: "450",
          instructions:
            "Slice and roast the eggplant. Layer with tomato sauce, mozzarella and parmesan, then bake until bubbling and finish with basil."
        },
        [
          "2 each eggplant",
          "1 can canned tomatoes",
          "1 each onion",
          "2 clove garlic",
          "125 g mozzarella",
          "40 g parmesan",
          "2 tbsp olive oil",
          "1 tsp oregano",
          "1 tsp salt",
          "1 bunch basil"
        ]
      ),
      recipe!(
        user,
        "Honey Garlic Pork Chops",
        %{
          role: :entree,
          cuisine: "American",
          servings: 2,
          prep_minutes: 10,
          cook_minutes: 20,
          active_minutes: 15,
          public: false,
          meal_lunch: false,
          cooked_weight_per_serving_g: "380",
          instructions:
            "Sear the pork chops. Add garlic, honey and soy sauce to the pan and reduce to a glaze; serve with green beans."
        },
        [
          "400 g pork chop",
          "2 tbsp honey",
          "2 tbsp soy sauce",
          "3 clove garlic",
          "1 tbsp olive oil",
          "1 tsp black pepper",
          "0.5 tsp salt",
          "200 g green beans"
        ]
      ),
      recipe!(
        user,
        "Coconut Chickpea & Spinach Stew",
        %{
          role: :entree,
          cuisine: "Indian",
          servings: 4,
          prep_minutes: 10,
          cook_minutes: 25,
          active_minutes: 15,
          public: false,
          cooked_weight_per_serving_g: "420",
          instructions:
            "Cook onion, garlic, ginger and curry powder, then add chickpeas, tomatoes and coconut milk. Simmer and wilt in the spinach."
        },
        [
          "2 can chickpeas",
          "1 can coconut milk",
          "1 can canned tomatoes",
          "200 g spinach",
          "1 each onion",
          "2 clove garlic",
          "1 knob ginger",
          "2 tsp curry powder",
          "2 tbsp olive oil",
          "0.5 tsp salt"
        ]
      ),
      recipe!(
        user,
        "Greek Yogurt Parfait",
        %{
          role: :breakfast,
          cuisine: "American",
          servings: 1,
          prep_minutes: 5,
          cook_minutes: 0,
          active_minutes: 5,
          public: true,
          cooked_weight_per_serving_g: "300",
          instructions:
            "Layer yogurt, berries, toasted oats and almonds in a glass. Drizzle with honey and dust with cinnamon."
        },
        [
          "200 g greek yogurt",
          "100 g mixed berries",
          "40 g rolled oats",
          "20 g almonds",
          "2 tbsp honey",
          "0.5 tsp cinnamon"
        ]
      ),
      recipe!(
        user,
        "Spinach and Feta Omelette",
        %{
          role: :breakfast,
          cuisine: "Greek",
          servings: 1,
          prep_minutes: 5,
          cook_minutes: 5,
          active_minutes: 8,
          public: true,
          cooked_weight_per_serving_g: "280",
          instructions:
            "Whisk the eggs with salt and pepper. Cook in olive oil, add spinach and crumbled feta, fold and serve."
        },
        [
          "2 each egg",
          "60 g spinach",
          "30 g feta cheese",
          "1 tbsp olive oil",
          "0.25 tsp salt",
          "0.25 tsp black pepper"
        ]
      ),
      recipe!(
        user,
        "Overnight Oats with Berries",
        %{
          role: :breakfast,
          cuisine: "American",
          servings: 2,
          prep_minutes: 10,
          cook_minutes: 0,
          active_minutes: 10,
          passive_minutes: 480,
          passive_note: "chill overnight",
          public: true,
          cooked_weight_per_serving_g: "320",
          instructions:
            "Stir oats, yogurt, chia seeds, honey and vanilla together. Chill overnight and top with berries and sliced banana."
        },
        [
          "100 g rolled oats",
          "200 g greek yogurt",
          "100 g mixed berries",
          "2 tbsp honey",
          "1 tsp vanilla extract",
          "20 g chia seeds",
          "1 each banana"
        ]
      ),
      recipe!(
        user,
        "Banana Oat Pancakes",
        %{
          role: :breakfast,
          cuisine: "American",
          servings: 4,
          prep_minutes: 10,
          cook_minutes: 15,
          active_minutes: 20,
          public: false,
          cooked_weight_per_serving_g: "220",
          instructions:
            "Mash bananas and whisk with eggs, oats, flour, baking powder, vanilla and cinnamon. Cook small pancakes in a lightly oiled pan and drizzle with honey."
        },
        [
          "2 each banana",
          "2 each egg",
          "150 g rolled oats",
          "150 g flour",
          "1 tsp baking powder",
          "1 tsp vanilla extract",
          "1 tsp cinnamon",
          "1 tbsp honey",
          "1 tbsp olive oil",
          "0.5 tsp salt"
        ]
      ),
      recipe!(
        user,
        "Shakshuka",
        %{
          role: :breakfast,
          cuisine: "Middle Eastern",
          servings: 3,
          prep_minutes: 10,
          cook_minutes: 20,
          active_minutes: 15,
          public: true,
          cooked_weight_per_serving_g: "330",
          instructions:
            "Cook onion, pepper, garlic and spices in olive oil. Add tomatoes and simmer, make wells for the eggs, cover and cook until set. Finish with cilantro."
        },
        [
          "1 can canned tomatoes",
          "4 each egg",
          "1 each onion",
          "1 each bell pepper",
          "2 clove garlic",
          "1 tsp cumin",
          "1 tsp paprika",
          "2 tbsp olive oil",
          "1 bunch cilantro",
          "0.5 tsp salt"
        ]
      ),
      recipe!(
        user,
        "Breakfast Burritos",
        %{
          role: :breakfast,
          cuisine: "Mexican",
          servings: 4,
          prep_minutes: 15,
          cook_minutes: 15,
          active_minutes: 25,
          public: false,
          cooked_weight_per_serving_g: "320",
          instructions:
            "Scramble eggs with cumin and salt. Warm tortillas and fill with eggs, black beans, pepper, onion, cheese and avocado; roll and serve with lime."
        },
        [
          "4 each tortilla",
          "4 each egg",
          "1 can black beans",
          "1 each bell pepper",
          "1 each onion",
          "1 each avocado",
          "1 each lime",
          "60 g cheddar cheese",
          "1 tbsp olive oil",
          "1 tsp cumin",
          "0.5 tsp salt"
        ]
      ),
      recipe!(
        user,
        "Avocado Toast with Egg",
        %{
          role: :breakfast,
          cuisine: "American",
          servings: 1,
          prep_minutes: 5,
          cook_minutes: 5,
          active_minutes: 8,
          public: true,
          cooked_weight_per_serving_g: "260",
          instructions:
            "Toast bread and smash avocado with lemon and salt. Top with a fried egg, chili flakes and a drizzle of olive oil."
        },
        [
          "1 each avocado",
          "2 slice bread",
          "2 each egg",
          "0.5 each lemon",
          "1 tbsp olive oil",
          "0.25 tsp salt",
          "0.25 tsp chili flakes"
        ]
      ),
      recipe!(
        user,
        "Chia Seed Pudding",
        %{
          role: :breakfast,
          cuisine: "American",
          servings: 2,
          prep_minutes: 5,
          cook_minutes: 0,
          active_minutes: 5,
          passive_minutes: 240,
          passive_note: "chill at least 4 hours",
          public: false,
          cooked_weight_per_serving_g: "280",
          instructions:
            "Whisk chia seeds, coconut milk, honey, vanilla and cinnamon. Chill until thick and top with berries."
        },
        [
          "40 g chia seeds",
          "200 ml coconut milk",
          "2 tbsp honey",
          "100 g mixed berries",
          "1 tsp vanilla extract",
          "1 tsp cinnamon"
        ]
      ),
      recipe!(
        user,
        "Cabbage and Carrot Slaw",
        %{
          role: :side,
          cuisine: "European",
          servings: 4,
          prep_minutes: 15,
          cook_minutes: 0,
          active_minutes: 15,
          public: true,
          raw_weight_per_serving_g: "180",
          yield_multiplier_cooked: "0.95",
          instructions:
            "Shred cabbage and carrot, chop parsley, and toss with lemon juice, olive oil, honey, salt and pepper."
        },
        [
          "300 g cabbage",
          "1 each carrot",
          "1 each lemon",
          "3 tbsp olive oil",
          "1 tsp honey",
          "0.5 tsp salt",
          "0.5 tsp black pepper",
          "1 bunch parsley"
        ]
      ),
      recipe!(
        user,
        "Herb Potato Salad",
        %{
          role: :side,
          cuisine: "European",
          servings: 4,
          prep_minutes: 15,
          cook_minutes: 20,
          active_minutes: 15,
          public: true,
          raw_weight_per_serving_g: "250",
          yield_multiplier_cooked: "1.0",
          instructions:
            "Boil the potatoes until tender and slice. Toss warm with olive oil, lemon juice, onion, parsley, salt and pepper."
        },
        [
          "500 g potato",
          "10 g parsley",
          "1 each onion",
          "2 tbsp olive oil",
          "0.5 each lemon",
          "1 tsp salt",
          "0.5 tsp black pepper"
        ]
      ),
      recipe!(
        user,
        "Garlic Roasted Broccoli",
        %{
          role: :side,
          cuisine: "American",
          servings: 4,
          prep_minutes: 10,
          cook_minutes: 20,
          active_minutes: 10,
          public: true,
          cooked_weight_per_serving_g: "150",
          instructions:
            "Toss broccoli florets with garlic, olive oil, salt and chili flakes. Roast hot until crisp and finish with lemon."
        },
        [
          "1 head broccoli",
          "3 clove garlic",
          "2 tbsp olive oil",
          "0.5 each lemon",
          "0.5 tsp salt",
          "0.25 tsp chili flakes"
        ]
      ),
      recipe!(
        user,
        "Coconut Rice",
        %{
          role: :side,
          cuisine: "Thai",
          servings: 4,
          prep_minutes: 5,
          cook_minutes: 20,
          active_minutes: 5,
          public: true,
          cooked_weight_per_serving_g: "240",
          instructions:
            "Combine rice, coconut milk, a splash of water and salt in a pot. Bring to a simmer and cook covered until fluffy."
        },
        [
          "200 g rice",
          "1 can coconut milk",
          "0.5 tsp salt"
        ]
      ),
      recipe!(
        user,
        "Hummus with Cucumber",
        %{
          role: :snack,
          cuisine: "Middle Eastern",
          servings: 4,
          prep_minutes: 10,
          cook_minutes: 0,
          active_minutes: 10,
          public: true,
          cooked_weight_per_serving_g: "170",
          instructions:
            "Blend chickpeas, tahini, lemon, garlic, cumin, salt and olive oil until smooth. Serve with cucumber sticks."
        },
        [
          "1 can chickpeas",
          "2 tbsp tahini",
          "2 tbsp olive oil",
          "1 each lemon",
          "2 clove garlic",
          "1 each cucumber",
          "1 tsp cumin",
          "0.5 tsp salt"
        ]
      ),
      recipe!(
        user,
        "Lemon Yogurt Cake",
        %{
          role: :dessert,
          cuisine: "French",
          servings: 8,
          prep_minutes: 15,
          cook_minutes: 45,
          active_minutes: 20,
          public: false,
          cooked_weight_per_serving_g: "110",
          instructions:
            "Whisk yogurt, eggs, sugar, lemon zest and juice, vanilla and olive oil. Fold in flour, baking powder and salt, then bake until golden."
        },
        [
          "200 g greek yogurt",
          "3 each egg",
          "200 g flour",
          "150 g sugar",
          "1 each lemon",
          "3 tbsp olive oil",
          "1 tsp baking powder",
          "0.5 tsp salt",
          "1 tsp vanilla extract"
        ]
      )
    ]

    Map.new(recipes, &{&1.title, &1})
  end

  # ---------------------------------------------------------------------------
  # Links between recipes
  # ---------------------------------------------------------------------------

  defp seed_links(recipes) do
    links = [
      {"Lemon Chicken with Onions", "Herb Potato Salad", :served_with, 0},
      {"Lemon Chicken with Onions", "Cabbage and Carrot Slaw", :pairing, 1},
      {"Thai Green Curry Chicken", "Coconut Rice", :served_with, 0},
      {"Beef & Broccoli Stir-Fry", "Coconut Rice", :pairing, 0},
      {"Pork Carnitas Tacos", "Cabbage and Carrot Slaw", :pairing, 0},
      {"Miso Glazed Salmon", "Coconut Rice", :served_with, 0},
      {"Miso Glazed Salmon", "Garlic Roasted Broccoli", :pairing, 1},
      {"Chicken Shawarma Bowls", "Hummus with Cucumber", :pairing, 0},
      {"Beef and Bean Chili", "Garlic Roasted Broccoli", :served_with, 0},
      {"Baked Eggplant Parmesan", "Cabbage and Carrot Slaw", :pairing, 0},
      {"Pesto Pasta with Cherry Tomatoes", "Garlic Roasted Broccoli", :served_with, 0},
      {"Shakshuka", "Herb Potato Salad", :pairing, 0}
    ]

    Enum.each(links, fn {from_title, to_title, link_type, order} ->
      from = Map.fetch!(recipes, from_title)
      to = Map.fetch!(recipes, to_title)

      case Recipes.add_link(from, %{
             to_type: :recipe,
             to_id: to.id,
             link_type: link_type,
             display_order: order
           }) do
        {:ok, _} -> :ok
        {:error, reason} -> raise "link #{from_title} -> #{to_title} failed: #{inspect(reason)}"
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # Ratings, cookbooks, planning profile and week plan
  # ---------------------------------------------------------------------------

  defp seed_ratings(user, recipes) do
    ratings = [
      {"Lemon Chicken with Onions", "4.5",
       "Bright, cozy and on the table fast. A weeknight favorite."},
      {"Thai Green Curry Chicken", "5", "The lime and cilantro at the end make it."},
      {"Shakshuka", "4", "Great for a slow breakfast with plenty of bread."},
      {"Lemon Yogurt Cake", "4.5", "Light crumb and just enough lemon."}
    ]

    yesterday = Date.add(Date.utc_today(), -1) |> Date.to_iso8601()

    Enum.each(ratings, fn {title, rating, comment} ->
      recipe = Map.fetch!(recipes, title)

      case Recipes.rate_recipe(recipe, user, %{
             "rating" => rating,
             "comment" => comment,
             "eaten_on" => yesterday
           }) do
        {:ok, _} -> :ok
        {:error, reason} -> raise "rating #{title} failed: #{inspect(reason)}"
      end
    end)
  end

  defp seed_cookbooks(user, recipes) do
    {:ok, weeknight} =
      Cookbooks.create_cookbook(
        %{
          title: "Weeknight Favorites",
          slug: "weeknight-favorites",
          author: "Logan",
          public: true,
          image_url: @cookbook_covers["weeknight-favorites"],
          description: """
          **Weeknight favorites** are the meals that reliably make it onto the table after work.

          - Mostly one-pan dinners
          - Built from pantry staples
          - Ready in about 30 minutes
          """
        },
        user
      )

    {:ok, intro} =
      Cookbooks.create_chapter(weeknight, %{
        title: "How to use this book",
        description: """
        ## A note on weeknights

        These are the dishes we cook when the day has been long and everyone is hungry. Pair a main with one of the sides at the back, or double a recipe and plan the leftovers for tomorrow.

        | If you have... | Try... |
        | --- | --- |
        | 30 minutes | Lemon Chicken with Onions |
        | A pantry raid | Spaghetti Aglio e Olio |
        | Something cozy | Hearty Lentil Soup |
        """
      })

    {:ok, dinner_chapter} =
      Cookbooks.create_chapter(weeknight, %{
        title: "30-Minute Dinners",
        description: "**Fast, satisfying mains** for the middle of the week."
      })

    {:ok, cozy_chapter} =
      Cookbooks.create_chapter(weeknight, %{
        title: "Cozy Bowls & Soups",
        description: "Dishes with a little simmer time and plenty of leftovers."
      })

    {:ok, sides_chapter} =
      Cookbooks.create_chapter(weeknight, %{
        title: "Sides & Table",
        description: "Simple vegetables, grains and salads to round out a plate."
      })

    add_cookbook_recipes(weeknight, dinner_chapter, recipes, [
      "Lemon Chicken with Onions",
      "Spaghetti Aglio e Olio",
      "Thai Green Curry Chicken",
      "Miso Glazed Salmon",
      "Vegetable Fried Rice"
    ])

    add_cookbook_recipes(weeknight, cozy_chapter, recipes, [
      "Chickpea Curry",
      "Hearty Lentil Soup",
      "Mushroom Risotto",
      "Chicken Shawarma Bowls",
      "Beef & Broccoli Stir-Fry"
    ])

    add_cookbook_recipes(weeknight, sides_chapter, recipes, [
      "Herb Potato Salad",
      "Garlic Roasted Broccoli",
      "Coconut Rice",
      "Cabbage and Carrot Slaw",
      "Hummus with Cucumber"
    ])

    _ = intro

    {:ok, shelf} =
      Cookbooks.create_cookbook(
        %{
          title: "Recipes from Our Shelf",
          slug: "recipes-from-our-shelf",
          author: "Logan",
          public: false,
          image_url: @cookbook_covers["recipes-from-our-shelf"],
          description: """
          Recipes collected from the cookbooks we actually own, plus the weekend projects we keep coming back to.

          *Private household collection - edit or publish when ready.*
          """
        },
        user
      )

    {:ok, projects} =
      Cookbooks.create_chapter(shelf, %{
        title: "Sunday Projects",
        description: "Longer cooks for a slow afternoon, with leftovers worth planning for."
      })

    {:ok, breakfasts} =
      Cookbooks.create_chapter(shelf, %{
        title: "Weekday Breakfasts",
        description: "Slow morning favorites and quick weekday bites."
      })

    add_cookbook_recipes(shelf, projects, recipes, [
      "Pork Carnitas Tacos",
      "Baked Eggplant Parmesan",
      "Beef and Bean Chili",
      "Honey Garlic Pork Chops",
      "Coconut Chickpea & Spinach Stew",
      "Lemon Yogurt Cake"
    ])

    add_cookbook_recipes(shelf, breakfasts, recipes, [
      "Overnight Oats with Berries",
      "Shakshuka",
      "Avocado Toast with Egg",
      "Banana Oat Pancakes",
      "Spinach and Feta Omelette",
      "Greek Yogurt Parfait",
      "Breakfast Burritos",
      "Chia Seed Pudding"
    ])
  end

  defp add_cookbook_recipes(cookbook, chapter, recipes, titles) do
    Enum.each(titles, fn title ->
      recipe = Map.fetch!(recipes, title)
      {:ok, _membership} = Cookbooks.add_recipe(cookbook, recipe.id, chapter.id)
    end)
  end

  defp configure_profile(user) do
    {:ok, profile} = Planning.ensure_profile(user)

    availability = Map.new(Week.days(), fn day -> {day, ["breakfast", "lunch", "dinner"]} end)

    budgets = %{
      "mon" => 60,
      "tue" => 60,
      "wed" => 45,
      "thu" => 60,
      "fri" => 45,
      "sat" => 90,
      "sun" => 120
    }

    {:ok, profile} =
      Planning.update_profile(profile, %{
        skill_level: 3,
        availability: availability,
        time_budget_minutes: budgets,
        leftover_preference: :eat_leftovers,
        goals_opt_in: true,
        goal: :maintain,
        target_kcal: 2200,
        target_protein_g: 140,
        target_carbs_g: 260,
        target_fat_g: 75
      })

    {:ok, _} =
      Planning.upsert_fallback_meal(profile, :breakfast, %{
        name: "Greek yogurt & berries",
        kcal: 320,
        protein_g: 22,
        carbs_g: 38,
        fat_g: 9,
        enabled: true
      })

    {:ok, _} =
      Planning.upsert_fallback_meal(profile, :lunch, %{
        name: "Leftovers",
        kcal: 550,
        protein_g: 30,
        carbs_g: 55,
        fat_g: 22,
        enabled: true
      })

    {:ok, _} =
      Planning.upsert_fallback_meal(profile, :snacks, %{
        name: "Hummus & cucumber",
        kcal: 180,
        protein_g: 7,
        carbs_g: 20,
        fat_g: 8,
        enabled: true
      })

    Enum.each(Week.slot_types(), fn meal_type ->
      {:ok, _} =
        Planning.upsert_variety_tunables(profile, meal_type, Profile.tunable_defaults(meal_type))
    end)
  end

  defp seed_plan(user, plan, recipes) do
    breakfast_titles = [
      "Greek Yogurt Parfait",
      "Spinach and Feta Omelette",
      "Avocado Toast with Egg"
    ]

    dinner_titles = [
      "Lemon Chicken with Onions",
      "Spaghetti Aglio e Olio",
      "Miso Glazed Salmon",
      "Honey Garlic Pork Chops"
    ]

    slots =
      Repo.all(
        from s in Slot,
          where: s.week_plan_id == ^plan.id,
          order_by: [asc: s.date, asc: s.slot_type]
      )

    breakfast_slots = Enum.filter(slots, &(&1.slot_type == :breakfast and &1.user_id == user.id))
    dinner_slots = Enum.filter(slots, &(&1.slot_type == :dinner and &1.user_id == user.id))
    lunch_slots = Enum.filter(slots, &(&1.slot_type == :lunch and &1.user_id == user.id))

    dinner_by_date =
      Enum.with_index(dinner_slots)
      |> Enum.map(fn {slot, index} ->
        recipe = Map.fetch!(recipes, Enum.at(dinner_titles, rem(index, length(dinner_titles))))

        {:ok, updated} =
          WeekPlans.update_slot(slot, %{
            source: :planned,
            recipe_id: recipe.id,
            cook_user_id: user.id,
            batch_size: 1
          })

        {updated.date, updated}
      end)
      |> Map.new()

    Enum.with_index(breakfast_slots)
    |> Enum.each(fn {slot, index} ->
      recipe =
        Map.fetch!(recipes, Enum.at(breakfast_titles, rem(index, length(breakfast_titles))))

      {:ok, _updated} =
        WeekPlans.update_slot(slot, %{
          source: :planned,
          recipe_id: recipe.id,
          cook_user_id: user.id,
          batch_size: 1
        })
    end)

    Enum.each(lunch_slots, fn slot ->
      case Map.get(dinner_by_date, Date.add(slot.date, -1)) do
        nil ->
          {:ok, _updated} = WeekPlans.update_slot(slot, %{source: :skip})

        producer ->
          {:ok, _updated} =
            WeekPlans.update_slot(slot, %{
              source: :leftover,
              leftover_of_slot_id: producer.id,
              recipe_id: nil,
              cook_user_id: nil,
              batch_size: 1
            })
      end
    end)
  end

  defp seed_manual_items(user) do
    items = [
      {"milk", "1", "carton", "cold"},
      {"eggs", "1", "carton", "cold"},
      {"coffee beans", "1", "bag", "dry_goods"},
      {"dish soap", "1", "bottle", "misc"},
      {"paper towels", "2", "roll", "misc"},
      {"olive oil", "1", "bottle", "dry_goods"}
    ]

    for {name, qty, unit, category} <- items do
      {:ok, _item} =
        ShoppingList.add_item(
          %{name: name, quantity: qty, unit: unit, category: category},
          user
        )
    end
  end

  defp verify!(recipes, plan) do
    unresolved =
      Repo.all(
        from ri in RecipeIngredient,
          where: is_nil(ri.ingredient_id),
          select: {ri.recipe_id, ri.raw_text}
      )

    if unresolved != [] do
      raise "unresolved recipe ingredient lines: #{inspect(unresolved, limit: :infinity)}"
    end

    pending = Ingredients.list_pending_review()

    if pending != [],
      do:
        raise(
          "pending review ingredients created: #{inspect(Enum.map(pending, & &1.canonical_name))}"
        )

    missing_images =
      Enum.reject(Map.values(recipes), &(is_binary(&1.image_url) and &1.image_url != ""))

    if missing_images != [],
      do: raise("recipes without image_url: #{inspect(Enum.map(missing_images, & &1.title))}")

    IO.puts(
      "Recipes by role: #{inspect(Enum.frequencies(Map.values(recipes) |> Enum.map(& &1.role)))}"
    )

    IO.puts("Planned slots in current week: #{length(plan.slots)}")
  end
end

Mise.DemoSeed.run()

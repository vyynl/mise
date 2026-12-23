defmodule Mise.Recipes.CookTimersTest do
  use ExUnit.Case, async: true

  alias Mise.Recipes.{CookTimers, Instructions}

  test "extracts recipe timings and step durations" do
    recipe = %{prep_minutes: 15, cook_minutes: 30}

    sections =
      Instructions.parse("""
      Soup:
      1. Simmer for 10 minutes.
      2. Rest for 2-3 minutes.
      """)

    suggestions = CookTimers.suggestions(recipe, sections)

    assert Enum.any?(suggestions, &(&1.label == "Prep time" and &1.seconds == 900))
    assert Enum.any?(suggestions, &(&1.label == "Cook time" and &1.seconds == 1800))
    assert Enum.any?(suggestions, &(&1.seconds == 600 and &1.label =~ "10 minutes"))
    assert Enum.any?(suggestions, &(&1.seconds == 180 and &1.label =~ "2-3 minutes"))
  end

  test "handles seconds, ranges and skips text without timers" do
    assert CookTimers.extract_durations("Cook for 30 seconds, then wait 1 to 2 hours.") == [
             {"30 seconds", 30},
             {"1 to 2 hours", 7200}
           ]

    assert [] = CookTimers.extract_durations("Season with salt.")
  end
end

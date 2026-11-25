defmodule Mise.Planner.AssumedIntakeTest do
  use ExUnit.Case, async: true

  alias Mise.Planner.AssumedIntake

  @shake %{
    name: "Shake",
    kcal: 400,
    protein_g: 30,
    carbs_g: 20,
    fat_g: 10,
    enabled: true
  }

  test "counts every unplanned core meal" do
    result = AssumedIntake.for_day([:lunch], %{breakfast: @shake, dinner: @shake, snacks: @shake})

    assert result.assumed == [:breakfast, :dinner, :snacks]
    assert result.macros.kcal == 1200
    assert result.macros.protein_g == 90
  end

  test "a planned breakfast is never double-counted" do
    result = AssumedIntake.for_day([:breakfast, :lunch], %{breakfast: @shake})

    assert result.assumed == []
    assert result.macros.kcal == 0
  end

  test "a planned snack replaces the snacks buffer" do
    result = AssumedIntake.for_day([:snack], %{snacks: @shake})

    assert result.assumed == []
    assert result.macros.kcal == 0
  end

  test "disabled and incomplete rows are ignored" do
    result =
      AssumedIntake.for_day([], %{
        breakfast: %{@shake | enabled: false},
        lunch: %{@shake | kcal: nil},
        dinner: %{@shake | protein_g: nil}
      })

    assert result.assumed == []
    assert result.macros.kcal == 0
  end

  test "decimal storage values are read without floats leaking into storage" do
    row = %{
      kcal: Decimal.new("255"),
      protein_g: Decimal.new("35"),
      carbs_g: Decimal.new("12"),
      fat_g: Decimal.new("7"),
      enabled: true
    }

    assert %{macros: %{kcal: 255.0, protein_g: 35.0}} =
             AssumedIntake.for_day([], %{breakfast: row})
  end
end

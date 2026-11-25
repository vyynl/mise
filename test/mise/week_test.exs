defmodule Mise.WeekTest do
  use ExUnit.Case, async: true

  alias Mise.Week

  test "weeks start on Sunday and run sun through sat" do
    assert Week.days() == ~w(sun mon tue wed thu fri sat)
    assert Week.start(~D[2026-11-25]) == ~D[2026-11-22]
    assert Week.start(~D[2026-11-22]) == ~D[2026-11-22]
    assert Week.start?(~D[2026-11-22])
    refute Week.start?(~D[2026-11-23])
  end

  test "weekday keys and dates follow the Sunday-first order" do
    assert Week.weekday_key(~D[2026-11-22]) == "sun"
    assert Week.weekday_key(~D[2026-11-23]) == "mon"
    assert Week.weekday_key(~D[2026-11-28]) == "sat"

    start = ~D[2026-11-22]
    assert Week.date_for(start, "sun") == ~D[2026-11-22]
    assert Week.date_for(start, "mon") == ~D[2026-11-23]
    assert Week.date_for(start, "sat") == ~D[2026-11-28]

    assert Week.dates(start) ==
             Enum.map(~w(sun mon tue wed thu fri sat), &Week.date_for(start, &1))
  end

  test "within_week? is inclusive and rejects the following Sunday" do
    start = ~D[2026-11-22]

    assert Week.within_week?(start, start)
    assert Week.within_week?(start, ~D[2026-11-28])
    refute Week.within_week?(start, ~D[2026-11-21])
    refute Week.within_week?(start, ~D[2026-11-29])
  end
end

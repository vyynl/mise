defmodule Mise.Planning.CuisineCapsTest do
  use ExUnit.Case, async: true

  alias Mise.Planning.CuisineCaps

  test "parses and formats crisp form text" do
    assert CuisineCaps.parse("Thai: 2, Indian: 1") == {:ok, %{"Thai" => 2, "Indian" => 1}}
    assert CuisineCaps.parse("Thai: 0\nFrench: 3") == {:ok, %{"Thai" => 0, "French" => 3}}
    assert CuisineCaps.parse(" Thai : 2, ") == {:ok, %{"Thai" => 2}}
    assert CuisineCaps.parse("") == {:ok, %{}}

    assert CuisineCaps.parse("nonsense") == :error
    assert CuisineCaps.parse("Thai: many") == :error
    assert CuisineCaps.parse("Thai: 100") == :error
    assert CuisineCaps.parse(": 2") == :error
    assert CuisineCaps.parse(123) == :error

    assert CuisineCaps.format(%{"Thai" => 2, "Indian" => 1}) == "Indian: 1, Thai: 2"
    assert CuisineCaps.format(nil) == ""
    assert CuisineCaps.format(123) == ""
  end

  test "casts and dumps maps with normalization and bounds" do
    assert CuisineCaps.cast(nil) == {:ok, %{}}
    assert CuisineCaps.cast(%{"Thai" => "2"}) == {:ok, %{"Thai" => 2}}
    assert CuisineCaps.cast(%{thai: 1}) == {:ok, %{"thai" => 1}}
    assert CuisineCaps.cast("Thai: 2") == {:ok, %{"Thai" => 2}}
    assert CuisineCaps.cast(123) == :error
    assert CuisineCaps.cast(%{"Thai" => 100}) == :error
    assert CuisineCaps.cast(%{"Thai" => "abc"}) == :error
    assert CuisineCaps.cast(%{"  " => 1}) == :error
    assert CuisineCaps.cast(%{String.duplicate("a", 61) => 1}) == :error
    assert CuisineCaps.cast(%{1 => 2}) == :error

    assert CuisineCaps.dump(nil) == {:ok, "{}"}
    assert CuisineCaps.dump(%{"Thai" => 2}) == {:ok, ~s({"Thai":2})}
    assert CuisineCaps.dump(%{"Thai" => 100}) == :error
    assert CuisineCaps.dump(123) == :error
  end

  test "loads stored JSON and tolerates bad values" do
    assert CuisineCaps.load(~s({"Thai":2})) == {:ok, %{"Thai" => 2}}
    assert CuisineCaps.load(~s({"Thai":100})) == {:ok, %{}}
    assert CuisineCaps.load("not json") == {:ok, %{}}
    assert CuisineCaps.load(nil) == {:ok, %{}}
    assert CuisineCaps.load(123) == {:ok, %{}}
  end

  test "looks up caps case-insensitively" do
    caps = %{"Thai" => 2, "Indian" => 0}

    assert CuisineCaps.cap_for(caps, " thai ") == 2
    assert CuisineCaps.cap_for(caps, "Indian") == 0
    assert CuisineCaps.cap_for(caps, "Mexican") == nil
    assert CuisineCaps.cap_for(nil, "Thai") == nil
    assert CuisineCaps.cap_for(caps, nil) == nil
  end
end

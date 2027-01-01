defmodule MiseWeb.RatingStateTest do
  use ExUnit.Case, async: true

  alias MiseWeb.RatingState

  defp socket(assigns \\ %{}) do
    %Phoenix.LiveView.Socket{
      assigns: Map.merge(%{__changed__: %{}, rating_errors: [], selected_rating: nil}, assigns)
    }
  end

  test "parses half-star form values" do
    assert RatingState.parse_rating_value("4.5") == {:ok, 4.5}
    assert RatingState.parse_rating_value(" 3 ") == {:ok, 3.0}
    assert RatingState.parse_rating_value(2.5) == {:ok, 2.5}
    assert RatingState.parse_rating_value(3) == {:ok, 3.0}
    assert RatingState.parse_rating_value("0.4") == :error
    assert RatingState.parse_rating_value("2.3") == :error
    assert RatingState.parse_rating_value("5.5") == :error
    assert RatingState.parse_rating_value("abc") == :error
    assert RatingState.parse_rating_value(nil) == :error
    assert RatingState.parse_rating_number(nil) == nil
  end

  test "converts and formats stored ratings" do
    assert RatingState.rating_number(nil) == nil
    assert RatingState.rating_number(Decimal.new("4.5")) == 4.5
    assert RatingState.rating_number(4) == 4.0
    assert RatingState.rating_number("3.5") == 3.5
    assert RatingState.rating_number("bad") == nil

    assert RatingState.format_rating(nil) == "Not rated"
    assert RatingState.format_rating(4.5) == "4.5"
    assert RatingState.format_rating(4) == "4"
    assert RatingState.format_rating("bad") == "Not rated"
  end

  test "formats counts, dates and changeset errors" do
    assert RatingState.rating_count_text(0) == "No ratings"
    assert RatingState.rating_count_text(1) == "1 rating"
    assert RatingState.rating_count_text(3) == "3 ratings"

    assert RatingState.format_date(nil) == nil
    assert RatingState.format_date(~D[2026-12-31]) == "31 Dec 2026"

    changeset =
      %Ecto.Changeset{data: %Mise.Recipes.Recipe{}}
      |> Ecto.Changeset.add_error(:rating, "must be a half-star value")

    assert RatingState.error_messages(changeset) == ["rating must be a half-star value"]
  end

  test "select and change update form state and ignore invalid values" do
    sock = socket()
    assert RatingState.select(sock, "4.5").assigns.selected_rating == 4.5
    assert RatingState.select(sock, "nonsense") == sock

    updated =
      RatingState.change(sock, %{
        "comment" => "nice",
        "eaten_on" => "2026-12-30",
        "rating" => "3.5"
      })

    assert updated.assigns.selected_rating == 3.5
    assert updated.assigns.rating_comment == "nice"
    assert updated.assigns.rating_date == "2026-12-30"
    assert updated.assigns.rating_errors == []

    keeps = RatingState.change(socket(%{rating_date: "2026-12-31", rating_errors: ["x"]}), %{})
    assert keeps.assigns.selected_rating == nil
    assert keeps.assigns.rating_date == "2026-12-31"
    assert keeps.assigns.rating_errors == []
  end

  test "reload and save report missing state without a recipe" do
    sock = socket(%{recipe: nil})
    assert RatingState.reload(sock) == sock

    assert RatingState.save(sock, %Mise.Accounts.User{}, %{"rating" => "4"}) ==
             {:error, sock, :missing_recipe}

    assert RatingState.delete(sock, %Mise.Accounts.User{}, "not-an-id") ==
             {:error, sock, :invalid_id}
  end
end

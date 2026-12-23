defmodule MiseWeb.RatingState do
  @moduledoc """
  Shared rating state and formatting for the signed-in recipe and cook views.

  The recipe drawer and the cook-page rating section read and render the same
  household ratings. This module owns loading those assigns, parsing half-star
  form values, and formatting dates/labels so the two LiveViews stay in step.
  Callers still authorize every event before calling `save/3` or `delete/3`.
  """

  import Phoenix.Component, only: [assign: 2, assign: 3]

  alias Mise.Accounts
  alias Mise.Recipes
  alias Mise.Recipes.Recipe

  @doc "Initial rating assigns for a new LiveView."
  def default_assigns(socket) do
    socket
    |> assign(:ratings, [])
    |> assign(:users_by_id, %{})
    |> assign(:rating_summary, empty_summary())
    |> assign(:my_rating, nil)
    |> assign(:selected_rating, nil)
    |> assign(:rating_comment, "")
    |> assign(:rating_date, Date.to_iso8601(Date.utc_today()))
    |> assign(:rating_errors, [])
    |> assign(:can_delete_rating, false)
  end

  @doc "Loads rating display state for `recipe` into `socket`."
  def load(socket, %Recipe{} = recipe) do
    user = socket.assigns.current_user
    ratings = Recipes.list_ratings(recipe.id)
    users_by_id = Map.new(Accounts.list_users(), &{&1.id, &1})
    my_rating = Enum.find(ratings, &(&1.user_id == user.id))

    rating_date =
      case my_rating do
        %{rating_date: %Date{} = date} -> date
        _other -> Date.utc_today()
      end

    socket
    |> assign(:ratings, ratings)
    |> assign(:users_by_id, users_by_id)
    |> assign(:rating_summary, Recipes.rating_summary(recipe.id))
    |> assign(:my_rating, my_rating)
    |> assign(:selected_rating, my_rating && rating_number(my_rating.rating))
    |> assign(:rating_comment, (my_rating && my_rating.comment) || "")
    |> assign(:rating_date, Date.to_iso8601(rating_date))
    |> assign(:rating_errors, [])
    |> assign(:can_delete_rating, Accounts.admin?(user) or recipe.created_by == user.id)
  end

  @doc "Selects a half-star rating in the form state."
  def select(socket, value) do
    case parse_rating_value(value) do
      {:ok, rating} -> assign(socket, selected_rating: rating, rating_errors: [])
      :error -> socket
    end
  end

  @doc "Updates draft rating fields from a form change event."
  def change(socket, params) when is_map(params) do
    socket =
      socket
      |> assign(:rating_comment, params["comment"] || "")
      |> assign(:rating_date, params["eaten_on"] || socket.assigns.rating_date)

    socket =
      case parse_rating_value(params["rating"]) do
        {:ok, rating} -> assign(socket, :selected_rating, rating)
        :error -> socket
      end

    assign(socket, :rating_errors, [])
  end

  @doc """
  Saves the draft rating through `Mise.Recipes.rate_recipe/3`.

  Returns `{:ok, socket}` reloaded from the database, or `{:error, socket,
  reason}` with `:changeset` or `:missing_recipe`.
  """
  def save(socket, user, params) when is_map(params) do
    case socket.assigns.recipe do
      %Recipe{} = recipe ->
        attrs = Map.take(params, ["rating", "comment", "eaten_on"])

        case Recipes.rate_recipe(recipe, user, attrs) do
          {:ok, _rating} ->
            {:ok, load(socket, recipe)}

          {:error, %Ecto.Changeset{} = changeset} ->
            {:error, save_failure_socket(socket, params, changeset), :changeset}
        end

      _other ->
        {:error, socket, :missing_recipe}
    end
  end

  @doc """
  Deletes a rating through `Mise.Recipes.delete_rating/2`.

  Returns `{:ok, socket}` reloaded from the database or `{:error, socket,
  reason}` where `reason` is `:not_found`, `:forbidden`, or another error.
  """
  def delete(socket, user, id) do
    with {:ok, rating_id} <- parse_id(id),
         {:ok, _deleted} <- Recipes.delete_rating(rating_id, user) do
      {:ok, reload(socket)}
    else
      :error -> {:error, socket, :invalid_id}
      {:error, :not_found} -> {:error, reload(socket), :not_found}
      {:error, reason} -> {:error, socket, reason}
    end
  end

  @doc "Reloads rating state for the socket's current recipe."
  def reload(socket) do
    case socket.assigns.recipe do
      %Recipe{} = recipe -> load(socket, recipe)
      _other -> socket
    end
  end

  @doc "Parses a rating form value into a half-step float or returns `:error`."
  def parse_rating_value(value) do
    case parse_rating_number(value) do
      nil -> :error
      rating -> {:ok, rating}
    end
  end

  def parse_rating_number(value) when is_binary(value) do
    case Float.parse(String.trim(value)) do
      {number, ""} -> normalize_rating_number(number)
      _error -> nil
    end
  end

  def parse_rating_number(value) when is_number(value),
    do: normalize_rating_number(value * 1.0)

  def parse_rating_number(_value), do: nil

  @doc "Converts a stored decimal/string/numeric rating to a float or nil."
  def rating_number(nil), do: nil
  def rating_number(%Decimal{} = value), do: Decimal.to_float(value)
  def rating_number(value) when is_number(value), do: value * 1.0
  def rating_number(value), do: parse_rating_number(value)

  @doc "Formats a rating as a compact label (`4.5` or `Not rated`)."
  def format_rating(nil), do: "Not rated"

  def format_rating(rating) do
    case rating_number(rating) do
      nil ->
        "Not rated"

      value ->
        if value == trunc(value) do
          Integer.to_string(trunc(value))
        else
          :erlang.float_to_binary(value, decimals: 1)
        end
    end
  end

  @doc "Count label for the rating summary."
  def rating_count_text(0), do: "No ratings"
  def rating_count_text(1), do: "1 rating"
  def rating_count_text(count), do: "#{count} ratings"

  @doc "Formats a date for rating rows and summary lines."
  def format_date(nil), do: nil
  def format_date(%Date{} = date), do: Calendar.strftime(date, "%d %b %Y")

  @doc "Formats Ecto changeset errors for inline rating feedback."
  def error_messages(%Ecto.Changeset{} = changeset) do
    Enum.map(changeset.errors, fn {field, {message, _opts}} -> "#{field} #{message}" end)
  end

  defp normalize_rating_number(number) when number >= 0.5 and number <= 5 do
    doubled = number * 2

    if abs(doubled - Float.round(doubled)) < 0.0001 do
      Float.round(number, 1)
    end
  end

  defp normalize_rating_number(_number), do: nil

  defp save_failure_socket(socket, params, changeset) do
    socket
    |> assign(:selected_rating, parse_rating_number(params["rating"]))
    |> assign(:rating_comment, params["comment"] || "")
    |> assign(:rating_date, params["eaten_on"] || socket.assigns.rating_date)
    |> assign(:rating_errors, error_messages(changeset))
  end

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {value, ""} when value > 0 -> {:ok, value}
      _other -> :error
    end
  end

  defp parse_id(id) when is_integer(id) and id > 0, do: {:ok, id}
  defp parse_id(_id), do: :error

  defp empty_summary do
    %{average: nil, count: 0, comment_count: 0, praise_count: 0, comments: []}
  end
end

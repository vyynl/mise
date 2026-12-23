defmodule Mise.Schedule.Block do
  @moduledoc """
  One manually entered calendar block.

  A block starts on `date` and either occurs once (`repeat_weeks: 0`) or repeats
  every N weeks on that same weekday, optionally ending on `ends_on`. Timed
  blocks require a start and end time; all-day blocks ignore the time fields.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @repeat_options [
    {0, "Does not repeat"},
    {1, "Every week"},
    {2, "Every 2 weeks"},
    {3, "Every 3 weeks"},
    {4, "Every 4 weeks"}
  ]

  schema "schedule_blocks" do
    field :title, :string
    field :date, :date
    field :all_day, :boolean, default: false
    field :starts_at, :time
    field :ends_at, :time
    field :repeat_weeks, :integer, default: 0
    field :ends_on, :date

    belongs_to :user, Mise.Accounts.User

    timestamps(type: :utc_datetime)
  end

  def changeset(block, attrs) do
    attrs = normalize_attrs(attrs)

    block
    |> cast(attrs, [
      :user_id,
      :title,
      :date,
      :all_day,
      :starts_at,
      :ends_at,
      :repeat_weeks,
      :ends_on
    ])
    |> validate_required([:user_id, :title, :date, :all_day, :repeat_weeks])
    |> validate_length(:title, min: 1, max: 120)
    |> validate_number(:repeat_weeks,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 4
    )
    |> validate_times()
    |> validate_ends_on()
    |> foreign_key_constraint(:user_id)
  end

  def repeat_options, do: @repeat_options

  @allowed_keys ~w(user_id title date all_day starts_at ends_at repeat_weeks ends_on)

  defp normalize_attrs(attrs) when is_map(attrs) do
    Enum.reduce(attrs, %{}, fn {key, value}, acc ->
      key = to_string(key)

      cond do
        key not in @allowed_keys ->
          acc

        key in ["starts_at", "ends_at"] ->
          Map.put(acc, key, normalize_time(value))

        key == "ends_on" ->
          Map.put(acc, key, blank_to_nil(value))

        true ->
          Map.put(acc, key, value)
      end
    end)
  end

  defp normalize_attrs(attrs), do: attrs

  defp normalize_time(value) when is_binary(value) do
    cond do
      String.trim(value) == "" ->
        nil

      Regex.match?(~r/^\d{2}:\d{2}$/, String.trim(value)) ->
        String.trim(value) <> ":00"

      true ->
        value
    end
  end

  defp normalize_time(value), do: value

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value) when is_binary(value), do: String.trim(value)
  defp blank_to_nil(value), do: value

  defp validate_times(changeset) do
    if get_field(changeset, :all_day) do
      changeset
      |> put_change(:starts_at, nil)
      |> put_change(:ends_at, nil)
    else
      changeset
      |> validate_required([:starts_at, :ends_at])
      |> validate_end_after_start()
    end
  end

  defp validate_end_after_start(changeset) do
    case {get_field(changeset, :starts_at), get_field(changeset, :ends_at)} do
      {%Time{} = starts_at, %Time{} = ends_at} ->
        if Time.compare(ends_at, starts_at) == :gt do
          changeset
        else
          add_error(changeset, :ends_at, "must be after the start time")
        end

      _other ->
        changeset
    end
  end

  defp validate_ends_on(changeset) do
    case {get_field(changeset, :date), get_field(changeset, :ends_on)} do
      {%Date{} = date, %Date{} = ends_on} ->
        if Date.compare(ends_on, date) == :lt do
          add_error(changeset, :ends_on, "must be on or after the first date")
        else
          changeset
        end

      _other ->
        changeset
    end
  end
end

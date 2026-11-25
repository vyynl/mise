defmodule Mise.ShoppingList.Replay do
  @moduledoc """
  A typed offline shopping operation (`mise-spec.md` §2, "Offline + live co-edit").

  The PWA outbox owns a queue of user actions taken while offline. On reconnect
  it posts them over the LiveView socket; `Mise.ShoppingList.replay_operation/2`
  and `replay_batch/2` are the only functions that apply them. Nothing in a
  controller or LiveView writes around that boundary.

  ## Shape

      %Mise.ShoppingList.Replay{
        op: :add | :check | :update | :delete,
        uuid: "client-generated item UUID",
        fields: %{"name" => "oat milk", ...},
        client_ts: "2026-11-25T10:00:00.000Z"
      }

  `new/1` casts an untrusted map through an `Ecto.Changeset`. The op vocabulary
  is an allowlist (no `String.to_atom/1` on input), the UUID is validated, and
  each op accepts only its own field names. `client_ts` is validated ISO-8601
  metadata: replay applies operations in the order the server receives them and
  does **not** use device clocks to reorder writes.

  ## Field vocabulary

  | Op | Fields | Rule |
  |---|---|---|
  | `add` | `name` (required), `quantity`, `unit`, `category`, `notes`, `display_order` | Idempotent by `uuid`. |
  | `check` | `checked` (required boolean) | Explicit state, never a toggle. |
  | `update` | at least one of the `add` fields | Last-write-wins per supplied field. |
  | `delete` | none | Manual/rolling rows only. |

  A `check` operation carries the state the user chose, not "flip it": replaying
  a toggle twice would flip twice, which is not idempotent. `source`,
  `week_plan_id`, `key`, `uuid` and `checked_by_id` are never accepted from the
  client; the context owns those.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Mise.ShoppingList.Item

  @ops ~w(add check update delete)
  @value_fields ~w(name quantity unit category notes display_order)
  @fields_by_op %{
    "add" => @value_fields,
    "update" => @value_fields,
    "check" => ~w(checked),
    "delete" => []
  }
  @uuid_format ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i
  @max_fields 8
  @max_name 200
  @max_unit 24
  @max_notes 1000

  @primary_key false
  embedded_schema do
    field :op, :string
    field :uuid, :string
    field :fields, :map, default: %{}
    field :client_ts, :string
  end

  @type op :: :add | :check | :update | :delete
  @type t :: %__MODULE__{
          op: op(),
          uuid: String.t(),
          fields: map(),
          client_ts: String.t() | nil
        }

  @doc """
  Validates an untrusted operation map and returns the typed value.

  Returns `{:error, %Ecto.Changeset{}}` for an invalid payload; the changeset's
  messages are safe to log or return to the client (they never echo the input).
  """
  @spec new(map() | t()) :: {:ok, t()} | {:error, Ecto.Changeset.t() | :invalid_operation}
  def new(%__MODULE__{} = operation), do: operation |> Map.from_struct() |> new()

  def new(attrs) when is_map(attrs) do
    attrs = normalize(attrs)

    attrs
    |> changeset()
    |> apply_action(:validate)
    |> case do
      {:ok, operation} -> {:ok, to_operation(operation)}
      {:error, changeset} -> {:error, changeset}
    end
  end

  def new(_attrs), do: {:error, :invalid_operation}

  @doc "Every supervised op, as strings (for docs and tests)."
  def ops, do: @ops

  defp changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:op, :uuid, :fields, :client_ts])
    |> validate_required([:op, :uuid, :fields])
    |> validate_inclusion(:op, @ops)
    |> validate_format(:uuid, @uuid_format, message: "must be a UUID")
    |> validate_length(:client_ts, max: 40)
    |> validate_client_ts()
    |> validate_op_fields()
  end

  defp validate_client_ts(changeset) do
    case get_field(changeset, :client_ts) do
      nil ->
        changeset

      value when is_binary(value) ->
        case DateTime.from_iso8601(value) do
          {:ok, _datetime, _offset} -> changeset
          {:error, _reason} -> add_error(changeset, :client_ts, "must be an ISO-8601 timestamp")
        end

      _other ->
        add_error(changeset, :client_ts, "must be an ISO-8601 timestamp")
    end
  end

  defp validate_op_fields(changeset) do
    case get_field(changeset, :op) do
      op when op in @ops -> validate_fields(changeset, op)
      _unknown -> changeset
    end
  end

  defp validate_fields(changeset, op) do
    fields = get_field(changeset, :fields)
    allowed = Map.fetch!(@fields_by_op, op)

    cond do
      not is_map(fields) ->
        add_error(changeset, :fields, "must be an object")

      map_size(fields) > @max_fields ->
        add_error(changeset, :fields, "has too many fields")

      not Enum.all?(Map.keys(fields), &(&1 in allowed)) ->
        add_error(changeset, :fields, "contains unsupported fields")

      true ->
        validate_values(changeset, op, fields)
    end
  end

  defp validate_values(changeset, "add", fields) do
    changeset
    |> require_name(fields)
    |> validate_common(fields)
  end

  defp validate_values(changeset, "update", fields) do
    if map_size(fields) == 0 do
      add_error(changeset, :fields, "needs at least one field")
    else
      changeset
      |> maybe_require_name(fields)
      |> validate_common(fields)
    end
  end

  defp validate_values(changeset, "check", fields) do
    case Map.fetch(fields, "checked") do
      {:ok, value} when is_boolean(value) -> changeset
      {:ok, _value} -> add_error(changeset, :fields, "checked must be a boolean")
      :error -> add_error(changeset, :fields, "checked is required")
    end
  end

  defp validate_values(changeset, "delete", fields) do
    if map_size(fields) == 0 do
      changeset
    else
      add_error(changeset, :fields, "must be empty for a delete")
    end
  end

  defp require_name(changeset, fields) do
    case Map.fetch(fields, "name") do
      {:ok, name} -> validate_name(changeset, name)
      :error -> add_error(changeset, :fields, "name is required")
    end
  end

  defp maybe_require_name(changeset, fields) do
    case Map.fetch(fields, "name") do
      {:ok, name} -> validate_name(changeset, name)
      :error -> changeset
    end
  end

  defp validate_name(changeset, name) when is_binary(name) do
    trimmed = String.trim(name)

    cond do
      trimmed == "" -> add_error(changeset, :fields, "name cannot be blank")
      String.length(trimmed) > @max_name -> add_error(changeset, :fields, "name is too long")
      true -> changeset
    end
  end

  defp validate_name(changeset, _name), do: add_error(changeset, :fields, "name must be text")

  defp validate_common(changeset, fields) do
    changeset
    |> validate_quantity(fields)
    |> validate_text(fields, "unit", @max_unit)
    |> validate_text(fields, "notes", @max_notes)
    |> validate_category(fields)
    |> validate_display_order(fields)
  end

  defp validate_quantity(changeset, fields) do
    case Map.fetch(fields, "quantity") do
      :error -> changeset
      {:ok, nil} -> changeset
      {:ok, value} -> validate_quantity_value(changeset, value)
    end
  end

  defp validate_quantity_value(changeset, value) do
    case Decimal.cast(value) do
      {:ok, decimal} ->
        cond do
          Decimal.nan?(decimal) or Decimal.inf?(decimal) ->
            add_error(changeset, :fields, "quantity must be a finite number")

          Decimal.compare(decimal, Decimal.new(0)) == :lt ->
            add_error(changeset, :fields, "quantity cannot be negative")

          true ->
            changeset
        end

      :error ->
        add_error(changeset, :fields, "quantity must be a number")
    end
  end

  defp validate_text(changeset, fields, field, max) do
    case Map.fetch(fields, field) do
      :error ->
        changeset

      {:ok, nil} ->
        changeset

      {:ok, value} when is_binary(value) and byte_size(value) <= max ->
        changeset

      {:ok, _value} ->
        add_error(changeset, :fields, "#{field} is invalid")
    end
  end

  defp validate_category(changeset, fields) do
    case Map.fetch(fields, "category") do
      :error ->
        changeset

      {:ok, nil} ->
        changeset

      {:ok, value} when is_binary(value) ->
        if value in Enum.map(Item.categories(), &to_string/1) do
          changeset
        else
          add_error(changeset, :fields, "category is unknown")
        end

      {:ok, _value} ->
        add_error(changeset, :fields, "category is unknown")
    end
  end

  defp validate_display_order(changeset, fields) do
    case Map.fetch(fields, "display_order") do
      :error ->
        changeset

      {:ok, nil} ->
        changeset

      {:ok, value} when is_integer(value) and value >= 0 and value <= 1_000_000 ->
        changeset

      {:ok, _value} ->
        add_error(changeset, :fields, "display_order is invalid")
    end
  end

  defp to_operation(%__MODULE__{} = operation) do
    %{operation | op: op_atom(operation.op), uuid: String.downcase(operation.uuid)}
  end

  defp op_atom("add"), do: :add
  defp op_atom("check"), do: :check
  defp op_atom("update"), do: :update
  defp op_atom("delete"), do: :delete

  defp normalize(attrs) do
    attrs
    |> Map.new(fn {key, value} -> {key_string(key), value} end)
    |> Map.update("op", nil, &op_string/1)
    |> Map.update("fields", %{}, &normalize_fields/1)
  end

  defp key_string(key) when is_binary(key), do: key
  defp key_string(key) when is_atom(key), do: Atom.to_string(key)
  defp key_string(key), do: key

  defp op_string(op) when is_atom(op), do: Atom.to_string(op)
  defp op_string(op), do: op

  defp normalize_fields(fields) when is_map(fields) do
    Map.new(fields, fn {key, value} -> {key_string(key), value} end)
  end

  defp normalize_fields(fields), do: fields
end

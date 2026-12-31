defmodule Mise.Ingredients.UsdaPrefillWorker do
  @moduledoc """
  Idempotently prefills missing macros on a generic pending ingredient from
  USDA FoodData Central by name. The source stays `:generic_pending_review`.
  """

  use Oban.Worker,
    queue: :recipes,
    max_attempts: 3,
    unique: [fields: [:args, :queue], period: 60]

  alias Mise.Ingredients

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"ingredient_id" => id}}) when is_integer(id) do
    case Ingredients.get_ingredient(id) do
      nil ->
        :ok

      ingredient ->
        case Ingredients.prefill_from_usda(ingredient) do
          {:ok, _updated} -> :ok
          {:error, :not_configured} -> :ok
          {:error, :not_found} -> :ok
          {:error, :upstream_error} -> {:error, :upstream_error}
          {:error, reason} when is_atom(reason) -> {:error, reason}
          _other -> :ok
        end
    end
  end

  def perform(_job), do: :ok
end

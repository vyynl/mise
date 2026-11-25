defmodule Mise.ShoppingList.InternalApi do
  @moduledoc """
  Typed boundary for catalog maintenance.

  Merging two ingredients must not leave shopping rows pointing at the removed
  record. The catalog orchestrator calls this inside its transaction; no other
  context writes `shopping_items`.
  """

  import Ecto.Query

  alias Mise.Repo
  alias Mise.ShoppingList.Item

  @doc "Points every shopping row at `to_id` instead of `from_id`."
  def reassign_ingredient(from_id, to_id) do
    Repo.update_all(
      from(i in Item, where: i.ingredient_id == ^from_id),
      set: [ingredient_id: to_id]
    )

    :ok
  end
end

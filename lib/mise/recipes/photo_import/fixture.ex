defmodule Mise.Recipes.PhotoImport.Fixture do
  @moduledoc """
  Offline vision adapter for tests and local development.

  `config :mise, :photo_import_fixture` may hold a payload map or
  `{:error, reason}`. Nothing here touches the network.
  """

  def complete(_image, _content_type, _opts \\ []) do
    case Application.get_env(:mise, :photo_import_fixture) do
      %{} = payload -> {:ok, payload}
      {:error, reason} -> {:error, reason}
      _none -> {:error, :no_fixture}
    end
  end
end

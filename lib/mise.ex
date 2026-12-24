defmodule Mise do
  @moduledoc """
  Mise keeps the contexts that define your domain
  and business logic.

  Contexts are also responsible for managing your data, regardless
  if it comes from the database, an API or others.
  """

  @doc "True when the isolated demo sign-in and seed helper are enabled."
  def demo_mode?, do: Application.get_env(:mise, :demo_mode, false)
end

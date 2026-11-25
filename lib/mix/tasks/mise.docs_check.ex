defmodule Mix.Tasks.Mise.DocsCheck do
  @shortdoc "Checks required docs, relative links and shipped TODO/FIXME"

  @moduledoc """
  Runs the documentation gate from `mise-spec.md` §9.

      mix mise.docs_check
  """

  use Mix.Task

  @impl true
  def run(_args) do
    case Mise.DocsCheck.run() do
      :ok ->
        Mix.shell().info("docs check: ok")

      {:error, errors} ->
        Enum.each(errors, fn error -> Mix.shell().error(error) end)
        Mix.raise("docs check failed with #{length(errors)} issue(s)")
    end
  end
end

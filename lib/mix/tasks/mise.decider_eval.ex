defmodule Mix.Tasks.Mise.DeciderEval do
  @shortdoc "Evaluate Perplexity Decider routing against realistic messages and recipes"
  @moduledoc """
  Runs the calibration harness and prints rule vs Decider agreement. Uses the
  configured OpenRouter Decider connection when a key is present; otherwise
  reports rule and deterministic fallback coverage with the decider unavailable.
  Pass `--model <openrouter-slug>` to compare Flash with the normal model.
  """

  use Mix.Task

  alias Mise.Llm.DeciderEval

  @impl Mix.Task
  def run(args) do
    {opts, _rest, _invalid} = OptionParser.parse(args, strict: [model: :string])
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:mise)
    _ = Ecto.Migrator.with_repo(Mise.Repo, fn _repo -> :ok end)

    report = DeciderEval.run(Keyword.take(opts, [:model]))
    DeciderEval.print_report(report)
    :ok
  end
end

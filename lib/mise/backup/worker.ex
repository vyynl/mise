defmodule Mise.Backup.Worker do
  @moduledoc """
  Nightly snapshot job (`mise-spec.md` §7 item 10).

  Scheduled by `Oban.Plugins.Cron` at 03:00 UTC. Failures return `{:error, _}`
  so Oban retries; the snapshot itself is idempotent and writes a new file each
  attempt. The operator still owns off-volume durability (ADR 0013).
  """

  use Oban.Worker,
    queue: :maintenance,
    max_attempts: 3,
    unique: [period: 60 * 60 * 23]

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    case Mise.Backup.run() do
      {:ok, %{path: path}} ->
        Logger.info("nightly backup complete: #{path}")
        :ok

      {:error, reason} ->
        Logger.error("nightly backup failed: #{inspect(reason)}")
        {:error, reason}
    end
  end
end

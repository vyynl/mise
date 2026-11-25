defmodule Mise.Backup do
  @moduledoc """
  Nightly SQLite snapshots for a single-container deployment
  (`mise-spec.md` §2, §7 item 10).

  A backup is a `VACUUM INTO ?` snapshot taken over a direct Exqlite connection.
  That is WAL-safe and consistent while the app keeps serving writes; it does not
  need a maintenance window or a second Ecto repo. The snapshot is verified with
  `PRAGMA integrity_check`, written with mode `0600`, and old snapshots are
  pruned by age (`BACKUP_RETENTION_DAYS`, default 14).

  Files live in `BACKUP_PATH` (default `dirname(database)/backups`). Copying them
  to another volume or host is deliberately not automated: the operator owns
  durable storage. Snapshots contain the full household database, so they are
  as sensitive as the database itself.

  Restore is an offline operation. `restore/2` replaces a target file atomically
  and removes stale `-wal`/`-shm` sidecars; stop the application before pointing
  it at the live database path (`docs/DEPLOYMENT.md`).
  """

  require Logger

  alias Exqlite.Sqlite3

  @prefix "mise-"
  @suffix ".db"
  @default_retention_days 14
  @max_retention_days 3650

  @type result :: %{path: Path.t(), removed: [Path.t()]}

  @doc """
  Writes one verified snapshot and prunes expired ones.

  Options (mainly for tests):

    * `:database` — source SQLite file; defaults to the configured repo path;
    * `:directory` — output directory; defaults to `BACKUP_PATH` or
      `dirname(database)/backups`;
    * `:retention_days` — delete snapshots older than this after a successful
      write; defaults to `BACKUP_RETENTION_DAYS` or 14.
  """
  @spec run(keyword()) :: {:ok, result()} | {:error, term()}
  def run(opts \\ []) do
    database = Keyword.get(opts, :database, database_path())
    directory = Keyword.get(opts, :directory, backup_directory())
    retention_days = Keyword.get(opts, :retention_days, retention_days())
    final = next_path(directory)
    temporary = final <> ".tmp"

    with :ok <- ensure_file(database),
         :ok <- File.mkdir_p(directory),
         :ok <- write_snapshot(database, temporary, final),
         {:ok, removed} <- prune(directory, retention_days) do
      Logger.info("backup written: #{final} (removed #{length(removed)})")
      {:ok, %{path: final, removed: removed}}
    else
      {:error, reason} ->
        _ = File.rm(temporary)
        Logger.error("backup failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  # The snapshot is created under a private temp name, locked down and verified
  # before it gets the discoverable `mise-*.db` name. A crash or a failed check
  # leaves no readable partial in the backup directory.
  defp write_snapshot(database, temporary, final) do
    _ = File.rm(temporary)

    with :ok <- snapshot(database, temporary),
         :ok <- secure(temporary),
         :ok <- verify(temporary) do
      File.rename(temporary, final)
    end
  end

  @doc """
  Restores a verified snapshot into `destination`.

  Stop the application first if `destination` is the live database: the copy is
  atomic, but a running connection holds the old file and WAL. Sidecars next to
  the destination are removed so the restored main file is authoritative.
  """
  @spec restore(Path.t(), Path.t()) :: :ok | {:error, term()}
  def restore(source, destination) do
    with :ok <- ensure_file(source),
         :ok <- verify(source),
         :ok <- File.mkdir_p(Path.dirname(destination)) do
      temporary = destination <> ".restore"

      with :ok <- replace_file(source, temporary, destination) do
        remove_sidecars(destination)
        :ok
      end
    end
  end

  @doc "The configured SQLite database path."
  @spec database_path() :: Path.t()
  def database_path do
    config = Application.get_env(:mise, Mise.Repo, [])

    case Keyword.get(config, :database) do
      nil -> raise "Mise.Repo has no :database configured; cannot back up"
      path -> to_string(path)
    end
  end

  @doc "Where snapshots are written."
  @spec backup_directory() :: Path.t()
  def backup_directory do
    System.get_env("BACKUP_PATH") || Path.join(Path.dirname(database_path()), "backups")
  end

  @doc "Retention window in days, clamped to a sane range."
  @spec retention_days() :: pos_integer()
  def retention_days do
    case Integer.parse(System.get_env("BACKUP_RETENTION_DAYS") || "") do
      {days, ""} when days >= 1 -> min(days, @max_retention_days)
      _other -> @default_retention_days
    end
  end

  # ---------------------------------------------------------------------------
  # Snapshot and verification
  # ---------------------------------------------------------------------------

  defp snapshot(source, destination) do
    case Sqlite3.open(source, mode: :readwrite) do
      {:ok, db} ->
        try do
          # Wait for a writer instead of failing the nightly job immediately.
          _ = Sqlite3.execute(db, "PRAGMA busy_timeout = 5000")
          vacuum_into(db, destination)
        after
          Sqlite3.close(db)
        end

      {:error, reason} ->
        {:error, {:open_failed, reason}}
    end
  end

  defp vacuum_into(db, destination) do
    case Sqlite3.prepare(db, "VACUUM INTO ?") do
      {:ok, statement} ->
        result =
          with :ok <- Sqlite3.bind(statement, [destination]),
               :done <- Sqlite3.step(db, statement) do
            :ok
          end

        _ = Sqlite3.release(db, statement)
        normalize_snapshot(result)

      {:error, reason} ->
        {:error, {:prepare_failed, reason}}
    end
  end

  defp normalize_snapshot(:ok), do: :ok
  defp normalize_snapshot({:error, reason}), do: {:error, {:snapshot_failed, reason}}
  defp normalize_snapshot(other), do: {:error, {:snapshot_failed, other}}

  @doc false
  @spec verify(Path.t()) :: :ok | {:error, term()}
  def verify(path) do
    case Sqlite3.open(path, mode: :readonly) do
      {:ok, db} ->
        try do
          integrity_check(db)
        after
          Sqlite3.close(db)
        end

      {:error, reason} ->
        {:error, {:unreadable, reason}}
    end
  end

  defp integrity_check(db) do
    case Sqlite3.prepare(db, "PRAGMA integrity_check") do
      {:ok, statement} ->
        result =
          case Sqlite3.step(db, statement) do
            {:row, ["ok"]} -> :ok
            {:row, rows} -> {:error, {:integrity_check_failed, rows}}
            {:error, reason} -> {:error, {:integrity_check_failed, reason}}
            other -> {:error, {:integrity_check_failed, other}}
          end

        _ = Sqlite3.release(db, statement)
        result

      {:error, reason} ->
        {:error, {:integrity_check_failed, reason}}
    end
  end

  # ---------------------------------------------------------------------------
  # Retention
  # ---------------------------------------------------------------------------

  defp prune(directory, retention_days) do
    cutoff = System.os_time(:second) - retention_days * 86_400

    removed =
      directory
      |> snapshots()
      |> Enum.filter(&expired?(&1, cutoff))
      |> Enum.flat_map(fn path ->
        if File.rm(path) == :ok, do: [path], else: []
      end)

    sweep_temporary(directory, cutoff)
    {:ok, removed}
  end

  defp snapshots(directory) do
    Path.wildcard(Path.join(directory, @prefix <> "*" <> @suffix))
    |> Enum.sort()
  end

  # A hard kill during VACUUM can leave a `mise-*.db.tmp` copy behind. It is not
  # a valid snapshot (never restored or counted), but it is household data:
  # lock it down immediately and age it out with the normal retention window.
  defp sweep_temporary(directory, cutoff) do
    directory
    |> Path.join(@prefix <> "*.db.tmp")
    |> Path.wildcard()
    |> Enum.each(fn path ->
      case File.stat(path, time: :posix) do
        {:ok, %File.Stat{mtime: mtime}} when mtime < cutoff ->
          File.rm(path)

        {:ok, %File.Stat{mtime: mtime}} ->
          # chmod updates mtime on this platform; restore it so a leftover temp
          # still ages out on schedule instead of resetting its retention clock.
          _ = File.chmod(path, 0o600)
          _ = File.touch(path, mtime)

        {:error, _reason} ->
          :ok
      end
    end)
  end

  defp expired?(path, cutoff) do
    case File.stat(path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime}} -> mtime < cutoff
      {:error, _reason} -> false
    end
  end

  # ---------------------------------------------------------------------------
  # Restore
  # ---------------------------------------------------------------------------

  defp replace_file(source, temporary, destination) do
    _ = File.rm(temporary)

    with :ok <- File.cp(source, temporary),
         :ok <- File.chmod(temporary, 0o600),
         :ok <- File.rename(temporary, destination) do
      :ok
    else
      {:error, reason} ->
        _ = File.rm(temporary)
        {:error, reason}
    end
  end

  defp remove_sidecars(destination) do
    Enum.each([destination <> "-wal", destination <> "-shm"], fn sidecar ->
      _ = File.rm(sidecar)
    end)
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp ensure_file(path) do
    if File.regular?(path), do: :ok, else: {:error, {:not_found, path}}
  end

  # A snapshot contains the whole household. Never leave one readable by other
  # users just because the process umask allowed it.
  defp secure(path) do
    case File.chmod(path, 0o600) do
      :ok ->
        :ok

      {:error, reason} ->
        _ = File.rm(path)
        {:error, {:chmod_failed, reason}}
    end
  end

  defp next_path(directory) do
    stamp = DateTime.utc_now() |> Calendar.strftime("%Y%m%dT%H%M%SZ")
    unique = System.unique_integer([:positive])
    Path.join(directory, "#{@prefix}#{stamp}-#{unique}#{@suffix}")
  end
end

defmodule Mise.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  @app :mise

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  Provisions the first administrator and prints a one-time setup link.

  Usable from a container without Mix:

      /app/bin/create-admin

  with `MISE_ADMIN_EMAIL` (and optional `MISE_ADMIN_NAME`) in the environment.
  """
  def create_admin(email \\ nil, name \\ "Administrator") do
    load_app()

    {:ok, :ok, _apps} =
      Ecto.Migrator.with_repo(Mise.Repo, fn _repo ->
        case Mise.Admin.provision(email, name) do
          {:ok, %{user: user, url: url}} ->
            IO.puts("""
            Administrator: #{user.email}
            One-time setup link (expires in 24 hours):
                #{url}
            """)

            :ok

          {:error, reason} ->
            raise "Could not provision administrator: #{inspect(reason)}"
        end
      end)

    :ok
  end

  @doc "Writes one verified snapshot to `BACKUP_PATH`."
  def backup do
    load_app()

    case Mise.Backup.run() do
      {:ok, %{path: path, removed: removed}} ->
        IO.puts("Backup written: #{path} (pruned #{length(removed)})")
        :ok

      {:error, reason} ->
        raise "Backup failed: #{inspect(reason)}"
    end
  end

  @doc """
  Restores a verified snapshot into the configured database path.

  Stop the application first; see `docs/DEPLOYMENT.md`.
  """
  def restore(source) when is_binary(source) do
    load_app()

    case Mise.Backup.restore(source, Mise.Backup.database_path()) do
      :ok ->
        IO.puts("Restored #{source} to #{Mise.Backup.database_path()}")
        :ok

      {:error, reason} ->
        raise "Restore failed: #{inspect(reason)}"
    end
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
  end
end

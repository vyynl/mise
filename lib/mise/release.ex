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
            print_setup_link(user, url)
            :ok

          {:error, reason} ->
            raise "Could not provision administrator: #{inspect(reason)}"
        end
      end)

    :ok
  end

  @doc """
  Runs migrations and, when `MISE_ADMIN_EMAIL` is set and the database has no
  users yet, provisions the first administrator and prints the setup link.

  Called by the release server wrapper on boot so a fresh Compose stack can be
  set up from environment variables without a separate `/app/bin/create-admin`
  step. Existing households are left alone.
  """
  def bootstrap_admin do
    email = System.get_env("MISE_ADMIN_EMAIL") |> blank_to_nil()

    if email do
      name = System.get_env("MISE_ADMIN_NAME") |> blank_to_nil() || "Administrator"
      load_app()

      {:ok, :ok, _apps} =
        Ecto.Migrator.with_repo(Mise.Repo, &bootstrap_in_repo(&1, email, name))
    end

    :ok
  end

  defp bootstrap_in_repo(repo, email, name) do
    Ecto.Migrator.run(repo, :up, all: true)

    if Mise.Accounts.list_users() == [] do
      provision_initial_admin(email, name)
    end

    :ok
  end

  defp provision_initial_admin(email, name) do
    case Mise.Admin.provision(email, name) do
      {:ok, %{user: user, url: url}} ->
        print_setup_link(user, url)

      {:error, reason} ->
        IO.puts(:stderr, "Could not create initial administrator: #{inspect(reason)}")
    end
  end

  defp print_setup_link(user, url) do
    IO.puts("""
    Administrator: #{user.email}
    One-time setup link (expires in 24 hours):
        #{url}
    """)
  end

  defp blank_to_nil(value) when value in [nil, ""], do: nil
  defp blank_to_nil(value), do: String.trim(value)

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

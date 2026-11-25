defmodule Mise.BackupTest do
  use ExUnit.Case, async: false

  alias Exqlite.Sqlite3
  alias Mise.Backup
  alias Mise.Backup.Worker

  setup do
    directory =
      Path.join(System.tmp_dir!(), "mise-backup-test-#{System.unique_integer([:positive])}")

    File.mkdir_p!(directory)
    on_exit(fn -> File.rm_rf(directory) end)

    %{directory: directory, source: Path.join(directory, "source.db")}
  end

  test "writes a verified snapshot with restrictive permissions", %{
    directory: dir,
    source: source
  } do
    create_db(source, ["keep"])

    assert {:ok, %{path: path, removed: []}} =
             Backup.run(database: source, directory: dir, retention_days: 14)

    assert File.regular?(path)
    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600
    assert Backup.verify(path) == :ok
    assert query(path, "SELECT name FROM things") == [["keep"]]
  end

  test "restores a snapshot, drops later writes and removes stale sidecars", %{
    directory: dir,
    source: source
  } do
    create_db(source, ["keep"])
    assert {:ok, %{path: snapshot}} = Backup.run(database: source, directory: dir)
    append(source, "later")

    destination = Path.join(dir, "restored.db")
    File.write!(destination <> "-wal", "stale")
    File.write!(destination <> "-shm", "stale")

    assert :ok = Backup.restore(snapshot, destination)
    assert query(destination, "SELECT name FROM things") == [["keep"]]
    refute File.exists?(destination <> "-wal")
    refute File.exists?(destination <> "-shm")
    assert Bitwise.band(File.stat!(destination).mode, 0o777) == 0o600
  end

  test "prunes snapshots older than the retention window", %{directory: dir, source: source} do
    create_db(source, [])
    old = Path.join(dir, "mise-old.db")
    File.write!(old, "old snapshot")
    old_time = System.os_time(:second) - 40 * 86_400
    File.touch!(old, old_time)

    stale_temp = Path.join(dir, "mise-old.db.tmp")
    File.write!(stale_temp, "partial household copy")
    File.touch!(stale_temp, old_time)

    fresh_temp = Path.join(dir, "mise-fresh.db.tmp")
    File.write!(fresh_temp, "partial household copy")

    assert {:ok, %{removed: removed}} =
             Backup.run(database: source, directory: dir, retention_days: 7)

    assert old in removed
    refute File.exists?(old)
    refute File.exists?(stale_temp)
    assert File.exists?(fresh_temp)
    assert Bitwise.band(File.stat!(fresh_temp).mode, 0o777) == 0o600
    assert [new_snapshot] = Path.wildcard(Path.join(dir, "mise-*.db"))
    assert File.exists?(new_snapshot)
  end

  test "refuses to restore a corrupt snapshot", %{directory: dir} do
    corrupt = Path.join(dir, "corrupt.db")
    File.write!(corrupt, "not a sqlite database")
    destination = Path.join(dir, "destination.db")

    assert {:error, _reason} = Backup.restore(corrupt, destination)
    refute File.exists?(destination)
  end

  test "the nightly worker writes one snapshot" do
    directory =
      Path.join(System.tmp_dir!(), "mise-backup-worker-#{System.unique_integer([:positive])}")

    previous = System.get_env("BACKUP_PATH")
    System.put_env("BACKUP_PATH", directory)
    File.mkdir_p!(directory)

    on_exit(fn ->
      File.rm_rf(directory)

      if previous do
        System.put_env("BACKUP_PATH", previous)
      else
        System.delete_env("BACKUP_PATH")
      end
    end)

    assert :ok = Worker.perform(%Oban.Job{})
    assert [file] = Path.wildcard(Path.join(directory, "mise-*.db"))
    assert Backup.verify(file) == :ok
  end

  # ---------------------------------------------------------------------------
  # Fixtures
  # ---------------------------------------------------------------------------

  defp create_db(path, names) do
    {:ok, db} = Sqlite3.open(path)
    :ok = Sqlite3.execute(db, "CREATE TABLE things (id INTEGER PRIMARY KEY, name TEXT)")
    Enum.each(names, &insert(db, &1))
    Sqlite3.close(db)
  end

  defp append(path, name) do
    {:ok, db} = Sqlite3.open(path)
    insert(db, name)
    Sqlite3.close(db)
  end

  defp insert(db, name) do
    {:ok, statement} = Sqlite3.prepare(db, "INSERT INTO things (name) VALUES (?)")
    :ok = Sqlite3.bind(statement, [name])
    :done = Sqlite3.step(db, statement)
    :ok = Sqlite3.release(db, statement)
  end

  defp query(path, sql) do
    {:ok, db} = Sqlite3.open(path, mode: :readonly)
    {:ok, statement} = Sqlite3.prepare(db, sql)
    rows = collect(db, statement, [])
    :ok = Sqlite3.release(db, statement)
    Sqlite3.close(db)
    rows
  end

  defp collect(db, statement, rows) do
    case Sqlite3.step(db, statement) do
      {:row, row} -> collect(db, statement, [row | rows])
      :done -> Enum.reverse(rows)
    end
  end
end

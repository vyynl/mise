defmodule Mise.ReleaseTest do
  use Mise.DataCase, async: false

  import ExUnit.CaptureIO

  alias Mise.Accounts
  alias Mise.Release

  test "migrate runs the release migration path" do
    assert is_list(Release.migrate())
  end

  test "create_admin provisions an administrator and prints a setup link" do
    output =
      capture_io(fn ->
        assert :ok = Release.create_admin("release-admin@example.com", "Release Admin")
      end)

    assert output =~ "One-time setup link"
    assert Accounts.get_user_by_email("release-admin@example.com")
  end

  test "create_admin raises on invalid input" do
    assert_raise RuntimeError, ~r/Could not provision administrator/, fn ->
      capture_io(fn -> Release.create_admin("", "Nobody") end)
    end
  end

  test "bootstrap_admin is a no-op without MISE_ADMIN_EMAIL" do
    previous = System.get_env("MISE_ADMIN_EMAIL")
    System.delete_env("MISE_ADMIN_EMAIL")
    on_exit(fn -> restore_env("MISE_ADMIN_EMAIL", previous) end)

    assert :ok = Release.bootstrap_admin()
  end

  test "bootstrap_admin provisions the first administrator once" do
    previous_email = System.get_env("MISE_ADMIN_EMAIL")
    previous_name = System.get_env("MISE_ADMIN_NAME")
    System.put_env("MISE_ADMIN_EMAIL", "boot-admin@example.com")
    System.put_env("MISE_ADMIN_NAME", "Boot Admin")

    on_exit(fn ->
      restore_env("MISE_ADMIN_EMAIL", previous_email)
      restore_env("MISE_ADMIN_NAME", previous_name)
    end)

    output = capture_io(fn -> assert :ok = Release.bootstrap_admin() end)
    assert output =~ "boot-admin@example.com"
    assert Accounts.get_user_by_email("boot-admin@example.com")

    second_output = capture_io(fn -> assert :ok = Release.bootstrap_admin() end)
    assert second_output == ""
  end

  test "backup writes a snapshot and restore rejects a missing source" do
    directory =
      Path.join(System.tmp_dir!(), "mise-release-test-#{System.unique_integer([:positive])}")

    previous = System.get_env("BACKUP_PATH")
    System.put_env("BACKUP_PATH", directory)

    on_exit(fn ->
      restore_env("BACKUP_PATH", previous)
      File.rm_rf(directory)
    end)

    output = capture_io(fn -> assert :ok = Release.backup() end)
    assert output =~ "Backup written:"
    assert Path.wildcard(Path.join(directory, "mise-*.db")) != []

    assert_raise RuntimeError, ~r/Restore failed/, fn ->
      capture_io(fn -> Release.restore(Path.join(directory, "missing.db")) end)
    end
  end

  test "backup raises when the directory cannot be created" do
    file_path =
      Path.join(System.tmp_dir!(), "mise-release-blocker-#{System.unique_integer([:positive])}")

    File.write!(file_path, "blocker")
    previous = System.get_env("BACKUP_PATH")
    System.put_env("BACKUP_PATH", file_path)

    on_exit(fn ->
      restore_env("BACKUP_PATH", previous)
      File.rm(file_path)
    end)

    assert_raise RuntimeError, ~r/Backup failed/, fn ->
      capture_io(fn -> Release.backup() end)
    end
  end

  defp restore_env(name, nil), do: System.delete_env(name)
  defp restore_env(name, value), do: System.put_env(name, value)
end

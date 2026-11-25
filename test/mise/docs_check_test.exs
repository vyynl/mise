defmodule Mise.DocsCheckTest do
  use ExUnit.Case, async: true

  alias Mise.DocsCheck

  setup do
    root = Path.join(System.tmp_dir!(), "mise-docs-#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf(root) end)
    %{root: root}
  end

  test "passes on a complete doc set with valid links and fenced examples", %{root: root} do
    write_required(root)

    File.write!(
      Path.join(root, "README.md"),
      "# Mise\n\n[Docs](docs/ARCHITECTURE.md)\n\n```\n[ignored](missing.md)\n```\n"
    )

    File.write!(
      Path.join(root, "CONTRIBUTING.md"),
      "# Contributing\n\nDo not ship `TODO` markers.\n"
    )

    assert DocsCheck.run(root) == :ok
  end

  test "reports missing required docs and broken relative links", %{root: root} do
    File.write!(Path.join(root, "README.md"), "# Mise\n\n[Gone](docs/missing.md)\n")

    assert {:error, errors} = DocsCheck.run(root)
    assert Enum.any?(errors, &String.contains?(&1, "broken link docs/missing.md"))
    assert Enum.any?(errors, &String.contains?(&1, "missing required doc"))
  end

  test "rejects TODO/FIXME in shipped docs", %{root: root} do
    write_required(root)
    File.write!(Path.join(root, "SECURITY.md"), "# Security\n\nTODO: document disclosure.\n")

    assert {:error, errors} = DocsCheck.run(root)
    assert Enum.any?(errors, &String.contains?(&1, "TODO/FIXME"))
  end

  defp write_required(root) do
    for path <- ~w(
          README.md CONTRIBUTING.md SECURITY.md mise-spec.md
          docs/ARCHITECTURE.md docs/DATA_MODEL.md docs/API.md
          docs/PLANNER.md docs/NUTRITION_SAFETY.md docs/DEPLOYMENT.md
        ) do
      full = Path.join(root, path)
      File.mkdir_p!(Path.dirname(full))
      File.write!(full, "# #{Path.basename(path)}\n")
    end
  end
end

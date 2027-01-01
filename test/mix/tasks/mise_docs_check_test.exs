defmodule Mix.Tasks.Mise.DocsCheckTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Mix.Tasks.Mise.DocsCheck

  test "runs the documentation gate and reports ok" do
    Mix.Task.reenable("mise.docs_check")
    output = capture_io(fn -> DocsCheck.run([]) end)
    assert output =~ "docs check: ok"
  end
end

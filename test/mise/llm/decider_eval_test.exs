defmodule Mise.Llm.DeciderEvalTest do
  use Mise.DataCase, async: false

  import ExUnit.CaptureIO
  import Mise.AccountsFixtures
  import Mise.PlannerFixtures

  alias Mise.Llm.DeciderEval

  test "evaluates the fixed message set and prints a summary" do
    report = DeciderEval.run(recipes: [], model: "fixture-eval")

    assert is_boolean(report.decider_configured?)
    assert report.model == "fixture-eval"
    assert length(report.messages) == 12
    assert report.recipes == []
    assert report.summary.messages == 12
    assert report.summary.message_agreement in 0..12

    output = capture_io(fn -> DeciderEval.print_report(report) end)
    assert output =~ "Perplexity Decider evaluation"
    assert output =~ "Summary:"
  end

  test "evaluates recipe tag rows too" do
    user = user_fixture()

    recipe =
      recipe_fixture(user, %{title: "Eval curry #{System.unique_integer([:positive])}"}, [
        "1 onion"
      ])

    report = DeciderEval.run(recipes: [recipe], model: "fixture-eval")
    assert [row] = report.recipes
    assert row.recipe_id == recipe.id
    assert row.title == recipe.title
    assert is_boolean(row.agrees)

    output = capture_io(fn -> DeciderEval.print_report(report) end)
    assert output =~ "Recipe tags (rule vs Decider):"
    assert output =~ recipe.title
  end
end

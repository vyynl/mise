defmodule Mise.Llm.DeciderEval do
  @moduledoc """
  Calibration harness for the Perplexity Decider connection. Run with
  `mix mise.decider.eval` to compare rule classification and deterministic
  recipe tags against the configured decider model on realistic chat messages
  and the current recipe catalog.
  """

  alias Mise.Llm
  alias Mise.Recipes
  alias Mise.Recipes.Recipe
  alias Mise.Recipes.Tagging
  alias Mise.Router.Classifier

  @messages [
    "add 2 kg onions",
    "check off onions",
    "plan next week",
    "approve the plan",
    "find me something quick for Tuesday",
    "something different that won't take too long",
    "make me a recipe for lemon garlic pasta",
    "scale the soup recipe to 6 servings",
    "pair chicken curry with rice",
    "how do I crisp roast potatoes?",
    "is leftover rice safe to eat?",
    "what should I cook tonight?"
  ]

  def run(opts \\ []) do
    recipes = Keyword.get_lazy(opts, :recipes, fn -> Recipes.list_recipes() end)
    model = Keyword.get(opts, :model)
    decider_configured? = Llm.connection_for("router.classify") == :decider

    message_rows =
      Enum.map(@messages, fn message ->
        rule = rule_classify(message)
        llm = model_classify(message, decider_configured?, model)

        %{
          message: message,
          rule: rule,
          llm: llm[:intent],
          confidence: llm[:confidence],
          agrees: rule == llm[:intent] or llm[:intent] == nil
        }
      end)

    recipe_rows =
      Enum.map(recipes, fn recipe ->
        rule = Tagging.infer(recipe)
        llm = model_tag(recipe, decider_configured?, model)

        %{
          recipe_id: recipe.id,
          title: recipe.title,
          rule_tags: Map.take(rule, [:cuisine, :main_protein, :skill_level]),
          llm_tags: llm[:tags],
          agrees: tags_agree?(rule, llm[:tags])
        }
      end)

    %{
      decider_configured?: decider_configured?,
      model: model || decider_model(),
      messages: message_rows,
      recipes: recipe_rows,
      summary: %{
        messages: length(message_rows),
        message_agreement: Enum.count(message_rows, & &1.agrees),
        recipes: length(recipe_rows),
        recipe_agreement: Enum.count(recipe_rows, & &1.agrees)
      }
    }
  end

  def print_report(report) do
    IO.puts(
      "Perplexity Decider evaluation — configured: #{report.decider_configured?} — model: #{report.model}"
    )

    IO.puts("\nChat intent (rule vs Decider):")

    Enum.each(report.messages, fn row ->
      mark = if row.agrees, do: "ok", else: "diff"

      IO.puts(
        "  [#{mark}] #{row.message} -> rule=#{row.rule} decider=#{inspect(row.llm)} (#{row.confidence})"
      )
    end)

    IO.puts("\nRecipe tags (rule vs Decider):")

    Enum.each(report.recipes, fn row ->
      mark = if row.agrees, do: "ok", else: "diff"

      IO.puts(
        "  [#{mark}] #{row.title}: rule=#{inspect(row.rule_tags)} decider=#{inspect(row.llm_tags)}"
      )
    end)

    s = report.summary

    IO.puts(
      "\nSummary: #{s.message_agreement}/#{s.messages} messages, #{s.recipe_agreement}/#{s.recipes} recipes agree"
    )

    report
  end

  defp decider_model do
    :mise
    |> Application.get_env(:decider, [])
    |> Keyword.get(:model, "perplexity/pplx-decider-v1.2")
  end

  defp rule_classify(message) do
    case Classifier.classify(message) do
      {:ok, %{kind: kind}} -> kind
      :miss -> "miss"
    end
  end

  defp model_classify(message, configured?, model) do
    if configured? do
      context =
        %{show_nutrition: false, input: message}
        |> maybe_model(model)

      case Llm.propose("router.classify", context) do
        {:ok, proposal} -> %{intent: proposal.intent, confidence: proposal.confidence}
        _ -> %{intent: nil, confidence: nil}
      end
    else
      %{intent: nil, confidence: nil}
    end
  end

  defp model_tag(%Recipe{} = recipe, configured?, model) do
    if configured? do
      context =
        %{
          show_nutrition: false,
          input: "#{recipe.title}\n#{Enum.join(recipe.raw_ingredients || [], "\n")}",
          context: %{
            role: recipe.role,
            notes: recipe.notes,
            instructions: String.slice(recipe.instructions || "", 0, 1200)
          }
        }
        |> maybe_model(model)

      case Llm.propose_internal("recipe.tag", context) do
        {:ok, proposal} ->
          %{tags: Map.take(proposal.payload, [:cuisine, :main_protein, :skill_level])}

        _ ->
          %{tags: nil}
      end
    else
      %{tags: nil}
    end
  end

  defp tags_agree?(_rule, nil), do: true

  defp tags_agree?(rule, llm) do
    Map.get(rule, :cuisine) == Map.get(llm, :cuisine) or llm[:cuisine] in [nil, ""]
  end

  defp maybe_model(context, nil), do: context
  defp maybe_model(context, model), do: Map.put(context, :model, model)
end

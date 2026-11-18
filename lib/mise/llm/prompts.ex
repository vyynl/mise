defmodule Mise.Llm.Prompts do
  @moduledoc """
  The versioned prompt registry.

  Every model call goes through a template here. Templates are code, reviewed
  with the same rules as the code that consumes them: versioned, schema-bound,
  and covered by a nutrition test when they can produce user-visible prose.

  Only the intents that need a model in this wave are registered. The planner
  pool/narrative templates arrive with the planner wave, not before.
  """

  alias Mise.Llm.PromptTemplate
  alias Mise.Llm.Schema

  @intent_ids Mise.Intents.ids()

  @doc "Fetch a template by intent ID, or `{:error, :unknown_action}`."
  def fetch("router.classify"), do: {:ok, router_classify()}
  def fetch("qa.general"), do: {:ok, qa_general()}
  def fetch(_intent), do: {:error, :unknown_action}

  @doc "Every registered template."
  def all, do: [router_classify(), qa_general()]

  defp router_classify do
    %PromptTemplate{
      name: :router_classify,
      version: "1",
      intent: "router.classify",
      system: """
      You are Mise's intent classifier for a small household cooking app.

      Choose exactly one intent from this list:
      #{Enum.join(@intent_ids, ", ")}

      Use "qa.general" when the message is a question or request that no action
      intent describes. Use "shopping.add" for an item to buy, "shopping.check"
      for an item already bought, "recipe.import_url" only for an HTTP(S) URL,
      "plan.propose" for planning a week, "plan.approve" for approving one,
      "availability.set" for changing which meals someone eats or cooks, and
      "recipe.discover" for finding a dish.

      Return JSON only. Do not explain. Do not include any key outside the
      schema.
      """,
      template: """
      Conversation state:
      {{context}}

      User message:
      {{input}}
      """,
      schema: [
        intent: [type: {:in, @intent_ids}, required: true],
        confidence: [type: {:custom, Schema, :confidence, []}, required: true],
        entities: [type: {:custom, Schema, :json_map, []}, default: %{}]
      ],
      required_assigns: [:context, :input]
    }
  end

  defp qa_general do
    %PromptTemplate{
      name: :qa_general,
      version: "1",
      intent: "qa.general",
      system: """
      You are Mise, a practical cooking assistant for a small household.

      Answer the question directly and briefly. Prefer concrete technique, timing,
      substitutions and practical trade-offs. Do not invent pantry inventory or
      recipe details that were not supplied.

      Return JSON only with an "answer" string and a "confidence" number.
      """,
      template: """
      Context:
      {{context}}

      Question:
      {{input}}
      """,
      schema: [
        answer: [type: :string, required: true],
        confidence: [type: {:custom, Schema, :confidence, []}, required: true]
      ],
      required_assigns: [:context, :input]
    }
  end
end

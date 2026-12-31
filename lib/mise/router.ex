defmodule Mise.Router do
  @moduledoc """
  The deterministic-first chat router.

  `handle/2` takes one user turn and returns one of:

    * `{:commit, %Mise.Router.Action{}}`: a typed handler committed it;
    * `{:reply, text}`: a prose answer, already nutrition-filtered;
    * `{:clarify, reason}`: the turn is ambiguous or the surface is unavailable;
    * `{:reject, reason}`: the action is not allowed.

  Classification branches on availability: when the decider connection is
  configured it classifies every turn first, and the deterministic rule
  classifier is the fallback on missing key, timeout, provider error or invalid
  output. Without a decider key, rules run first and only a rule miss consults
  the text-model classifier. A low-confidence action never commits; it clarifies. No LLM path
  writes: commits go through a typed handler injected in `ctx[:handlers]`.
  `Mise.Router.Handlers` supplies the production handlers for the planner and
  shopping intents; every other intent resolves to no handler and clarifies
  with `:handler_unavailable`.

  `ctx` keys:

    * `:show_nutrition`: the acting user's display flag (defaults to `false`).
    * `:profile`: a `%Mise.Planning.Profile{}` for prompt context.
    * `:state`: conversation state (`:last_intent`, `:pending`,
      `:week_plan_id`, `:week_start`, `:proposal_pending`).
    * `:pending_proposal`: the server-held `%Mise.Planner.Proposal{}` a
      confirmation turn may apply. Never client- or model-supplied.
    * `:handlers`: a map of intent ID to `fun(action, ctx)` or a module with
      `commit/2`. Absent handlers clarify with `:handler_unavailable`.
    * `:actor`: the signed-in user or actor passed through to handlers. The
      pipeline does not authorize; every handler must check the actor and live
      state before writing.
    * `:trace_id`: correlation id; generated when absent.
  """

  alias Mise.Router.{Classifier, Pipeline}

  @doc "Classifies text without running the action pipeline."
  @spec classify(String.t(), Keyword.t()) :: {:ok, Mise.Router.Intent.t()} | :miss
  def classify(text, opts \\ []), do: Classifier.classify(text, opts)

  @doc "Runs one chat turn through classify → propose → validate → commit."
  @spec handle(String.t(), map()) ::
          {:commit, Mise.Router.Action.t()}
          | {:reply, String.t()}
          | {:clarify, term()}
          | {:reject, term()}
  def handle(text, ctx \\ %{}) when is_binary(text) and is_map(ctx) do
    Pipeline.handle(text, ctx)
  end

  @doc """
  Runs one chat turn and also returns the state patch (`:last_intent`,
  `:pending`) the surface should merge for the next turn's context.
  """
  def handle_with_state(text, ctx \\ %{}) when is_binary(text) and is_map(ctx) do
    Pipeline.handle_with_state(text, ctx)
  end
end

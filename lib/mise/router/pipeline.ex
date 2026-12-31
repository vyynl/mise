defmodule Mise.Router.Pipeline do
  @moduledoc """
  The routed-turn state machine: classify → propose → validate → commit.

  Classification is a **branched path**: when the decider connection is
  configured (Perplexity Decider via OpenRouter), every turn is classified by
  that decision model first. The deterministic rule classifier is the fallback
  when no decider key/adapter is loaded, or when the decider times out, errors,
  refuses/blocks, or returns unusable output. Low-confidence decider answers
  still clarify rather than being overridden by rules.

  A turn is one of four outcomes: `{:commit, action}`, `{:reply, text}`,
  `{:clarify, reason}` or `{:reject, reason}`. Every outcome is recorded in the
  bounded turn log.

  The pipeline never writes domain data. A validated action is handed to a
  handler from `ctx[:handlers]`; when no handler is registered it clarifies with
  `:handler_unavailable`. This is what makes "no LLM writes" structural: the LLM
  can propose, but only a typed handler can commit.
  """

  require Logger

  alias Mise.Llm
  alias Mise.Router.{Action, Classifier, Intent, Taxonomy, TurnLog, Validator}

  @default_threshold 0.7
  @fallback_confidence 0.4

  @doc "Handles one chat turn. See `Mise.Router.handle/2`."
  @spec handle(String.t(), map()) ::
          {:commit, Action.t()} | {:reply, String.t()} | {:clarify, term()} | {:reject, term()}
  def handle(text, ctx \\ %{}) when is_binary(text) and is_map(ctx) do
    {result, _state_patch} = handle_with_state(text, ctx)
    result
  end

  @doc """
  Runs one turn and returns `{result, state_patch}` so the surface can carry
  `last_intent`/`pending` context into the next turn.
  """
  def handle_with_state(text, ctx \\ %{}) when is_binary(text) and is_map(ctx) do
    started = System.monotonic_time()
    trace_id = Map.get(ctx, :trace_id) || Ecto.UUID.generate()
    state = Map.get(ctx, :state, %{}) || %{}

    meta = %{
      trace_id: trace_id,
      started: started,
      path: :fallback,
      token_cost: 0,
      cache_hit: false
    }

    case classify(text, ctx, state, trace_id, meta) do
      {:ok, intent, meta} ->
        result = proceed(intent, text, ctx, meta)
        {result, state_patch(intent, result)}
    end
  end

  defp state_patch(%Intent{}, {:commit, %Action{intent: action_kind}}) do
    %{last_intent: action_kind, pending: nil}
  end

  defp state_patch(%Intent{kind: kind}, {:reply, _reply}) do
    %{last_intent: kind, pending: nil}
  end

  defp state_patch(%Intent{kind: kind}, {:clarify, reason}) do
    %{last_intent: kind, pending: pending_after_clarify(kind, reason)}
  end

  defp state_patch(%Intent{kind: kind}, {:reject, _reason}) do
    %{last_intent: kind, pending: nil}
  end

  defp pending_after_clarify(kind, reason) do
    follow_up? =
      Taxonomy.action?(kind) and
        reason not in [:handler_unavailable, :nutrition_hidden] and
        not match?({:nutrition_blocked, _}, reason) and
        not match?({:model_unavailable, _}, reason)

    if follow_up?, do: kind, else: nil
  end

  defp classify(text, ctx, state, trace_id, meta) do
    if Llm.decider_available?() do
      case decider_classify(text, ctx, trace_id, meta) do
        {:ok, intent, meta} -> {:ok, intent, meta}
        :fallback_to_rules -> rule_classify(text, state, trace_id, meta)
      end
    else
      rule_classify(text, state, trace_id, meta)
    end
  end

  defp rule_classify(text, state, trace_id, meta) do
    case Classifier.classify(text, state: state, trace_id: trace_id) do
      {:ok, intent} ->
        {:ok, intent, %{meta | path: intent.source}}

      :miss ->
        {:ok, %{fallback_intent(text, trace_id) | source: :fallback}, %{meta | path: :fallback}}
    end
  end

  defp decider_classify(text, ctx, trace_id, meta) do
    context =
      %{
        show_nutrition: show_nutrition?(ctx),
        input: text,
        trace_id: trace_id,
        state: Map.get(ctx, :state, %{})
      }
      |> maybe_put(:history, Map.get(ctx, :history))

    case Llm.propose("router.classify", context) do
      {:ok, proposal} ->
        if valid_model_intent?(proposal.intent) do
          meta = merge_proposal(meta, proposal, :llm)
          {:ok, classified_intent(proposal, text, trace_id), meta}
        else
          :fallback_to_rules
        end

      {:blocked, _reason} ->
        # A nutrition-blocked classifier payload is a safety outcome, not an
        # outage: keep the model path and clarify rather than bypassing it.
        {:ok, fallback_intent(text, trace_id), %{meta | path: :llm}}

      {:clarify, _reason} ->
        :fallback_to_rules

      {:error, _reason} ->
        # Missing key, timeout, rate limit or provider error: use the rules.
        :fallback_to_rules
    end
  end

  defp valid_model_intent?(intent) do
    Taxonomy.known?(intent) and not Taxonomy.admin_id?(intent)
  end

  defp classified_intent(proposal, text, trace_id) do
    if Taxonomy.known?(proposal.intent) and not Taxonomy.admin_id?(proposal.intent) do
      %Intent{
        kind: proposal.intent,
        entities:
          normalize_entities(
            proposal.intent,
            Map.get(proposal.payload, :entities, %{}),
            text
          ),
        confidence: proposal.confidence,
        source: :llm,
        trace_id: trace_id
      }
    else
      fallback_intent(text, trace_id)
    end
  end

  # Preference capture always carries the user's own text as its message. If
  # the model omitted it, fall back to the current turn rather than asking a
  # confusing validator question. The handler still only drafts a card.
  defp normalize_entities("profile.prefs_capture", entities, text) when is_map(entities) do
    message = Map.get(entities, "message") || Map.get(entities, :message)

    if is_binary(message) and String.trim(message) != "" do
      entities
    else
      Map.put(entities, "message", text)
    end
  end

  defp normalize_entities(_intent, entities, _text), do: entities

  defp fallback_intent(text, trace_id) do
    %Intent{
      kind: "qa.general",
      entities: %{question: text},
      confidence: @fallback_confidence,
      source: :fallback,
      trace_id: trace_id
    }
  end

  defp proceed(%Intent{} = intent, text, ctx, meta) do
    cond do
      intent.confidence < threshold() ->
        clarify(intent, :low_confidence, meta)

      intent.kind == "qa.general" ->
        handle_qa(intent, text, ctx, meta)

      intent.kind == "profile.goals_set" and not show_nutrition?(ctx) ->
        clarify(intent, :nutrition_hidden, meta)

      not Taxonomy.action?(intent.kind) ->
        reject(intent, :not_a_chat_action, meta)

      true ->
        validate_and_commit(intent, ctx, meta)
    end
  end

  defp handle_qa(intent, text, ctx, meta) do
    case Validator.validate("qa.general", %{question: text}) do
      {:ok, _payload} ->
        answer_qa(intent, text, ctx, meta)

      {:error, %Ecto.Changeset{} = changeset} ->
        clarify(intent, {:invalid_action, errors(changeset)}, meta)
    end
  end

  defp answer_qa(intent, text, ctx, meta) do
    context =
      %{show_nutrition: show_nutrition?(ctx), input: text, trace_id: intent.trace_id}
      |> maybe_put(:profile, Map.get(ctx, :profile))
      |> maybe_put(:taste_notes, Map.get(ctx, :taste_notes))
      |> maybe_put(:history, Map.get(ctx, :history))

    case Llm.propose("qa.general", context) do
      {:ok, proposal} ->
        meta = merge_proposal(meta, proposal, meta.path)
        finish_answer(intent, Map.get(proposal.payload, :answer), meta)

      {:blocked, reason} ->
        clarify(intent, {:nutrition_blocked, reason}, meta)

      {:clarify, reason} ->
        clarify(intent, reason, meta)

      {:error, reason} ->
        clarify(intent, {:model_unavailable, reason}, meta)
    end
  end

  defp finish_answer(intent, answer, meta) when is_binary(answer) and answer != "" do
    record(meta, intent, :reply)
    {:reply, answer}
  end

  defp finish_answer(intent, _answer, meta), do: clarify(intent, :empty_answer, meta)

  defp validate_and_commit(intent, ctx, meta) do
    case Validator.validate(intent.kind, intent.entities) do
      {:ok, payload} ->
        action = %Action{
          intent: intent.kind,
          payload: payload,
          confidence: intent.confidence,
          source: intent.source,
          trace_id: intent.trace_id
        }

        commit(action, ctx, meta)

      {:error, %Ecto.Changeset{} = changeset} ->
        clarify(intent, {:invalid_action, errors(changeset)}, meta)

      {:error, reason} ->
        clarify(intent, reason, meta)
    end
  end

  defp commit(%Action{} = action, ctx, meta) do
    case handler_for(action.intent, ctx) do
      nil ->
        clarify(action_intent(action), :handler_unavailable, meta)

      handler when is_function(handler, 2) ->
        run_handler(handler, action, ctx, meta)

      module when is_atom(module) ->
        run_handler(fn action, ctx -> module.commit(action, ctx) end, action, ctx, meta)
    end
  end

  defp handler_for(intent, ctx) do
    handlers = Map.get(ctx, :handlers, %{})
    Map.get(handlers, intent) || Map.get(handlers, :default)
  end

  defp run_handler(handler, action, ctx, meta) do
    result =
      try do
        handler.(action, ctx)
      rescue
        error ->
          Logger.error("router handler failed: #{Exception.message(error)}")
          {:error, :handler_failed}
      end

    handle_handler_result(result, action, meta)
  end

  defp handle_handler_result({:ok, result}, action, meta) do
    record(meta, action_intent(action), :commit)
    {:commit, %{action | result: result}}
  end

  defp handle_handler_result({:clarify, reason}, action, meta) do
    clarify(action_intent(action), reason, meta)
  end

  defp handle_handler_result({:error, %Ecto.Changeset{} = changeset}, action, meta) do
    clarify(action_intent(action), {:invalid_action, errors(changeset)}, meta)
  end

  defp handle_handler_result({:error, reason}, action, meta) do
    reject(action_intent(action), reason, meta)
  end

  defp handle_handler_result(other, action, meta) do
    reject(action_intent(action), {:invalid_handler_result, other}, meta)
  end

  defp clarify(intent, reason, meta) do
    record(meta, intent, :clarify)
    {:clarify, reason}
  end

  defp reject(intent, reason, meta) do
    record(meta, intent, :reject)
    {:reject, reason}
  end

  defp record(meta, %Intent{} = intent, outcome) do
    attrs = %{
      trace_id: meta.trace_id,
      intent: intent.kind,
      path: meta.path,
      latency_ms: latency_ms(meta.started),
      token_cost_micro_usd: meta.token_cost,
      cache_hit: meta.cache_hit,
      outcome: outcome
    }

    try do
      case TurnLog.record(attrs) do
        {:ok, _entry} ->
          :ok

        {:error, %Ecto.Changeset{} = changeset} ->
          Logger.warning("router turn log rejected: #{inspect(errors(changeset))}")
      end
    rescue
      error ->
        Logger.warning("router turn log failed: #{Exception.message(error)}")
    end

    :ok
  end

  defp action_intent(%Action{} = action) do
    %Intent{
      kind: action.intent,
      entities: action.payload,
      confidence: action.confidence,
      source: action.source,
      trace_id: action.trace_id
    }
  end

  defp merge_proposal(meta, proposal, path) do
    %{
      meta
      | path: path,
        token_cost: meta.token_cost + proposal.cost_micro_usd,
        cache_hit: meta.cache_hit or proposal.cache_hit
    }
  end

  defp errors(%Ecto.Changeset{} = changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      interpolate(message, opts)
    end)
  end

  defp interpolate(message, opts) do
    Regex.replace(~r/%{(\w+)}/, message, fn _, key -> placeholder(key, opts) end)
  end

  defp placeholder(key, opts) do
    case Enum.find(opts, fn {option, _value} -> Atom.to_string(option) == key end) do
      {_option, value} -> to_string(value)
      nil -> key
    end
  end

  defp latency_ms(started) do
    System.convert_time_unit(System.monotonic_time() - started, :native, :millisecond)
  end

  defp threshold do
    :mise
    |> Application.get_env(:router, [])
    |> Keyword.get(:confidence_threshold, @default_threshold)
  end

  defp show_nutrition?(ctx), do: Map.get(ctx, :show_nutrition, false) == true

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end

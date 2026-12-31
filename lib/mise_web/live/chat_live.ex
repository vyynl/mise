defmodule MiseWeb.ChatLive do
  @moduledoc """
  The household chat surface (`mise-spec.md` §4, §6).

  One text box, one catch-all router. Every turn is classified, validated and
  either committed through `Mise.Router.Handlers`, answered as filtered prose,
  clarified, or rejected. Nothing commits silently: a commit appends a typed
  card describing what changed.

  ## Safety

    * Every turn re-authorizes the actor against the database
      (`MiseWeb.LiveAuth`); a socket that outlives the account writes nothing.
    * `qa.general` prose is filtered inside `Mise.Llm` (prompt constraint plus
      `Mise.Nutrition.filter/2`). Card text is composed here and filtered again
      with the viewer's `show_nutrition`, falling back to a neutral label.
    * The page subscribes to `planning:user:<id>`; a display-flag change clears
      model prose from the open conversation. Cards already on screen are not
      recomposed, they are filtered at compose time, and contain catalog dish
      names, portions, waste counts and shopping rows only.
    * A plan preview is typed card data, never the candidate pool. Showing a
      plan does not approve it: `plan.approve` still goes through
      `Mise.Planner.approve/2` and its waste gate.
    * Turns are rate limited per user (`:chat_turns_per_minute`, default 30). One
      turn can make at most two model calls, so this is the flow's rate/cost
      budget; the turn log records the observed cost.

  ## State

  The conversation lives in socket assigns only, no table, no transcript on
  disk. Messages are capped at 40, stored newest first, and rendered oldest
  first so the newest bubble sits next to the input. The held
  `%Mise.Planner.Proposal{}` is server-side; the client can only press *Apply*,
  which re-reads the live plan. `router_turns` keeps its content-free
  diagnostics.

  The disconnected mount performs no query and no model call.
  """

  use MiseWeb, :live_view

  alias Mise.Nutrition
  alias Mise.Planning
  alias Mise.Recipes
  alias Mise.Router
  alias Mise.Router.Action
  alias Mise.Router.Handlers
  alias Mise.Router.Handlers.Result
  alias MiseWeb.Markdown

  on_mount {MiseWeb.Auth, :require_authenticated}

  @max_message 2_000
  @message_cap 40
  @default_turns_per_minute 30
  @cleared_note "Nutrition display changed, so model answers were cleared."
  @preference_questions [
    "What does a normal week look like — roughly how many meals do you cook, and for how many people?",
    "Which cuisines and dishes do you reach for most, and what should we avoid?",
    "Any allergies, dislikes, or ingredients you never keep in the house?",
    "How much time and effort do you want for weeknight vs. weekend cooking, and how do you feel about leftovers or batch cooking?"
  ]

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Ask Mise")
      |> assign(:active, :chat)
      |> assign(:messages, [])
      |> assign(:state, %{})
      |> assign(:pending_proposal, nil)
      |> assign(:pending_recipe, nil)
      |> assign(:preference_draft, nil)
      |> assign(:preference_interview, nil)
      |> assign(:pending_turn, nil)
      |> assign(:show_nutrition, socket.assigns.current_user.show_nutrition)

    if connected?(socket) do
      Planning.subscribe(socket.assigns.current_user.id)
    end

    {:ok, socket}
  end

  @impl true
  def handle_info(:nutrition_changed, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} ->
        # Model prose may have been produced for the old flag. Drop it rather
        # than leave possible nutrition text on screen.
        {:noreply,
         socket
         |> assign(:current_user, user)
         |> assign(:show_nutrition, user.show_nutrition)
         |> clear_model_prose()}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Sign in to continue.")}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_event("send", %{"message" => %{"text" => text}}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> start_turn(socket, user, text)
      {:error, _reason} -> unauthenticated(socket)
    end
  end

  def handle_event("suggest", %{"text" => text}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> start_turn(socket, user, text)
      {:error, _reason} -> unauthenticated(socket)
    end
  end

  def handle_event("apply_proposal", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> apply_pending(socket, user)
      {:error, _reason} -> unauthenticated(socket)
    end
  end

  def handle_event("discard_proposal", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, _user} -> discard_pending(socket)
      {:error, _reason} -> unauthenticated(socket)
    end
  end

  def handle_event("save_recipe_draft", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> save_recipe_draft(socket, user)
      {:error, _reason} -> unauthenticated(socket)
    end
  end

  def handle_event("discard_recipe_draft", _params, socket) do
    {:noreply,
     socket
     |> assign(:pending_recipe, nil)
     |> mark_recipe_draft_stale()
     |> append(%{role: :system, text: "Recipe draft discarded. Nothing was written."})}
  end

  def handle_event("approve_preference", _params, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} -> approve_preference_draft(socket, user)
      {:error, _reason} -> unauthenticated(socket)
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:chat_turn, {:ok, {result, state_patch}}, socket) do
    case MiseWeb.LiveAuth.authorize(socket) do
      {:ok, user} ->
        socket =
          socket
          |> assign(:pending_turn, nil)
          |> merge_state_patch(state_patch)

        case result do
          {:commit, %Action{} = action} -> committed(socket, user, action)
          {:reply, reply} -> answered(socket, reply, user.show_nutrition)
          {:clarify, reason} -> clarified(socket, reason, user.show_nutrition)
          {:reject, reason} -> rejected(socket, reason, user.show_nutrition)
        end

      {:error, _reason} ->
        unauthenticated(assign(socket, :pending_turn, nil))
    end
  end

  def handle_async(:chat_turn, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(:pending_turn, nil)
     |> append(%{
       role: :system,
       text: "That turn could not finish. Nothing was written; try again."
     })}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} active={@active}>
      <.page_header>
        Ask Mise
        <:subtitle>
          Add to the shopping list, plan a week, or ask a cooking question. Every
          change comes back as a typed card; a plan shown here is still a draft.
        </:subtitle>
        <:meta>
          <span class="inline-flex items-center gap-1">
            <.icon name="hero-clock" class="size-3.5" />
            Transcripts are ephemeral. This page forgets when you leave.
          </span>
        </:meta>
      </.page_header>

      <section class="index-card mt-4 overflow-hidden" aria-labelledby="chat-log-heading">
        <h2 id="chat-log-heading" class="sr-only">Conversation</h2>

        <div :if={@messages == [] and !@pending_turn} class="p-4 sm:p-5">
          <.empty_state icon="hero-chat-bubble-left-right" title="What can I do?">
            Ask in plain language. Changes come back as cards you can check before
            anything is written.
          </.empty_state>

          <div class="mt-2 flex flex-wrap justify-center gap-2" role="group" aria-label="Suggestions">
            <button
              :for={suggestion <- suggestions()}
              type="button"
              phx-click="suggest"
              phx-value-text={suggestion}
              class="btn btn-outline btn-sm"
            >
              {suggestion}
            </button>
          </div>
        </div>

        <ol
          id="chat-log"
          phx-hook="ChatScroll"
          class="max-h-[60dvh] space-y-3 overflow-y-auto p-4 sm:p-5"
        >
          <li
            :for={message <- Enum.reverse(@messages)}
            id={"message-#{message.id}"}
            class="chat-message-in space-y-2"
          >
            <p :if={message.role == :user} class="flex justify-end">
              <span
                class="block w-fit max-w-[85%] rounded-2xl rounded-br-sm bg-primary px-3 py-2 text-sm text-primary-content whitespace-pre-line break-words"
                phx-no-format
              >{message.text}</span>
            </p>

            <div
              :if={message.role == :assistant and message.kind == :prose}
              class="markdown-body chat-markdown w-fit max-w-[85%] rounded-2xl rounded-bl-sm bg-base-200 px-3 py-2 text-sm leading-relaxed break-words"
              phx-no-format
            >{Markdown.to_html(message.text)}</div>

            <div
              :if={message.role == :assistant and message.kind != :prose}
              class="w-fit max-w-[85%] space-y-2 rounded-2xl rounded-bl-sm bg-base-200 px-3 py-2 text-sm leading-relaxed break-words"
            >
              <p
                :for={paragraph <- text_paragraphs(message.text)}
                class="whitespace-pre-line"
                phx-no-format
              >{paragraph}</p>
            </div>

            <ul :if={message[:recipes] not in [nil, []]} class="space-y-1 pl-1 text-sm">
              <li :for={recipe <- message[:recipes]}>
                <.link navigate={~p"/recipes/#{recipe.id}"} class="link">{recipe.title}</.link>
                <span :if={recipe.cuisine} class="text-xs muted"> · {recipe.cuisine}</span>
                <span :if={recipe.minutes > 0} class="text-xs muted">
                  · {recipe.minutes} min
                </span>
              </li>
            </ul>

            <ul :if={message[:web_candidates] not in [nil, []]} class="space-y-1 pl-1 text-sm">
              <li :for={candidate <- message[:web_candidates]}>
                <.link
                  navigate={~p"/recipes/import?#{[url: candidate.url]}"}
                  class="link"
                >
                  {candidate.title}
                </.link>
                <span :if={candidate.why not in [nil, ""]} class="text-xs muted">
                  · {candidate.why}
                </span>
              </li>
            </ul>

            <p :if={message[:import_url]} class="pl-1">
              <.link
                navigate={~p"/recipes/import?#{[url: message.import_url]}"}
                class="btn btn-outline btn-sm"
              >
                Review this import
              </.link>
            </p>

            <p :if={message[:import_photo]} class="pl-1">
              <.link navigate={~p"/recipes/import#photo"} class="btn btn-outline btn-sm">
                Upload a photo
              </.link>
            </p>

            <div
              :if={message.card_kind == :preference_draft and message[:preference_live]}
              class="flex flex-wrap gap-2 pl-1"
            >
              <button type="button" phx-click="approve_preference" class="btn btn-primary btn-sm">
                Approve statement
              </button>
              <.link navigate={~p"/settings/planning"} class="btn btn-ghost btn-sm">
                Edit settings
              </.link>
            </div>

            <p :if={message.role == :system} class="text-center text-xs italic muted">
              {message.text}
            </p>

            <div
              :if={message.card_kind == :recipe_draft and message[:recipe_live]}
              class="flex flex-wrap gap-2"
            >
              <button type="button" phx-click="save_recipe_draft" class="btn btn-primary btn-sm">
                Save recipe
              </button>
              <button type="button" phx-click="discard_recipe_draft" class="btn btn-ghost btn-sm">
                Discard
              </button>
            </div>

            <div
              :if={message.card_kind == :plan_proposal and message.proposal_live}
              class="flex flex-wrap gap-2"
            >
              <button type="button" phx-click="apply_proposal" class="btn btn-primary btn-sm">
                Apply proposal
              </button>
              <button type="button" phx-click="discard_proposal" class="btn btn-ghost btn-sm">
                Discard
              </button>
            </div>

            <p :if={message.week_start} class="text-xs">
              <.link navigate={~p"/plans/#{Date.to_iso8601(message.week_start)}"} class="link">
                Open the planner page
              </.link>
            </p>
          </li>

          <li :if={@pending_turn} id="chat-pending" aria-busy="true" aria-live="polite">
            <div
              role="status"
              class="inline-flex items-center gap-2 rounded-2xl rounded-bl-sm bg-base-200 px-3 py-2 text-sm"
            >
              <span class="chat-typing-dots" aria-hidden="true">
                <span></span><span></span><span></span>
              </span>
              <span>Mise is thinking…</span>
            </div>
          </li>
        </ol>
      </section>

      <form
        id="chat-form"
        phx-submit="send"
        class="action-bar mt-4 flex flex-wrap items-end gap-2 p-2"
        aria-busy={to_string(@pending_turn != nil)}
      >
        <label for="chat-message" class="sr-only">Message</label>
        <textarea
          id="chat-message"
          name="message[text]"
          rows="1"
          maxlength="2000"
          required
          autocomplete="off"
          placeholder="Ask anything food-related…"
          phx-hook="ChatComposer"
          class="textarea textarea-bordered flex-1 min-h-11 max-h-40 resize-none overflow-y-auto leading-snug"
        ></textarea>
        <button
          type="submit"
          class="btn btn-primary"
          phx-disable-with="Sending…"
          disabled={@pending_turn}
        >
          Send
        </button>
      </form>

      <p class="mt-2 text-xs muted">
        Enter sends · Shift+Enter adds a line (continues - and 1. lists). Plan previews
        never approve themselves; applying a proposal still leaves the waste gate in place.
      </p>
    </Layouts.app>
    """
  end

  defp suggestions do
    [
      "add 2 kg onions",
      "plan next week",
      "check off onions",
      "how do I crisp roast potatoes?",
      "is leftover rice safe to eat?"
    ]
  end

  # ---------------------------------------------------------------------------
  # Turns
  # ---------------------------------------------------------------------------

  # The user's message and the pending marker paint immediately; the router
  # (which may call the model) runs in a supervised task and lands in
  # handle_async. Nothing blocks the frame before the round-trip.
  defp start_turn(socket, user, text) do
    text = normalize(text)

    cond do
      socket.assigns.pending_turn ->
        {:noreply,
         append(socket, %{
           role: :system,
           text: "Still working on the previous message. Send again when it answers."
         })}

      text == "" ->
        {:noreply, socket}

      not turn_allowed?(user) ->
        {:noreply,
         append(socket, %{
           role: :system,
           text: "Too many messages in a short window. Wait a minute and try again."
         })}

      true ->
        history = conversation_history(socket.assigns.messages)

        cond do
          socket.assigns.preference_interview ->
            handle_preference_answer(socket, user, text)

          preference_interview_request?(text) ->
            start_preference_interview(socket, text)

          true ->
            route_turn(socket, user, text, history)
        end
    end
  end

  defp route_turn(socket, user, text, history) do
    socket = append(socket, %{role: :user, text: text})
    ctx = context(socket, user, history)

    {:noreply,
     socket
     |> assign(:pending_turn, text)
     |> start_async(:chat_turn, fn -> Router.handle_with_state(text, ctx) end)}
  end

  # A small deterministic scaffold keeps preference capture conversational:
  # one question at a time, then the existing approval-gated draft card.
  defp preference_interview_request?(text) do
    Regex.match?(
      ~r/\b(?:ask\s+me\s+(?:\w+\s+){0,6}questions?|(?:where\s+(?:do|should)\s+i\s+start|don'?t\s+(?:really\s+)?know\s+where\s+to\s+start)|help\s+me\s+(?:draft|write|build|create|make|figure\s+out|think\s+through|get\s+started|brainstorm)\b[^.!?]*\bpreferences?|preferences?\s+statement\b[^.!?]*\b(?:where\s+to\s+start|don'?t\s+know|ask\s+me\s+questions?|can\s+you\s+help)\b)\b/iu,
      text
    )
  end

  defp start_preference_interview(socket, text) do
    socket = append(socket, %{role: :user, text: text})
    interview = %{index: 0, answers: [], questions: @preference_questions}
    question = Enum.at(interview.questions, 0)
    socket = append(socket, %{role: :assistant, text: interview_prompt(0, question)})
    {:noreply, assign(socket, :preference_interview, interview)}
  end

  defp handle_preference_answer(socket, user, text) do
    interview = socket.assigns.preference_interview
    socket = append(socket, %{role: :user, text: text})

    cond do
      cancel_interview_text?(text) ->
        {:noreply,
         socket
         |> assign(:preference_interview, nil)
         |> append(%{role: :system, text: "Preference interview cancelled. Nothing was saved."})}

      finish_interview_text?(text) and interview.answers != [] ->
        finalize_preference_interview(socket, user, interview)

      true ->
        record_preference_answer(socket, user, interview, text)
    end
  end

  defp record_preference_answer(socket, user, interview, text) do
    question = Enum.at(interview.questions, interview.index)

    updated = %{
      interview
      | answers: interview.answers ++ [%{question: question, answer: text}],
        index: interview.index + 1
    }

    if updated.index < length(updated.questions) and not bulk_interview_answer?(text) do
      next_question = Enum.at(updated.questions, updated.index)

      socket =
        append(socket, %{role: :assistant, text: interview_prompt(updated.index, next_question)})

      {:noreply, assign(socket, :preference_interview, updated)}
    else
      finalize_preference_interview(socket, user, updated)
    end
  end

  defp finalize_preference_interview(socket, user, interview) do
    history = interview_history(interview.answers)
    ctx = context(socket, user, history)

    socket =
      socket
      |> assign(:preference_interview, nil)
      |> append(%{
        role: :assistant,
        text:
          "Thanks — that's enough to draft your statement. I'll put it in a card you can review and approve."
      })
      |> assign(:pending_turn, "drafting preference statement")
      |> start_async(:chat_turn, fn ->
        Router.handle_with_state("set my preferences from this conversation", ctx)
      end)

    {:noreply, socket}
  end

  defp interview_history(answers) do
    Enum.flat_map(answers, fn %{question: question, answer: answer} ->
      [%{role: :assistant, text: question}, %{role: :user, text: answer}]
    end)
  end

  defp interview_prompt(0, question) do
    "Happy to help. I'll ask #{length(@preference_questions)} quick questions one at a time, " <>
      "then turn your answers into a statement you can review and approve.\n\n" <>
      "Question 1 of #{length(@preference_questions)}: #{question}"
  end

  defp interview_prompt(index, question) do
    "Got it. Question #{index + 1} of #{length(@preference_questions)}: #{question}"
  end

  defp cancel_interview_text?(text) do
    Regex.match?(
      ~r/\A(?:please\s+)?(?:cancel|stop|never\s*mind|forget\s+it|exit)(?:[\s!.?]+)?\z/iu,
      text
    )
  end

  defp finish_interview_text?(text) do
    Regex.match?(
      ~r/\A(?:please\s+)?(?:draft\s+(?:it|my\s+statement|the\s+statement)(?:\s+now)?|finish(?:\s+it)?|done|that'?s\s+(?:all|enough|it)|enough)(?:[\s!.]+)?\z/iu,
      text
    )
  end

  defp bulk_interview_answer?(text), do: String.length(text) > 500

  # The chat flow's rate/cost budget (mise-spec.md §4). One turn can make at most
  # two model calls, so bounding turns bounds spend; the turn log keeps the
  # observed cost for the ceiling dashboard. A fixed window, so a boundary can
  # admit up to one extra window's worth in quick succession.
  defp turn_allowed?(user) do
    limit = turns_per_minute()

    cond do
      not Application.get_env(:mise, :rate_limit_enabled, true) -> true
      limit <= 0 -> true
      true -> Mise.RateLimiter.hit({"chat", user.id}, limit, turn_window_ms()) == :ok
    end
  end

  defp turns_per_minute do
    case router_config(:chat_turns_per_minute, @default_turns_per_minute) do
      limit when is_integer(limit) -> limit
      _other -> @default_turns_per_minute
    end
  end

  defp turn_window_ms do
    case router_config(:chat_turn_window_ms, 60_000) do
      window when is_integer(window) and window > 0 -> window
      _other -> 60_000
    end
  end

  defp router_config(key, default) do
    :mise
    |> Application.get_env(:router, [])
    |> Keyword.get(key, default)
  end

  # Only prior conversational turns are sent to the router/model. System notes
  # are UI state, and the current user message is the explicit `input` instead.
  # Llm sanitizes and nutrition-filters history again at the model boundary.
  defp conversation_history(messages) do
    messages
    |> Enum.reverse()
    |> Enum.filter(&(&1.role in [:user, :assistant]))
    |> Enum.map(&%{role: &1.role, text: &1.text})
    |> Enum.take(-16)
  end

  # Assistant/card text uses blank lines as paragraph breaks. Rendering each
  # paragraph as a block keeps the gap compact instead of preserving an empty
  # pre-line row (which made bubbles look tall and pushed text downward).
  defp text_paragraphs(text) when is_binary(text) do
    text
    |> String.replace(~r/\r\n?/u, "\n")
    |> String.split(~r/\n[ \t]*\n+/u, trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp text_paragraphs(_text), do: []

  defp merge_state_patch(socket, patch) when is_map(patch) do
    assign(socket, :state, Map.merge(socket.assigns.state, patch))
  end

  defp merge_state_patch(socket, _patch), do: socket

  defp context(socket, user, history) do
    ctx = %{
      actor: user,
      show_nutrition: user.show_nutrition,
      state: socket.assigns.state,
      handlers: Handlers.map(),
      profile: Planning.get_profile_by_user(user),
      history: history,
      taste_notes: Recipes.taste_notes_for_user(user.id, show_nutrition: user.show_nutrition)
    }

    case socket.assigns.pending_proposal do
      %Mise.Planner.Proposal{} = proposal -> Map.put(ctx, :pending_proposal, proposal)
      nil -> ctx
    end
  end

  defp committed(socket, user, %Action{intent: intent, result: %Result{} = result}) do
    socket =
      socket
      |> assign(:state, next_state(socket.assigns.state, intent, result))
      |> append(card_message(result, user.show_nutrition))
      |> hold_proposal(intent, result)
      |> hold_preference(result)
      |> hold_recipe_draft(result)

    {:noreply, socket}
  end

  defp committed(socket, user, %Action{intent: intent, result: nil}) do
    message = %{role: :assistant, text: safe("Done.", user.show_nutrition)}

    {:noreply,
     socket |> assign(:state, next_state(socket.assigns.state, intent, nil)) |> append(message)}
  end

  defp hold_proposal(socket, "plan.propose", %Result{kind: :plan_proposal, value: proposal}) do
    messages =
      Enum.map(socket.assigns.messages, fn message ->
        Map.put(message, :proposal_live, false)
      end)

    socket
    |> assign(:messages, messages)
    |> assign(:pending_proposal, proposal)
    |> mark_live_proposal()
  end

  defp hold_proposal(socket, "plan.propose", %Result{kind: :plan_applied}) do
    socket
    |> assign(:pending_proposal, nil)
    |> mark_stale_proposals()
  end

  defp hold_proposal(socket, _intent, _result), do: socket

  defp mark_live_proposal(socket) do
    case socket.assigns.messages do
      [message | rest] ->
        assign(socket, :messages, [Map.put(message, :proposal_live, true) | rest])

      [] ->
        socket
    end
  end

  defp mark_stale_proposals(socket) do
    assign(
      socket,
      :messages,
      Enum.map(socket.assigns.messages, &Map.put(&1, :proposal_live, false))
    )
  end

  defp hold_preference(socket, %Result{kind: :preference_draft, value: body})
       when is_binary(body) do
    messages =
      socket.assigns.messages
      |> Enum.with_index()
      |> Enum.map(fn {message, index} ->
        Map.put(message, :preference_live, index == 0 and message.card_kind == :preference_draft)
      end)

    socket
    |> assign(:messages, messages)
    |> assign(:preference_draft, %{body: body})
  end

  defp hold_preference(socket, _result), do: socket

  defp hold_recipe_draft(socket, %Result{kind: :recipe_draft, value: draft}) when is_map(draft) do
    socket
    |> assign(:pending_recipe, draft)
    |> mark_recipe_draft_live()
  end

  defp hold_recipe_draft(socket, _result), do: socket

  defp mark_recipe_draft_live(socket) do
    case socket.assigns.messages do
      [message | rest] -> assign(socket, :messages, [Map.put(message, :recipe_live, true) | rest])
      [] -> socket
    end
  end

  defp mark_recipe_draft_stale(socket) do
    assign(
      socket,
      :messages,
      Enum.map(socket.assigns.messages, &Map.put(&1, :recipe_live, false))
    )
  end

  defp save_recipe_draft(socket, user) do
    case socket.assigns.pending_recipe do
      %{} = draft ->
        case Handlers.save_recipe_draft(draft, user) do
          {:ok, %Result{} = result} ->
            {:noreply,
             socket
             |> assign(:pending_recipe, nil)
             |> mark_recipe_draft_stale()
             |> append(card_message(result, user.show_nutrition))}

          {:clarify, reason} ->
            clarified(socket, reason, user.show_nutrition)

          {:error, :forbidden} ->
            unauthenticated(socket)

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, "Could not save that recipe.")}
        end

      _ ->
        {:noreply, put_flash(socket, :error, "There is no recipe draft waiting.")}
    end
  end

  defp mark_preference_stale(socket) do
    assign(
      socket,
      :messages,
      Enum.map(socket.assigns.messages, &Map.put(&1, :preference_live, false))
    )
  end

  defp answered(socket, reply, show_nutrition) do
    # The model reply was filtered for the flag captured when the turn started.
    # Re-filter against the freshly authorized flag: a flag change while the
    # task was in flight must not append prose that is now hidden.
    {text, state_extra} =
      case Nutrition.filter(reply, show_nutrition: show_nutrition) do
        {:ok, safe} ->
          {safe, %{}}

        {:blocked, _reason} ->
          {"That answer is hidden under your current nutrition settings. Ask again if you still need it.",
           %{cleared: true}}
      end

    socket =
      socket
      |> assign(
        :state,
        Map.merge(socket.assigns.state, Map.put(state_extra, :last_intent, "qa.general"))
      )
      |> append(%{role: :assistant, kind: :prose, text: format_prose(text)})

    {:noreply, socket}
  end

  # Models occasionally return inline enumerations ("(1) ... (2) ...") in one
  # paragraph. Break those into a real Markdown list before rendering so the
  # chat bubble stays scannable even when the model ignores formatting hints.
  defp format_prose(text) when is_binary(text) do
    text
    |> String.replace(~r/\r\n?/u, "\n")
    |> String.trim()
    |> break_inline_numbered_items()
  end

  defp format_prose(_text), do: ""

  defp break_inline_numbered_items(text) do
    if inline_numbered_items?(text), do: split_inline_numbered_items(text) || text, else: text
  end

  defp inline_numbered_items?(text) do
    not Regex.match?(~r/^\s*(?:\d+[.)]|[-*+])\s+/mu, text) and
      Regex.match?(~r/\(1\)\s+\S/u, text) and Regex.match?(~r/\(2\)\s+\S/u, text)
  end

  defp split_inline_numbered_items(text) do
    parts = Regex.split(~r/\s+(?=\(\d+\)\s+)/u, text, trim: true)
    {intro_parts, item_parts} = Enum.split_while(parts, &(not numbered_item?(&1)))

    if valid_numbered_items?(item_parts) do
      intro = Enum.join(intro_parts, "\n\n")
      list = Enum.map_join(item_parts, "\n", &number_inline_item/1)
      if intro == "", do: list, else: intro <> "\n\n" <> list
    end
  end

  defp valid_numbered_items?(item_parts) do
    numbers = Enum.map(item_parts, &item_number/1)

    length(item_parts) >= 2 and Enum.all?(numbers) and
      numbers == Enum.to_list(1..length(numbers))
  end

  defp numbered_item?(part), do: Regex.match?(~r/^\(\d+\)\s+/u, part)

  defp item_number(part) do
    case Regex.run(~r/^\((\d+)\)\s+/u, part) do
      [_, number] -> String.to_integer(number)
      _other -> nil
    end
  end

  defp number_inline_item(part),
    do: Regex.replace(~r/^\((\d+)\)\s+/u, part, "\\1. ")

  defp clarified(socket, reason, show_nutrition) do
    socket = drop_dead_proposal(socket, reason)
    text = clarify_text(reason, show_nutrition)
    {:noreply, append(socket, %{role: :assistant, text: text})}
  end

  # A proposal that can no longer be applied must not stay clickable: every
  # further press would repeat the same clarify.
  defp drop_dead_proposal(socket, reason)
       when reason in [:stale_proposal, :week_plan_not_found, :apply_failed] do
    state = Map.put(socket.assigns.state, :proposal_pending, false)

    socket
    |> assign(:state, state)
    |> assign(:pending_proposal, nil)
    |> mark_stale_proposals()
  end

  defp drop_dead_proposal(socket, _reason), do: socket

  defp rejected(socket, reason, show_nutrition) do
    text = reject_text(reason, show_nutrition)
    {:noreply, append(socket, %{role: :assistant, text: text})}
  end

  defp apply_pending(socket, user) do
    case socket.assigns.pending_proposal do
      %Mise.Planner.Proposal{} = proposal ->
        case Handlers.apply_proposal(proposal, user) do
          {:ok, %Result{} = result} ->
            socket =
              socket
              |> assign(:state, next_state(socket.assigns.state, "plan.propose", result))
              |> assign(:pending_proposal, nil)
              |> mark_stale_proposals()
              |> append(card_message(result, user.show_nutrition))

            {:noreply, socket}

          {:clarify, reason} ->
            clarified(socket, reason, user.show_nutrition)

          {:error, :forbidden} ->
            unauthenticated(socket)
        end

      nil ->
        {:noreply, put_flash(socket, :error, "There is no proposal waiting.")}
    end
  end

  defp discard_pending(socket) do
    socket =
      socket
      |> assign(:pending_proposal, nil)
      |> assign(
        :state,
        Map.merge(socket.assigns.state, %{proposal_pending: false, last_intent: nil})
      )
      |> mark_stale_proposals()
      |> append(%{role: :system, text: "Proposal discarded. Nothing was written."})

    {:noreply, socket}
  end

  defp approve_preference_draft(socket, user) do
    case socket.assigns.preference_draft do
      %{body: body} ->
        case Handlers.approve_preference(body, user) do
          {:ok, _statement} ->
            {:noreply,
             socket
             |> assign(:preference_draft, nil)
             |> mark_preference_stale()
             |> append(%{role: :system, text: "Preference statement approved and frozen."})}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, "Could not freeze that statement.")}
        end

      _none ->
        {:noreply, put_flash(socket, :error, "There is no statement waiting.")}
    end
  end

  defp unauthenticated(socket) do
    {:noreply, put_flash(socket, :error, "Sign in to continue.")}
  end

  # ---------------------------------------------------------------------------
  # Conversation state
  # ---------------------------------------------------------------------------

  defp next_state(state, "plan.propose", %Result{kind: :plan_proposal, data: data}) do
    Map.merge(state, %{
      last_intent: "plan.propose",
      proposal_pending: true,
      week_plan_id: data.week_plan_id,
      week_start: data.week_start
    })
  end

  defp next_state(state, "plan.propose", %Result{kind: :plan_applied, data: data}) do
    Map.merge(state, %{
      last_intent: "plan.propose",
      proposal_pending: false,
      week_plan_id: data.week_plan_id,
      week_start: data.week_start
    })
  end

  defp next_state(state, "plan.approve", %Result{kind: :plan_approved, data: data}) do
    Map.merge(state, %{
      last_intent: "plan.approve",
      week_plan_id: data.week_plan_id,
      week_start: data.week_start
    })
  end

  defp next_state(state, "plan.edit_slot", %Result{kind: :slot_updated, data: data}) do
    Map.merge(state, %{
      last_intent: "plan.edit_slot",
      week_plan_id: data.week_plan_id,
      week_start: data.week_start
    })
  end

  defp next_state(state, intent, %Result{data: %{week_plan_id: id, week_start: week_start}})
       when intent in ["availability.set", "availability.override_week"] do
    Map.merge(state, %{
      last_intent: intent,
      week_plan_id: id,
      week_start: week_start
    })
  end

  defp next_state(state, intent, _result), do: Map.put(state, :last_intent, intent)

  # ---------------------------------------------------------------------------
  # Card text
  # ---------------------------------------------------------------------------

  defp card_message(%Result{kind: :recipe_matches, data: data} = result, show_nutrition) do
    subject =
      if data.query == "",
        do: "Recent recipes",
        else: "Recipes matching “#{data.query}”"

    result
    |> message("#{subject}.", show_nutrition, nil)
    |> Map.put(:recipes, data.recipes)
  end

  defp card_message(%Result{kind: :recipe_adapted, data: data} = result, show_nutrition) do
    lines =
      case data.rows do
        [] -> "No ingredient amounts to scale."
        rows -> Enum.map_join(rows, "\n", &("• " <> adapt_row_text(&1)))
      end

    text =
      "Scaled #{data.title} to #{data.target_servings} portions " <>
        "(from #{data.base_servings}). Nothing was saved.\n" <> lines

    result
    |> message(text, show_nutrition, nil)
    |> Map.put(:recipes, [
      %{id: data.recipe_id, title: data.title, cuisine: nil, minutes: 0}
    ])
  end

  defp card_message(%Result{kind: :web_recipe_matches, data: data} = result, show_nutrition) do
    text =
      "Web suggestions for “#{data.query}”. Open one to review the import before saving. " <>
        "Nothing has been fetched yet."

    result
    |> message(text, show_nutrition, nil)
    |> Map.put(:web_candidates, data.candidates)
  end

  defp card_message(%Result{kind: :import_url_ready, data: data} = result, show_nutrition) do
    text =
      "Open the import review to fetch and check this page. Nothing has been fetched or saved yet."

    result
    |> message(text, show_nutrition, nil)
    |> Map.put(:import_url, data.url)
  end

  defp card_message(%Result{kind: :import_photo_ready} = result, show_nutrition) do
    text =
      "Open the import page and choose a cookbook photo. Parsing and confirmation happen there."

    result
    |> message(text, show_nutrition, nil)
    |> Map.put(:import_photo, true)
  end

  defp card_message(%Result{kind: :preference_draft, data: data} = result, show_nutrition) do
    text =
      "Draft preference statement. Approve it to freeze it, or edit your settings first.\n\n" <>
        data.body

    result
    |> message(text, show_nutrition, nil)
    |> Map.put(:preference_live, true)
  end

  defp card_message(%Result{kind: :profile_goals_set, data: data} = result, show_nutrition) do
    message(
      result,
      "Goal set to #{data.goal}. Your planner now uses your targets.",
      show_nutrition,
      nil
    )
  end

  defp card_message(%Result{kind: :recipe_updated, data: data} = result, show_nutrition) do
    text = "Updated #{data.title}. Changed: #{Enum.join(data.fields, ", ")}."

    result
    |> message(text, show_nutrition, nil)
    |> Map.put(:recipes, [recipe_link(data.recipe_id, data.title)])
  end

  defp card_message(%Result{kind: :recipe_paired, data: data} = result, show_nutrition) do
    text = "Linked #{data.recipe_title} #{data.link_label} #{data.target_title}."

    result
    |> message(text, show_nutrition, nil)
    |> Map.put(:recipes, [recipe_link(data.recipe_id, data.recipe_title)])
  end

  defp card_message(%Result{kind: :recipe_split, data: data} = result, show_nutrition) do
    text =
      "Split #{data.parent_title} into #{Enum.join(data.components, ", ")}. " <>
        "Each component is a separate recipe; add its ingredients and instructions."

    result
    |> message(text, show_nutrition, nil)
    |> Map.put(:recipes, [recipe_link(data.recipe_id, data.parent_title)])
  end

  defp card_message(%Result{kind: :recipe_draft, data: data} = result, show_nutrition) do
    draft = data.draft

    lines =
      [
        "Recipe draft: #{draft[:title]}",
        draft[:raw_ingredients] && Enum.map_join(draft[:raw_ingredients], "\n", &("• " <> &1)),
        draft[:instructions]
      ]
      |> Enum.reject(&(&1 in [nil, ""]))

    result
    |> message(
      Enum.join(lines, "\n\n") <> "\n\nNothing is saved until you press Save recipe.",
      show_nutrition,
      nil
    )
  end

  defp card_message(%Result{kind: :recipe_created, data: data} = result, show_nutrition) do
    result
    |> message("Saved recipe #{data.title}.", show_nutrition, nil)
    |> Map.put(:recipes, [recipe_link(data.recipe_id, data.title)])
  end

  defp card_message(%Result{kind: :plan_proposal, data: data} = result, show_nutrition) do
    lines =
      Enum.map(data.meals, fn meal ->
        "#{Calendar.strftime(meal.date, "%a %d %b")} · #{meal.label}: " <>
          "#{meal.dish || "recipe unavailable"} (#{portion_label(meal.portions)})"
      end)

    text =
      [
        "Proposed plan for the week of #{Calendar.strftime(data.week_start, "%d %b")}: " <>
          "nothing applied yet.",
        Enum.join(lines, "\n"),
        waste_line(data),
        approval_line(data.blocking)
      ]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join("\n")

    message(result, text, show_nutrition, data.week_start)
  end

  defp card_message(%Result{kind: :plan_applied, data: data} = result, show_nutrition) do
    text =
      "Applied the proposal to the week of #{Calendar.strftime(data.week_start, "%d %b")} " <>
        "(#{data.updated} slot(s) updated).\n" <>
        "The plan is a draft: approval still checks slot readiness and the waste panel, " <>
        "so say “approve the plan” when it looks right." <>
        shopping_note(data.shopping)

    message(result, text, show_nutrition, data.week_start)
  end

  defp card_message(%Result{kind: :plan_approved, data: data} = result, show_nutrition) do
    text =
      "Plan approved for the week of #{Calendar.strftime(data.week_start, "%d %b")} " <>
        "by #{data.approved_by}." <>
        shopping_note(data.shopping)

    message(result, text, show_nutrition, data.week_start)
  end

  defp card_message(%Result{kind: :slot_updated, data: data} = result, show_nutrition) do
    text =
      "Slot updated: #{Calendar.strftime(data.date, "%a %d %b")} · #{data.label}. " <>
        "Any approval was cleared and the shopping list was reconciled."

    message(result, text, show_nutrition, data.week_start)
  end

  defp card_message(%Result{kind: :availability_set, data: data} = result, show_nutrition) do
    scope = when_text(data.days, data.meals)

    text =
      if data.added == 0 do
        "#{scope} already had slots this week, so nothing changed."
      else
        "Added #{data.added} slot(s) for the week of " <>
          "#{Calendar.strftime(data.week_start, "%d %b")}: #{scope}. " <>
          "Assign recipes and cooks on the planner page."
      end

    message(result, text, show_nutrition, data.week_start)
  end

  defp card_message(%Result{kind: :availability_overridden, data: data} = result, show_nutrition) do
    scope = when_text(data.days, data.meals)

    changed =
      if data.changed == 0 do
        "Nothing changed."
      else
        "#{data.changed} slot(s) marked as skipped; any approval was cleared."
      end

    already =
      if data.already > 0 do
        " #{data.already} slot(s) were already skipped."
      else
        ""
      end

    message(
      result,
      "Skipped #{scope} for the week of #{Calendar.strftime(data.week_start, "%d %b")}. " <>
        changed <> already,
      show_nutrition,
      data.week_start
    )
  end

  defp card_message(%Result{kind: :waste_resolved, data: data} = result, show_nutrition) do
    text =
      "Accepted #{data.accepted} waste row(s). " <>
        if(data.remaining == 0,
          do: "The waste panel is clear.",
          else: "#{data.remaining} blocking item(s) remain before approval."
        )

    message(result, text, show_nutrition, nil)
  end

  defp card_message(%Result{kind: :shopping_added, data: data} = result, show_nutrition) do
    message(result, "Added #{item_label(data)} to the shopping list.", show_nutrition, nil)
  end

  defp card_message(%Result{kind: :shopping_checked, data: data} = result, show_nutrition) do
    text =
      case data.status do
        :already_checked -> "#{data.name} was already marked as bought. Nothing changed."
        _other -> "Marked #{data.name} as bought."
      end

    message(result, text, show_nutrition, nil)
  end

  defp card_message(%Result{kind: :shopping_removed, data: data} = result, show_nutrition) do
    message(result, "Removed #{data.name} from the shopping list.", show_nutrition, nil)
  end

  defp card_message(%Result{kind: :shopping_moved, data: data} = result, show_nutrition) do
    message(result, "Moved #{data.name} to #{data.category}.", show_nutrition, nil)
  end

  defp card_message(%Result{} = result, show_nutrition) do
    message(result, "Done.", show_nutrition, nil)
  end

  defp adapt_row_text(row) do
    amount =
      [row.quantity, row.unit]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(" ")

    text = if amount == "", do: row.name, else: "#{amount} #{row.name}"

    if row.notes, do: "#{text} (#{row.notes})", else: text
  end

  defp recipe_link(id, title), do: %{id: id, title: title, cuisine: nil, minutes: 0}

  defp message(%Result{kind: kind}, text, show_nutrition, week_start) do
    %{
      role: :assistant,
      kind: :card,
      card_kind: kind,
      text: safe(text, show_nutrition),
      week_start: week_start,
      proposal_live: false,
      recipes: []
    }
  end

  defp item_label(data) do
    [format_quantity(data.quantity), data.unit, data.name]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" ")
  end

  defp when_text(days, meals) do
    day_text =
      days
      |> Enum.map(fn day -> "#{day.label} #{Calendar.strftime(day.date, "%d %b")}" end)
      |> join_with_and()

    "#{Enum.join(meals, ", ")} on #{day_text}"
  end

  defp join_with_and([]), do: ""
  defp join_with_and([one]), do: one
  defp join_with_and([first, second]), do: "#{first} and #{second}"
  defp join_with_and(many), do: Enum.join(many, ", ")

  defp portion_label(1), do: "1 portion"
  defp portion_label(count), do: "#{count} portions"

  defp waste_line(%{waste_g: waste_g, surplus_portions: surplus}) do
    "#{waste_g} g perishable waste · #{surplus} unclaimed extra portion(s)."
  end

  defp approval_line(0), do: "The waste panel is clear, so approval can be requested."
  defp approval_line(count), do: "#{count} blocking waste row(s) to resolve before approval."

  defp shopping_note(%{status: :ok, stats: stats}) do
    "\nShopping list: #{stats.added} added, #{stats.updated} updated, " <>
      "#{stats.removed} removed, #{stats.kept} bought item(s) kept."
  end

  defp shopping_note(%{status: :failed}) do
    "\nThe change was saved, but the shopping list could not be refreshed."
  end

  defp shopping_note(_other), do: ""

  # ---------------------------------------------------------------------------
  # Clarify / reject text
  # ---------------------------------------------------------------------------

  defp clarify_text({:approval_blocked, rows}, show_nutrition) do
    lines = Enum.map(rows, &"• #{&1.message}")

    safe("The plan can't be approved yet:\n" <> Enum.join(lines, "\n"), show_nutrition)
  end

  defp clarify_text({:ambiguous_waste, rows}, show_nutrition) do
    lines = Enum.map(rows, &"• #{&1.message}")

    safe(
      "There are several open waste rows, so nothing was accepted blindly. " <>
        "Say which row to accept, or open the planner page:\n" <> Enum.join(lines, "\n"),
      show_nutrition
    )
  end

  # A changeset field is internal vocabulary. Ask the question the user can
  # actually answer instead of echoing "week_plan_id can't be blank". Each answer
  # is itself a complete command, because the surface does not keep a pending
  # clarification to fill from a bare "next week".
  defp clarify_text({:invalid_action, errors}, show_nutrition) do
    safe(invalid_action_text(errors), show_nutrition)
  end

  defp clarify_text({:nutrition_blocked, _reason}, _show_nutrition) do
    "I can't help with nutrition details. Ask me about technique, timing, or substitutions."
  end

  defp clarify_text({:model_unavailable, :missing_api_key}, show_nutrition) do
    safe(
      "The language model isn't configured right now, so I can't answer that. " <>
        "Lists, recipes and local actions still work.",
      show_nutrition
    )
  end

  defp clarify_text({:model_unavailable, :rate_limited}, show_nutrition) do
    safe(
      "The language model is rate limited right now. Try again in a moment.",
      show_nutrition
    )
  end

  defp clarify_text({:model_unavailable, _reason}, show_nutrition) do
    safe("I couldn't reach the language model. Try again in a moment.", show_nutrition)
  end

  defp clarify_text(:empty_answer, show_nutrition) do
    safe("I didn't get a usable answer. Try asking a different way.", show_nutrition)
  end

  defp clarify_text({:invalid_output, _reason}, show_nutrition) do
    safe(
      "I couldn't turn that answer into something usable. Try rephrasing your question.",
      show_nutrition
    )
  end

  defp clarify_text({:unsupported_waste_resolution, _action}, show_nutrition) do
    safe(
      "Only accepting a waste row is supported from chat. " <>
        "Edit the plan on the planner page instead.",
      show_nutrition
    )
  end

  defp clarify_text({:recipe_draft_unavailable, _reason}, show_nutrition) do
    safe(
      "I couldn't draft that recipe right now. You can paste a recipe URL or add it by hand.",
      show_nutrition
    )
  end

  defp clarify_text(:recipe_draft_invalid, show_nutrition) do
    safe("I couldn't save that recipe draft. Try describing it again.", show_nutrition)
  end

  defp clarify_text(:handler_unavailable, show_nutrition) do
    safe(
      "I can't do that from chat yet. Use the matching page in the header; nothing was changed.",
      show_nutrition
    )
  end

  defp clarify_text(:low_confidence, show_nutrition) do
    safe("I'm not sure what you mean yet. Could you say it a different way?", show_nutrition)
  end

  defp clarify_text(:no_recipe_matches, show_nutrition) do
    safe(
      "I couldn't find a recipe for that. Try a shorter search, or browse the recipes page.",
      show_nutrition
    )
  end

  defp clarify_text({:ambiguous_recipe, titles}, show_nutrition) do
    safe(
      "I found more than one recipe for that: #{Enum.join(titles, ", ")}. " <>
        "Say the full recipe title.",
      show_nutrition
    )
  end

  defp clarify_text(:recipe_required, show_nutrition) do
    safe("Which recipe should I scale? Say its name.", show_nutrition)
  end

  defp clarify_text(:recipe_servings_unknown, show_nutrition) do
    safe(
      "That recipe has no serving count, so I can't scale it. Set servings on the recipe page.",
      show_nutrition
    )
  end

  defp clarify_text(:recipe_edit_invalid, show_nutrition) do
    safe(
      "I couldn't save that recipe change. Check the title, role and servings.",
      show_nutrition
    )
  end

  defp clarify_text(:recipe_edit_failed, show_nutrition) do
    safe("I couldn't update that recipe. Nothing was changed.", show_nutrition)
  end

  defp clarify_text(:recipe_pair_self, show_nutrition) do
    safe("A recipe can't be paired with itself.", show_nutrition)
  end

  defp clarify_text(:recipe_pair_invalid, show_nutrition) do
    safe("That link already exists or the link type is not valid.", show_nutrition)
  end

  defp clarify_text(:recipe_pair_failed, show_nutrition) do
    safe("I couldn't link those recipes. Nothing was changed.", show_nutrition)
  end

  defp clarify_text(:recipe_split_invalid, show_nutrition) do
    safe(
      "I couldn't split that recipe. Each component needs a title and a valid role.",
      show_nutrition
    )
  end

  defp clarify_text(:recipe_split_failed, show_nutrition) do
    safe("I couldn't split that recipe. Nothing was changed.", show_nutrition)
  end

  defp clarify_text(:invalid_split_components, show_nutrition) do
    safe(
      "Say the recipe and its parts, for example “split lasagna into pasta and sauce”.",
      show_nutrition
    )
  end

  defp clarify_text(:no_ingredient_matches, show_nutrition) do
    safe("I couldn't find that ingredient in the catalog.", show_nutrition)
  end

  defp clarify_text(:unsupported_link_type, show_nutrition) do
    safe("Use a pairing, served with, or substitute link.", show_nutrition)
  end

  defp clarify_text(:unsupported_link_target, show_nutrition) do
    safe("Links can point at a recipe or a catalog ingredient.", show_nutrition)
  end

  defp clarify_text(:link_target_required, show_nutrition) do
    safe("What should I link that recipe to?", show_nutrition)
  end

  defp clarify_text(:no_web_matches, show_nutrition) do
    safe(
      "I couldn't find web recipe suggestions for that. Try a different dish, or browse " <>
        "the recipes page.",
      show_nutrition
    )
  end

  defp clarify_text(:web_discovery_unavailable, show_nutrition) do
    safe(
      "Web recipe discovery needs the language model, which isn't available right now. " <>
        "Local search still works without it.",
      show_nutrition
    )
  end

  defp clarify_text({:recipe_url_rejected, :private_host}, show_nutrition) do
    safe(
      "Private and loopback addresses can't be imported. Use a public recipe page.",
      show_nutrition
    )
  end

  defp clarify_text({:recipe_url_rejected, _reason}, show_nutrition) do
    safe("That import URL is not valid. Use a public http(s) recipe page.", show_nutrition)
  end

  defp clarify_text(:no_recipes_to_plan, show_nutrition) do
    safe(
      "There are no recipes available to plan with yet. Add or review recipes first.",
      show_nutrition
    )
  end

  defp clarify_text(:week_plan_not_found, show_nutrition) do
    safe("I couldn't find that week's plan. Start it from the planner page.", show_nutrition)
  end

  defp clarify_text(:week_start_required, show_nutrition) do
    safe("Which week should I plan? Say “plan this week” or “plan next week”.", show_nutrition)
  end

  defp clarify_text(:week_start_failed, show_nutrition) do
    safe("I couldn't open that week. Nothing was changed.", show_nutrition)
  end

  defp clarify_text(:no_pending_proposal, show_nutrition) do
    safe("There is no proposal waiting. Ask me to plan a week first.", show_nutrition)
  end

  defp clarify_text(:apply_needs_confirmation, show_nutrition) do
    safe(
      "Applying a proposal needs your explicit confirmation. " <>
        "Press Apply on the proposal card, or answer “yes” to it.",
      show_nutrition
    )
  end

  defp clarify_text(:proposal_failed, show_nutrition) do
    safe(
      "I couldn't build a proposal for that week. Try again from the planner page.",
      show_nutrition
    )
  end

  defp clarify_text(:slot_overrides_unsupported, show_nutrition) do
    safe(
      "Changing individual slots during a proposal isn't supported from chat yet. " <>
        "Nothing was written; edit the slot on the planner page.",
      show_nutrition
    )
  end

  defp clarify_text(:stale_proposal, show_nutrition) do
    safe("That proposal is out of date. Ask me to plan the week again.", show_nutrition)
  end

  defp clarify_text(:apply_failed, show_nutrition) do
    safe("I couldn't apply that proposal. Nothing was written.", show_nutrition)
  end

  defp clarify_text(:approval_failed, show_nutrition) do
    safe("I couldn't approve that plan. Nothing was changed.", show_nutrition)
  end

  defp clarify_text(:slot_not_found, show_nutrition) do
    safe("I couldn't find that slot.", show_nutrition)
  end

  defp clarify_text(:no_matching_slots, show_nutrition) do
    safe(
      "Those meals are not on this week's plan yet. Add the slots on the planner page first.",
      show_nutrition
    )
  end

  defp clarify_text(:unsupported_availability_source, show_nutrition) do
    safe(
      "Only skipping a meal is supported from chat. Edit the slot on the planner page " <>
        "for other changes.",
      show_nutrition
    )
  end

  defp clarify_text(:availability_failed, show_nutrition) do
    safe("I couldn't update this week's plan. Nothing further was changed.", show_nutrition)
  end

  defp clarify_text(:stale_slot_reference, show_nutrition) do
    safe("A member or recipe was removed. Reload the planner and retry.", show_nutrition)
  end

  defp clarify_text(:audit_unavailable, show_nutrition) do
    safe("The waste audit could not be read. Open the planner page.", show_nutrition)
  end

  defp clarify_text(:no_waste_resolution, show_nutrition) do
    safe("Tell me which waste row to accept.", show_nutrition)
  end

  defp clarify_text(:waste_reason_required, show_nutrition) do
    safe("Tell me why you're accepting the waste so the reason can be recorded.", show_nutrition)
  end

  defp clarify_text(:waste_row_not_blocking, show_nutrition) do
    safe("That waste row is no longer blocking. Nothing changed.", show_nutrition)
  end

  defp clarify_text(:waste_resolution_partial, show_nutrition) do
    safe(
      "The waste panel changed while I was recording that. Some rows may already " <>
        "be accepted; reload the planner page to see the current panel.",
      show_nutrition
    )
  end

  defp clarify_text(:item_name_required, show_nutrition) do
    safe("What should I add to the list?", show_nutrition)
  end

  defp clarify_text(:item_not_added, show_nutrition) do
    safe("I couldn't add that item. Nothing was changed.", show_nutrition)
  end

  defp clarify_text(:item_not_found, show_nutrition) do
    safe("I couldn't find that item on the shopping list.", show_nutrition)
  end

  defp clarify_text(:item_changed, show_nutrition) do
    safe(
      "Someone else changed that item. Reload the shopping list and try again.",
      show_nutrition
    )
  end

  defp clarify_text({:ambiguous_item, count}, show_nutrition) do
    safe(
      "There are #{count} items with that name, so nothing was changed. " <>
        "Pick one on the shopping list.",
      show_nutrition
    )
  end

  defp clarify_text(:item_not_removed, show_nutrition) do
    safe("I couldn't remove that item. Nothing was changed.", show_nutrition)
  end

  defp clarify_text(:item_not_moved, show_nutrition) do
    safe("I couldn't move that item. Nothing was changed.", show_nutrition)
  end

  defp clarify_text(:unknown_category, show_nutrition) do
    safe("I don't know that category. Use one of the shopping list categories.", show_nutrition)
  end

  defp clarify_text(:plan_generated_item, show_nutrition) do
    safe(
      "That item comes from the approved plan, so I can't change it directly. " <>
        "Unapprove or edit the plan instead.",
      show_nutrition
    )
  end

  defp clarify_text(:nutrition_hidden, _show_nutrition) do
    "Goals need nutrition display turned on. You can change that in Settings."
  end

  defp clarify_text(:goal_profile_incomplete, show_nutrition) do
    safe(
      "I need your body metrics or daily targets before I can set a goal. " <>
        "Open Configure from the menu, add them, then ask again.",
      show_nutrition
    )
  end

  defp clarify_text(_reason, show_nutrition) do
    safe("I couldn't complete that. Nothing was changed.", show_nutrition)
  end

  defp invalid_action_text(errors) do
    day_meal =
      "Which day and meal? For example, “I'm cooking dinner on Tuesday” or " <>
        "“skip breakfast on Friday”."

    [
      {:week_start, "Which week should I plan? Say “plan this week” or “plan next week”."},
      {:week_plan_id, "Which plan? Say “plan next week” first, then “approve the plan”."},
      {:slot_id, "Which slot should I change? Open the planner page to edit it."},
      {:days, day_meal},
      {:slot_types, day_meal},
      {:servings,
       "How many servings should it make? For example, “scale onion soup to 4 servings”."},
      {:item_id, "Which item? Say the action and the item, for example “check off milk”."},
      {:name, "Which item? Say the action and the item, for example “check off milk”."},
      {:message, "Tell me what you'd like your preference statement to say."},
      {:question, "What would you like to ask?"},
      {:url, "Share a public http(s) recipe link."},
      {:query, "Which recipe do you mean? Say its name."},
      {:recipe_id, "Which recipe do you mean? Say its name."},
      {:parent_recipe_id, "Which recipe should I split? Say its name."},
      {:target_query, "What should I link that recipe to?"},
      {:target_id, "What should I link that recipe to?"},
      {:target_type, "Should that link point at a recipe or an ingredient?"},
      {:link_type, "How should the recipes be linked: pairing, served with, or substitute?"},
      {:changes, "What should I change?"},
      {:components,
       "Say the recipe and its parts, for example “split lasagna into pasta and sauce”."},
      {:goal, "Which goal should I set? Say maintain, bulk, or cut."},
      {:sex, "Check the profile details in Configure."},
      {:age, "Check the age in your profile."},
      {:height_cm, "Check the height in your profile."},
      {:weight_kg, "Check the weight in your profile."},
      {:target_kcal, "Check the goal details in Configure."},
      {:target_protein_g, "Check the goal details in Configure."},
      {:target_carbs_g, "Check the goal details in Configure."},
      {:target_fat_g, "Check the goal details in Configure."},
      {:category, "Which shopping category should it go in?"},
      {:meal_type, "Which meal is that for? Breakfast, lunch, dinner or snacks."},
      {:slot_date, "Which day is that for?"},
      {:mode, "Is that for eating or cooking?"},
      {:source, "Should that be planned, leftovers, or skipped?"},
      {:slot_overrides,
       "Changing individual slots during a proposal isn't supported from chat yet. Open the planner page."},
      {:override_notes, "Add a short note for that change."},
      {:apply, "Should I apply that proposal?"},
      {:resolutions, "Which waste row should I accept?"},
      {:upload_id, "Open the import page and choose a photo."}
    ]
    |> Enum.find_value(fn {key, text} -> if Map.has_key?(errors, key), do: text end)
    |> case do
      nil ->
        "I need a bit more detail to do that. Tell me what you'd like to change or ask a question."

      text ->
        text
    end
  end

  defp reject_text(:forbidden, show_nutrition) do
    safe("That action isn't allowed for your account. Nothing was changed.", show_nutrition)
  end

  defp reject_text(:handler_failed, show_nutrition) do
    safe("Something went wrong and nothing was changed. Try again.", show_nutrition)
  end

  defp reject_text(_reason, show_nutrition) do
    safe("I can't do that from chat. Nothing was changed.", show_nutrition)
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp append(socket, message) do
    message =
      message
      |> Map.put_new(:id, System.unique_integer([:positive]))
      |> Map.put_new(:kind, :text)
      |> Map.put_new(:card_kind, nil)
      |> Map.put_new(:week_start, nil)
      |> Map.put_new(:proposal_live, false)
      |> Map.put_new(:recipes, [])
      |> Map.put_new(:web_candidates, [])
      |> Map.put_new(:import_url, nil)
      |> Map.put_new(:import_photo, false)
      |> Map.put_new(:preference_live, false)

    assign(socket, :messages, Enum.take([message | socket.assigns.messages], @message_cap))
  end

  defp clear_model_prose(socket) do
    messages = Enum.reject(socket.assigns.messages, &(&1.kind != :card and &1.role == :assistant))

    # One note, not one per broadcast; and the cap holds here too.
    messages =
      case messages do
        [%{role: :system, text: @cleared_note} | _rest] -> messages
        _other -> [system_note(@cleared_note) | messages]
      end

    assign(socket, :messages, Enum.take(messages, @message_cap))
  end

  defp system_note(text) do
    %{role: :system, kind: :text, text: text}
    |> Map.put_new(:id, System.unique_integer([:positive]))
    |> Map.put_new(:card_kind, nil)
    |> Map.put_new(:week_start, nil)
    |> Map.put_new(:proposal_live, false)
    |> Map.put_new(:recipes, [])
    |> Map.put_new(:web_candidates, [])
    |> Map.put_new(:import_url, nil)
    |> Map.put_new(:import_photo, false)
    |> Map.put_new(:preference_live, false)
  end

  # Card and clarify text is deterministic or user-supplied, but a user or a
  # model-proposed entity can still carry nutrition language. Filtering the
  # composed string keeps the boundary single-entry, as with Waste.safe_name.
  defp safe(text, true), do: text

  defp safe(text, _show_nutrition) do
    case Nutrition.filter(text, show_nutrition: false) do
      {:ok, filtered} -> filtered
      {:blocked, _reason} -> "Done. Nothing nutrition-related can be shown here."
    end
  end

  defp normalize(text) when is_binary(text) do
    text |> String.trim() |> String.slice(0, @max_message)
  end

  defp normalize(_text), do: ""

  defp format_quantity(nil), do: nil
  defp format_quantity(%Decimal{} = quantity), do: Decimal.to_string(quantity, :normal)
  defp format_quantity(quantity), do: to_string(quantity)
end

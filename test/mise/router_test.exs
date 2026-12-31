defmodule Mise.RouterTest do
  use Mise.DataCase, async: false

  alias Mise.Llm
  alias Mise.Llm.Fixture
  alias Mise.Router
  alias Mise.Router.{Action, Intent, TurnLog, Validator}
  alias Mise.Week

  setup do
    Fixture.reset()
    previous = Application.get_env(:mise, :llm_fixture, %{})

    on_exit(fn ->
      Application.put_env(:mise, :llm_fixture, previous)
      Fixture.reset()
    end)

    Application.put_env(:mise, :llm_fixture, %{})
    :ok
  end

  describe "classifier rules" do
    test "parses a shopping add with quantity and unit" do
      assert {:ok, %Intent{} = intent} = Router.classify("add 2 kg onions")

      assert intent.kind == "shopping.add"
      assert intent.entities.name == "onions"
      assert intent.entities.quantity == "2"
      assert intent.entities.unit == "kg"
      assert intent.source == :rule
      assert is_binary(intent.trace_id)
    end

    test "parses shopping items without a quantity and strips day context" do
      assert {:ok, intent} = Router.classify("we need Z for Sunday")
      assert intent.kind == "shopping.add"
      assert intent.entities.name == "Z"
      refute Map.has_key?(intent.entities, :quantity)
    end

    test "classifies check, remove and category moves" do
      assert {:ok, %{kind: "shopping.check", entities: %{name: "milk"}}} =
               Router.classify("check off milk")

      assert {:ok, %{kind: "shopping.remove", entities: %{name: "milk"}}} =
               Router.classify("remove milk")

      assert {:ok, %{kind: "shopping.move_category", entities: entities}} =
               Router.classify("move milk to dairy")

      assert entities.name == "milk"
      assert entities.category == "dairy"
    end

    test "classifies a URL as recipe.import_url" do
      assert {:ok, intent} = Router.classify("import https://example.com/curry")
      assert intent.kind == "recipe.import_url"
      assert intent.entities.url == "https://example.com/curry"
    end

    test "classifies planning with a Sunday week start" do
      assert {:ok, intent} = Router.classify("plan next week")
      assert intent.kind == "plan.propose"
      assert Week.start?(intent.entities.week_start)
      assert Date.compare(intent.entities.week_start, Week.start(Date.utc_today())) == :gt
    end

    test "classifies availability and week overrides from days and meals" do
      assert {:ok, %{kind: "availability.set", entities: entities}} =
               Router.classify("I'm cooking dinner Tue/Thu")

      assert entities.days == ["tue", "thu"]
      assert entities.slot_types == ["dinner"]
      assert entities.mode == "cook"

      assert {:ok, %{kind: "availability.override_week", entities: override}} =
               Router.classify("skip breakfast Friday this week")

      assert override.days == ["fri"]
      assert override.slot_types == ["breakfast"]
      assert override.source == "skip"
      assert Week.start?(override.week_start)
    end

    test "classifies recipe edits, splits and pairings" do
      assert {:ok,
              %{
                kind: "recipe.edit",
                entities: %{query: "onion soup", changes: %{"title" => "Onion Stew"}}
              }} = Router.classify("rename onion soup to Onion Stew")

      assert {:ok, %{kind: "recipe.edit", entities: %{changes: %{"servings" => 6}}}} =
               Router.classify("change onion soup servings to 6")

      assert {:ok, %{kind: "recipe.split", entities: %{components: components}}} =
               Router.classify("split lasagna into pasta and sauce")

      assert Enum.map(components, & &1["title"]) == ["pasta", "sauce"]

      assert {:ok, %{kind: "recipe.pair", entities: entities}} =
               Router.classify("pair curry with rice")

      assert entities.target_query == "rice"
      assert entities.target_type == "recipe"
      assert entities.link_type == "served_with"
    end

    test "classifies web discovery separately from local search" do
      assert {:ok, %{kind: "recipe.discover", entities: %{source: "web"}}} =
               Router.classify("find me a curry recipe online")

      assert {:ok, %{entities: %{source: "local"}}} =
               Router.classify("find me a curry recipe")

      assert {:ok, %{source: "web"}} =
               Validator.validate("recipe.discover", %{"query" => "curry", "source" => "web"})

      assert {:error, %Ecto.Changeset{}} =
               Validator.validate("recipe.discover", %{"query" => "curry", "source" => "bogus"})
    end

    test "classifies recipe adaptation and validates a serving count" do
      assert {:ok, %{kind: "recipe.adapt", entities: entities}} =
               Router.classify("scale the onion soup to 4 servings")

      assert entities.servings == 4

      assert {:ok, %{servings: 4, query: "onion soup"}} =
               Validator.validate("recipe.adapt", %{"query" => "onion soup", "servings" => 4})

      assert {:error, %Ecto.Changeset{}} =
               Validator.validate("recipe.adapt", %{"query" => "onion soup", "servings" => 0})

      assert {:error, %Ecto.Changeset{}} =
               Validator.validate("recipe.adapt", %{"query" => "onion soup"})
    end

    test "classifies discovery, preference capture and goals" do
      assert {:ok, %{kind: "recipe.discover"}} =
               Router.classify("find me something for Tuesday")

      assert {:ok, %{kind: "profile.prefs_capture"}} =
               Router.classify("set my dinner style")

      assert {:ok, %{kind: "profile.goals_set", entities: %{goal: "cut"}}} =
               Router.classify("my goal is to lose fat")
    end

    test "classifies preference-coaching questions as general conversation" do
      for text <- [
            "I want to draft a good preferences statement to help tune recommendations/meal planning, but don't really know where to start",
            "Can you help ask me questions so that I can get a strong preference statement for my profile?"
          ] do
        assert {:ok, %{kind: "qa.general", source: :rule}} = Router.classify(text)
      end
    end

    test "does not treat a preference answer mentioning something for lunches as recipe discovery" do
      assert :miss =
               Router.classify(
                 "I like stir fries and I usually make something for lunches on Sundays."
               )
    end

    test "leaves general food, cooking and health questions to the model classifier" do
      for text <- [
            "give me basic cooking tips",
            "I need some healthy meal prep tips",
            "got any tips for storing rice?",
            "is leftover rice safe to eat?"
          ] do
        assert :miss = Router.classify(text)
      end
    end

    test "uses conversation state for confirmation and pending clarifications" do
      assert {:ok, %{kind: "plan.approve"}} =
               Router.classify("yes", state: %{last_intent: "plan.propose"})

      assert {:ok, %{kind: "shopping.add", entities: %{name: "onions"}}} =
               Router.classify("onions", state: %{pending: "shopping.add"})
    end

    test "a pending proposal turns a confirmation into an apply turn" do
      monday = Week.start(Date.utc_today())

      assert {:ok, %{kind: "plan.propose", entities: entities}} =
               Router.classify("yes",
                 state: %{
                   last_intent: "plan.propose",
                   proposal_pending: true,
                   week_start: monday
                 }
               )

      assert entities.apply == true
      assert entities.week_start == monday
    end

    test "reads the live plan and week from conversation state" do
      monday = Week.start(Date.utc_today())

      assert {:ok, %{kind: "plan.approve", entities: %{week_plan_id: 42}}} =
               Router.classify("approve the plan", state: %{week_plan_id: 42})

      assert {:ok, %{kind: "plan.waste_resolve", entities: entities}} =
               Router.classify("accept the waste",
                 state: %{week_plan_id: 42, week_start: monday}
               )

      assert entities.week_plan_id == 42
      assert [%{"action" => "accept"}] = entities.resolutions
    end

    test "misses so the pipeline can consult the model" do
      assert :miss = Router.classify("random question about salt")
      assert :miss = Router.classify("onions", state: %{pending: "admin.users"})
    end
  end

  describe "validators" do
    test "requires an item name and normalizes quantities" do
      assert {:error, %Ecto.Changeset{} = changeset} = Validator.validate("shopping.add", %{})
      assert errors_on(changeset).name

      assert {:ok, payload} =
               Validator.validate("shopping.add", %{"name" => "onions", "quantity" => "2"})

      assert Decimal.equal?(payload.quantity, Decimal.new("2"))
    end

    test "requires an http(s) URL" do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Validator.validate("recipe.import_url", %{"url" => "ftp://example.com/x"})

      assert errors_on(changeset).url

      assert {:ok, %{url: "https://example.com/x"}} =
               Validator.validate("recipe.import_url", %{"url" => "https://example.com/x"})
    end

    test "requires a Sunday for a proposed week" do
      monday = Week.start(Date.utc_today())
      wednesday = Date.add(monday, 2)

      assert {:ok, %{week_start: ^monday}} =
               Validator.validate("plan.propose", %{"week_start" => Date.to_iso8601(monday)})

      assert {:error, %Ecto.Changeset{} = changeset} =
               Validator.validate("plan.propose", %{"week_start" => Date.to_iso8601(wednesday)})

      assert errors_on(changeset).week_start
    end

    test "rejects unknown days, meals and goals" do
      assert {:error, %Ecto.Changeset{}} =
               Validator.validate("availability.set", %{
                 "days" => ["mon"],
                 "slot_types" => ["brunch"]
               })

      assert {:ok, %{days: ["mon"], slot_types: ["dinner"]}} =
               Validator.validate("availability.set", %{
                 "days" => ["mon"],
                 "slot_types" => ["dinner"],
                 "mode" => "eat"
               })

      assert {:ok, %{goal: "cut"}} = Validator.validate("profile.goals_set", %{"goal" => "cut"})

      assert {:error, %Ecto.Changeset{}} =
               Validator.validate("profile.goals_set", %{"goal" => "lose"})
    end

    test "rejects admin and unknown intents" do
      assert {:error, :admin_not_in_chat} = Validator.validate("admin.users", %{})
      assert {:error, :unknown_intent} = Validator.validate("not.an.intent", %{})
    end

    test "bounds ids before a handler reaches SQLite" do
      huge = Integer.pow(10, 30)

      assert {:error, %Ecto.Changeset{} = changeset} =
               Validator.validate("plan.edit_slot", %{"slot_id" => huge, "changes" => %{}})

      assert errors_on(changeset).slot_id

      assert {:error, %Ecto.Changeset{} = negative} =
               Validator.validate("plan.edit_slot", %{"slot_id" => -1, "changes" => %{}})

      assert errors_on(negative).slot_id
    end

    test "rejects unsupported nested keys in free-form payloads" do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Validator.validate("recipe.edit", %{
                 "recipe_id" => 1,
                 "changes" => %{"title" => "New", "kcal" => 500}
               })

      assert errors_on(changeset).changes

      assert {:ok, _payload} =
               Validator.validate("recipe.edit", %{
                 "recipe_id" => 1,
                 "changes" => %{"title" => "New", "servings" => 4}
               })

      assert {:error, %Ecto.Changeset{} = slot_changes} =
               Validator.validate("plan.edit_slot", %{
                 "slot_id" => 1,
                 "changes" => %{"secret" => "x"}
               })

      assert errors_on(slot_changes).changes

      assert {:error, %Ecto.Changeset{} = components} =
               Validator.validate("recipe.split", %{
                 "parent_recipe_id" => 1,
                 "components" => [%{"title" => "Slaw", "kcal" => 1}]
               })

      assert errors_on(components).components

      assert {:ok, _payload} =
               Validator.validate("recipe.split", %{
                 "parent_recipe_id" => 1,
                 "components" => [%{"title" => "Slaw", "role" => "component"}]
               })
    end

    test "rejects unknown waste resolutions and slot override keys" do
      monday = Week.start(Date.utc_today())

      assert {:error, %Ecto.Changeset{} = resolutions} =
               Validator.validate("plan.waste_resolve", %{
                 "week_plan_id" => 1,
                 "resolutions" => [%{"action" => "nuke"}]
               })

      assert errors_on(resolutions).resolutions

      assert {:ok, _payload} =
               Validator.validate("plan.waste_resolve", %{
                 "week_plan_id" => 1,
                 "resolutions" => [%{"action" => "accept", "reason" => "family likes it"}]
               })

      assert {:error, %Ecto.Changeset{} = overrides} =
               Validator.validate("plan.propose", %{
                 "week_start" => Date.to_iso8601(monday),
                 "slot_overrides" => [%{"kcal" => 500}]
               })

      assert errors_on(overrides).slot_overrides
    end
  end

  describe "pipeline" do
    test "returns pending state after a clarification so follow-ups carry context" do
      configure(%{
        "router.classify" => %{
          "intent" => "shopping.add",
          "confidence" => 0.9,
          "entities" => %{}
        }
      })

      assert {{:clarify, {:invalid_action, _errors}}, state} =
               Router.handle_with_state("add that thing", %{show_nutrition: false})

      assert state.last_intent == "shopping.add"
      assert state.pending == "shopping.add"
    end

    test "decider classification state includes conversation history and pending context" do
      assert {:ok, request} =
               Llm.build_request("router.classify", %{
                 show_nutrition: false,
                 input: "yep, that works",
                 state: %{last_intent: "plan.propose", pending: "plan.propose"},
                 history: [
                   %{role: :user, text: "plan next week"},
                   %{role: :assistant, text: "Should I apply the proposed plan?"}
                 ]
               })

      assert request.connection == :decider
      assert request.decider.state =~ "yep, that works"
      assert request.decider.state =~ "Should I apply the proposed plan?"
      assert request.decider.state =~ "plan.propose"
      assert request.decider.questions["intent"]["instructions"] =~ "Short follow-ups"
    end

    test "clarifies when no typed handler is registered" do
      assert {:clarify, :handler_unavailable} =
               Router.handle("add milk", %{show_nutrition: false})

      entry = Repo.one(TurnLog.Entry)

      assert entry.intent == "shopping.add"
      assert entry.path == :rule
      assert entry.outcome == :clarify
      assert entry.token_cost_micro_usd == 0
      refute entry.cache_hit
      assert entry.latency_ms >= 0
      assert is_binary(entry.trace_id)
    end

    test "commits through an injected handler and never through the LLM" do
      handler = fn action, _ctx ->
        send(self(), {:handled, action})
        {:ok, :committed}
      end

      assert {:commit, %Action{} = action} =
               Router.handle("add milk", %{
                 show_nutrition: false,
                 handlers: %{"shopping.add" => handler}
               })

      assert action.intent == "shopping.add"
      assert action.payload.name == "milk"
      assert action.source == :rule
      assert action.result == :committed
      assert_received {:handled, %Action{intent: "shopping.add"}}

      assert Repo.one(TurnLog.Entry).outcome == :commit
    end

    test "rejects a handler error" do
      handler = fn _action, _ctx -> {:error, :forbidden} end

      assert {:reject, :forbidden} =
               Router.handle("add milk", %{handlers: %{"shopping.add" => handler}})

      assert Repo.one(TurnLog.Entry).outcome == :reject
    end

    test "turns a handler changeset into a clarifying error" do
      handler = fn _action, _ctx ->
        changeset =
          {%{}, %{name: :string}}
          |> Ecto.Changeset.cast(%{}, [:name])
          |> Ecto.Changeset.add_error(:name, "is invalid")

        {:error, changeset}
      end

      assert {:clarify, {:invalid_action, errors}} =
               Router.handle("add milk", %{handlers: %{"shopping.add" => handler}})

      assert errors.name
      assert Repo.one(TurnLog.Entry).outcome == :clarify
    end

    test "rejects a handler that raises instead of crashing the turn" do
      handler = fn _action, _ctx -> raise "boom" end

      assert {:reject, :handler_failed} =
               Router.handle("add milk", %{handlers: %{"shopping.add" => handler}})

      assert Repo.one(TurnLog.Entry).outcome == :reject
    end

    test "clarifies an invalid action instead of guessing" do
      assert {:clarify, {:invalid_action, errors}} = Router.handle("plan", %{})
      assert errors.week_start
    end

    test "clarifies a rule miss when the model is unavailable" do
      assert {:clarify, :low_confidence} =
               Router.handle("something totally ambiguous", %{show_nutrition: false})

      entry = Repo.one(TurnLog.Entry)
      assert entry.path == :fallback
      assert entry.outcome == :clarify
    end

    test "uses the model only after a rule miss" do
      configure(%{
        "router.classify" => %{
          "intent" => "recipe.discover",
          "confidence" => 0.9,
          "entities" => %{"query" => "Thai curry"}
        }
      })

      assert {:clarify, :handler_unavailable} =
               Router.handle("Thai curry but faster", %{show_nutrition: false})

      assert Fixture.calls("router.classify") == 1

      entry = Repo.one(TurnLog.Entry)
      assert entry.intent == "recipe.discover"
      assert entry.path == :llm
      assert entry.token_cost_micro_usd == 60
      assert entry.outcome == :clarify
    end

    test "falls back safely when the model proposes an admin intent" do
      configure(%{
        "router.classify" => %{
          "intent" => "admin.users",
          "confidence" => 0.9,
          "entities" => %{}
        }
      })

      assert {:clarify, :low_confidence} =
               Router.handle("open the admin panel", %{show_nutrition: false})
    end

    test "records a nutrition-blocked classification as an LLM path" do
      configure(%{
        "router.classify" => %{
          "intent" => "shopping.add",
          "confidence" => 0.9,
          "entities" => %{"kcal" => 500}
        }
      })

      assert {:clarify, :low_confidence} =
               Router.handle("Thai curry but faster", %{show_nutrition: false})

      entry = Repo.one(TurnLog.Entry)
      assert entry.path == :llm
      assert entry.outcome == :clarify
    end

    test "refuses goals for a hidden-nutrition user without running a goals flow" do
      assert {:clarify, :nutrition_hidden} =
               Router.handle("my goal is to lose fat", %{show_nutrition: false})

      # The configured decider classifies first; when it is unavailable the
      # rule classifier handles the turn, but no goal/profile model call runs.
      assert Fixture.calls("router.classify") == 1
      assert Fixture.calls("qa.general") == 0

      entry = Repo.one(TurnLog.Entry)
      assert entry.intent == "profile.goals_set"
      assert entry.path == :rule
    end

    test "uses the decider first even when a rule also matches" do
      configure(%{
        "router.classify" => %{
          "intent" => "qa.general",
          "confidence" => 0.9,
          "entities" => %{}
        },
        "qa.general" => %{"answer" => "Answer from the decider path.", "confidence" => 0.9}
      })

      assert {:reply, "Answer from the decider path."} =
               Router.handle("add 2 kg onions", %{show_nutrition: false})

      assert Fixture.calls("router.classify") == 1
      assert Repo.one(TurnLog.Entry).path == :llm
    end

    test "falls back to the rule classifier when the decider errors or times out" do
      configure(%{"router.classify" => {:error, :timeout}})

      assert {:clarify, :handler_unavailable} =
               Router.handle("add 2 kg onions", %{show_nutrition: false})

      assert Fixture.calls("router.classify") == 1
      entry = Repo.one(TurnLog.Entry)
      assert entry.intent == "shopping.add"
      assert entry.path == :rule
    end

    test "uses rules directly when no decider is configured" do
      previous = Application.get_env(:mise, :decider, [])
      on_exit(fn -> Application.put_env(:mise, :decider, previous) end)

      Application.put_env(
        :mise,
        :decider,
        Keyword.merge(previous,
          adapter: Mise.Llm.OpenAiCompatible,
          api_key: nil,
          base_url: nil
        )
      )

      assert {:clarify, :handler_unavailable} =
               Router.handle("add 2 kg onions", %{show_nutrition: false})

      assert Fixture.calls("router.classify") == 0
      assert Repo.one(TurnLog.Entry).path == :rule
    end

    test "allows a valid goals action when nutrition is displayed" do
      assert {:clarify, :handler_unavailable} =
               Router.handle("my goal is to lose fat", %{show_nutrition: true})
    end
  end

  describe "prose answers" do
    test "returns a safe answer through the nutrition filter" do
      configure(%{
        "router.classify" => %{
          "intent" => "qa.general",
          "confidence" => 0.9,
          "entities" => %{}
        },
        "qa.general" => %{"answer" => "Roast it at 220C.", "confidence" => 0.9}
      })

      assert {:reply, "Roast it at 220C."} =
               Router.handle("what should I eat?", %{show_nutrition: false})

      assert Repo.one(TurnLog.Entry).outcome == :reply
    end

    test "passes recent conversation history into the QA prompt and cache key" do
      configure(%{
        "router.classify" => %{
          "intent" => "qa.general",
          "confidence" => 0.9,
          "entities" => %{}
        },
        "qa.general" => %{"answer" => "Add a splash of stock.", "confidence" => 0.9}
      })

      history = [
        %{role: :user, text: "I have half an onion and some rice."},
        %{role: :assistant, text: "What else is in the pantry?"}
      ]

      assert {:reply, "Add a splash of stock."} =
               Router.handle("What can I make?", %{show_nutrition: false, history: history})

      assert Repo.aggregate(Mise.Llm.Cache.Entry, :count) == 2

      assert {:reply, "Add a splash of stock."} =
               Router.handle("What can I make?", %{show_nutrition: false, history: []})

      # The classifier and QA prompts both had a different context, so no cache
      # entry from the history-bearing turn can be reused.
      assert Repo.aggregate(Mise.Llm.Cache.Entry, :count) == 4
    end

    test "blocks a nutrition-only answer for a hidden-nutrition user" do
      configure(%{
        "router.classify" => %{
          "intent" => "qa.general",
          "confidence" => 0.9,
          "entities" => %{}
        },
        "qa.general" => %{"answer" => "Aim for 2000 calories.", "confidence" => 0.9}
      })

      assert {:clarify, {:nutrition_blocked, :empty_after_rewrite}} =
               Router.handle("what should I eat?", %{show_nutrition: false})
    end

    test "lets opted-in users see macro content" do
      configure(%{
        "router.classify" => %{
          "intent" => "qa.general",
          "confidence" => 0.9,
          "entities" => %{}
        },
        "qa.general" => %{"answer" => "Aim for 2000 calories.", "confidence" => 0.9}
      })

      assert {:reply, "Aim for 2000 calories."} =
               Router.handle("what should I eat?", %{show_nutrition: true})
    end
  end

  describe "turn log" do
    test "gives every turn a distinct trace id" do
      assert {:clarify, _} = Router.handle("add milk", %{})
      assert {:clarify, _} = Router.handle("add milk", %{})

      entries = Repo.all(TurnLog.Entry)
      assert length(entries) == 2
      assert entries |> Enum.map(& &1.trace_id) |> Enum.uniq() |> length() == 2
    end

    test "allows repeated trace ids for one conversation" do
      for _index <- 1..2 do
        assert {:ok, _entry} =
                 TurnLog.record(%{
                   trace_id: "conversation-1",
                   intent: "qa.general",
                   path: :rule,
                   latency_ms: 1,
                   token_cost_micro_usd: 0,
                   cache_hit: false,
                   outcome: :reply
                 })
      end

      assert TurnLog.count() == 2
    end

    test "prunes to the newest rows" do
      for index <- 1..5 do
        assert {:ok, _entry} =
                 TurnLog.record(%{
                   trace_id: "trace-#{index}",
                   intent: "qa.general",
                   path: :rule,
                   latency_ms: index,
                   token_cost_micro_usd: 0,
                   cache_hit: false,
                   outcome: :reply
                 })
      end

      assert TurnLog.count() == 5
      assert {2, nil} = TurnLog.prune(3)
      assert TurnLog.count() == 3

      ids =
        Repo.all(
          from entry in TurnLog.Entry,
            select: entry.trace_id,
            order_by: entry.id
        )

      assert ids == ["trace-3", "trace-4", "trace-5"]
    end
  end

  defp configure(fixture), do: Application.put_env(:mise, :llm_fixture, fixture)
end

defmodule Mise.LlmTest do
  use Mise.DataCase, async: false

  import Mise.AccountsFixtures
  import Mise.PlanningFixtures

  alias Mise.Accounts
  alias Mise.Llm
  alias Mise.Llm.{Cache, Fixture, Prompts, Proposal, Schema}
  alias Mise.Nutrition
  alias Mise.Planning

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

  describe "propose/2" do
    test "returns a validated proposal and caches it without a domain write" do
      configure(%{"qa.general" => %{"answer" => "Roast at 220C.", "confidence" => 0.9}})

      assert {:ok, %Proposal{} = proposal} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "How hot?"})

      assert proposal.intent == "qa.general"
      assert proposal.payload.answer == "Roast at 220C."
      assert proposal.source == :llm
      assert proposal.cache_hit == false
      assert proposal.tokens_in == 12
      assert proposal.tokens_out == 24
      assert proposal.cost_micro_usd == 60
      assert Repo.aggregate(Cache.Entry, :count) == 1
      assert Fixture.calls("qa.general") == 1

      assert {:ok, cached} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "How hot?"})

      assert cached.cache_hit
      assert cached.tokens_in == 0
      assert cached.cost_micro_usd == 0
      assert Fixture.calls("qa.general") == 1
      assert Repo.aggregate(Cache.Entry, :count) == 1
    end

    test "injects the nutrition constraint only for hidden-nutrition users" do
      hidden = Llm.build_request("qa.general", %{show_nutrition: false, input: "x"})
      visible = Llm.build_request("qa.general", %{show_nutrition: true, input: "x"})

      assert {:ok, hidden_request} = hidden
      assert {:ok, visible_request} = visible
      assert hidden_request.system =~ "Nutrition constraint"
      assert hidden_request.system =~ "calories"
      refute visible_request.system =~ "Nutrition constraint"
    end

    test "uses the safe preference statement, never the raw struct" do
      user = user_fixture(%{show_nutrition: true})
      profile = profile_fixture(user)

      {:ok, _statement} =
        Planning.approve_preference_statement(
          profile,
          user,
          "I like quick dinners. My goal for now is to lose fat."
        )

      {:ok, _updated} = Accounts.update_user_profile(user, %{show_nutrition: false})
      profile = Planning.get_profile(profile.id)

      assert {:ok, request} =
               Llm.build_request("qa.general", %{
                 show_nutrition: false,
                 input: "x",
                 profile: profile
               })

      assert request.system =~ "quick dinners"
      refute request.system =~ "lose fat"
    end

    test "includes filtered rating comments as taste context" do
      user = user_fixture(%{show_nutrition: false})
      {:ok, recipe} = Mise.Recipes.create_recipe(%{title: "Lemon chicken"}, user)

      {:ok, _rating} =
        Mise.Recipes.rate_recipe(recipe, user, %{
          "rating" => "5",
          "comment" => "Lovely lemon crust. 500 calories per serving."
        })

      notes = Mise.Recipes.taste_notes_for_user(user.id, show_nutrition: false)

      assert {:ok, request} =
               Llm.build_request("qa.general", %{
                 show_nutrition: false,
                 input: "What did I think of lemon chicken?",
                 taste_notes: notes
               })

      assert request.system =~ "Lovely lemon crust"
      assert request.system =~ "Lemon chicken"
      refute request.system =~ "500 calories"
    end

    test "general QA covers food and health topics while keeping the hidden nutrition constraint" do
      assert {:ok, visible} =
               Llm.build_request("qa.general", %{
                 show_nutrition: true,
                 input: "Any basic tips for eating more vegetables?"
               })

      assert visible.system =~ "food, cooking and kitchen assistant"
      assert visible.system =~ "basic health and nutrition questions"
      assert visible.system =~ "not a doctor"
      refute visible.system =~ "Nutrition constraint"

      assert {:ok, hidden} =
               Llm.build_request("qa.general", %{
                 show_nutrition: false,
                 input: "Any basic tips for eating more vegetables?"
               })

      assert hidden.system =~ "Nutrition constraint"

      assert {:ok, classifier} =
               Llm.build_request("router.classify", %{
                 show_nutrition: false,
                 input: "is leftover rice safe to eat?"
               })

      assert classifier.system =~ "basic health and nutrition questions"
    end

    test "includes bounded recent conversation history in prompt context" do
      history = [
        %{role: :user, text: "Can you ask me questions about my preferences?"},
        %{role: :assistant, text: "What do you like to cook on weeknights?"}
      ]

      assert {:ok, request} =
               Llm.build_request("qa.general", %{
                 show_nutrition: false,
                 input: "Quick pasta and fish.",
                 history: history
               })

      assert request.user =~ "Can you ask me questions about my preferences?"
      assert request.user =~ "What do you like to cook on weeknights?"
      assert request.user =~ "Quick pasta and fish."

      assert {:ok, classifier} =
               Llm.build_request("router.classify", %{
                 show_nutrition: false,
                 input: "draft it",
                 state: %{last_intent: "qa.general"},
                 history: history
               })

      assert classifier.user =~ "What do you like to cook on weeknights?"

      assert {:ok, draft} =
               Llm.build_request("profile.prefs_draft", %{
                 show_nutrition: false,
                 input: "draft it",
                 history: history
               })

      assert draft.user =~ "Can you ask me questions about my preferences?"
    end

    test "filters and bounds history before it reaches a hidden-user prompt" do
      long_text = "start " <> String.duplicate("x", 2_200) <> " endmarker"

      history = [
        %{role: :system, text: "Internal system note should be ignored."},
        %{role: :user, text: "I want to lose weight. I like quick dinners."},
        %{role: :assistant, text: "Aim for 2000 calories."},
        %{role: :assistant, text: long_text}
      ]

      assert {:ok, hidden} =
               Llm.build_request("qa.general", %{
                 show_nutrition: false,
                 input: "What should I cook?",
                 history: history
               })

      refute hidden.user =~ "Internal system note"
      refute hidden.user =~ "lose weight"
      refute hidden.user =~ "2000 calories"
      assert hidden.user =~ "quick dinners"
      assert hidden.user =~ "start"
      refute hidden.user =~ "endmarker"

      many = for index <- 1..20, do: %{role: :user, text: "turn #{index}"}

      assert {:ok, bounded} =
               Llm.build_request("qa.general", %{
                 show_nutrition: false,
                 input: "What should I cook?",
                 history: many
               })

      assert bounded.user =~ "turn 20"
      refute bounded.user =~ "turn 3"

      assert {:ok, visible} =
               Llm.build_request("qa.general", %{
                 show_nutrition: true,
                 input: "What should I cook?",
                 history: history
               })

      assert visible.user =~ "2000 calories"
      refute visible.user =~ "Internal system note"
    end

    test "filters nutrition commentary out of a partner-facing answer" do
      configure(%{
        "qa.general" => %{
          "answer" => "Roast it at 220C. It has 500 calories per serving.",
          "confidence" => 0.9
        }
      })

      assert {:ok, proposal} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "How?"})

      assert proposal.payload.answer == "Roast it at 220C."
      refute Nutrition.nutrition_language?(proposal.payload.answer)
    end

    test "blocks an answer that is entirely nutrition commentary" do
      configure(%{
        "qa.general" => %{"answer" => "Aim for 2000 calories.", "confidence" => 0.9}
      })

      assert {:blocked, :empty_after_rewrite} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "How?"})

      assert Fixture.calls("qa.general") == 1
      assert Repo.aggregate(Cache.Entry, :count) == 0
    end

    test "blocks structured nutrition fields after schema validation" do
      configure(%{
        "router.classify" => %{
          "intent" => "shopping.add",
          "confidence" => 0.9,
          "entities" => %{"kcal" => 500}
        }
      })

      assert {:blocked, {:nutrition_field, [:entities, :key]}} =
               Llm.propose("router.classify", %{show_nutrition: false, input: "add onions"})
    end

    test "returns a clarification for malformed JSON" do
      configure(%{"qa.general" => {:raw, "not json"}})

      assert {:clarify, {:invalid_output, :invalid_json}} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "x"})
    end

    test "rejects unknown fields and wrong types without echoing model values" do
      configure(%{"qa.general" => %{"answer" => "ok", "confidence" => 0.9, "extra" => true}})

      assert {:clarify, {:invalid_output, :unexpected_field}} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "x"})

      configure(%{"qa.general" => %{"answer" => 42, "confidence" => 0.9}})

      assert {:clarify, {:invalid_output, :invalid_schema}} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "y"})
    end

    test "never carries raw model values or keys in a reason" do
      configure(%{
        "qa.general" => %{
          "answer" => ["Roast at 220C", "500 kcal per serving"],
          "confidence" => 0.9
        }
      })

      assert {:clarify, {:invalid_output, :invalid_schema}} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "x"})

      configure(%{
        "qa.general" => %{"answer" => "ok", "confidence" => 0.9, "kcal_per_slice" => 500}
      })

      assert {:clarify, {:invalid_output, :unexpected_field}} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "y"})
    end

    test "rejects a confidence outside 0..1" do
      configure(%{"qa.general" => %{"answer" => "ok", "confidence" => 95}})

      assert {:clarify, {:invalid_output, :invalid_schema}} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "x"})

      configure(%{"qa.general" => %{"answer" => "ok", "confidence" => -0.1}})

      assert {:clarify, {:invalid_output, :invalid_schema}} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "y"})
    end

    test "fails closed when show_nutrition is omitted" do
      assert {:ok, request} = Llm.build_request("qa.general", %{input: "x"})
      assert request.system =~ "Nutrition constraint"

      configure(%{"qa.general" => %{"answer" => "Aim for 2000 calories.", "confidence" => 0.9}})

      assert {:blocked, _reason} = Llm.propose("qa.general", %{input: "x"})
    end

    test "keeps hidden and visible cache entries separate" do
      configure(%{"qa.general" => %{"answer" => "Roast it.", "confidence" => 0.9}})

      assert {:ok, hidden} = Llm.propose("qa.general", %{show_nutrition: false, input: "same"})
      assert {:ok, visible} = Llm.propose("qa.general", %{show_nutrition: true, input: "same"})

      refute hidden.cache_hit
      refute visible.cache_hit
      assert Fixture.calls("qa.general") == 2
      assert Repo.aggregate(Cache.Entry, :count) == 2

      assert {:ok, hidden_cached} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "same"})

      assert {:ok, visible_cached} =
               Llm.propose("qa.general", %{show_nutrition: true, input: "same"})

      assert hidden_cached.cache_hit
      assert visible_cached.cache_hit
      assert Repo.aggregate(Cache.Entry, :count) == 2
      assert Fixture.calls("qa.general") == 2
    end

    test "deletes a cache entry that no longer validates" do
      configure(%{"qa.general" => %{"answer" => "Roast it.", "confidence" => 0.9}})

      assert {:ok, _first} = Llm.propose("qa.general", %{show_nutrition: false, input: "x"})

      entry = Repo.one(Cache.Entry)

      entry
      |> Ecto.Changeset.change(
        response_json:
          Jason.encode!(%{
            "answer" => ["Roast", "500 kcal per serving"],
            "confidence" => 0.9
          })
      )
      |> Repo.update!()

      configure(%{"qa.general" => {:error, :down}})

      assert {:error, :down} = Llm.propose("qa.general", %{show_nutrition: false, input: "x"})
      assert Cache.get(entry.cache_key) == :miss
    end

    test "returns an error for an unregistered action" do
      assert {:error, :unknown_action} =
               Llm.propose("not.an.intent", %{show_nutrition: false, input: "x"})
    end

    test "re-validates and re-filters a cached entry before reuse" do
      configure(%{"qa.general" => %{"answer" => "Roast it.", "confidence" => 0.9}})

      assert {:ok, _first} = Llm.propose("qa.general", %{show_nutrition: false, input: "x"})

      entry = Repo.one(Cache.Entry)

      entry
      |> Ecto.Changeset.change(
        response_json: Jason.encode!(%{"answer" => "500 calories", "confidence" => 0.9})
      )
      |> Repo.update!()

      assert {:ok, second} = Llm.propose("qa.general", %{show_nutrition: false, input: "x"})

      refute second.cache_hit
      assert second.payload.answer == "Roast it."
      assert Fixture.calls("qa.general") == 2
    end
  end

  describe "internal audience" do
    test "allows planning keys that the render filter blocks" do
      configure(%{"plan.pool" => pool_payload()})

      assert {:ok, proposal} =
               Llm.propose_internal("plan.pool", %{show_nutrition: false, input: "plan"})

      assert proposal.audience == :internal
      assert [%{recipe_id: 1, core_proteins: ["chicken"]}] = proposal.payload.candidates
      assert proposal.payload.discovered == ["Miso noodles"]
    end

    test "does not weaken the render filter" do
      configure(%{"plan.pool" => pool_payload()})

      assert {:blocked, {:nutrition_field, _path}} =
               Llm.propose("plan.pool", %{show_nutrition: false, input: "plan"})

      assert Fixture.calls("plan.pool") == 1
      assert Repo.aggregate(Cache.Entry, :count) == 0
    end

    test "keeps internal and render cache entries separate" do
      configure(%{"plan.pool" => pool_payload()})

      assert {:ok, internal} =
               Llm.propose_internal("plan.pool", %{show_nutrition: true, input: "same"})

      assert {:ok, visible} =
               Llm.propose("plan.pool", %{show_nutrition: true, input: "same"})

      refute internal.cache_hit
      refute visible.cache_hit
      assert Fixture.calls("plan.pool") == 2

      assert {:ok, cached} =
               Llm.propose_internal("plan.pool", %{show_nutrition: true, input: "same"})

      assert cached.cache_hit
      assert Fixture.calls("plan.pool") == 2
      assert Repo.aggregate(Cache.Entry, :count) == 2
    end

    test "turns malformed nested arrays into a clarification, not a crash" do
      configure(%{
        "plan.pool" => %{
          "candidates" => [["Chicken traybake", 1]],
          "confidence" => 0.9
        }
      })

      assert {:clarify, {:invalid_output, :invalid_schema}} =
               Llm.propose_internal("plan.pool", %{show_nutrition: false, input: "plan"})
    end

    test "still rejects unknown nested fields" do
      payload = pool_payload()
      [candidate] = payload["candidates"]

      configure(%{
        "plan.pool" => %{payload | "candidates" => [Map.put(candidate, "salt", "to taste")]}
      })

      assert {:clarify, {:invalid_output, :unexpected_field}} =
               Llm.propose_internal("plan.pool", %{show_nutrition: false, input: "plan"})
    end
  end

  describe "planner prompt templates" do
    test "both planner templates are registered and carry the constraint" do
      assert Enum.any?(Prompts.all(), &(&1.intent == "plan.pool"))
      assert Enum.any?(Prompts.all(), &(&1.intent == "plan.narrative"))

      assert {:ok, hidden} =
               Llm.build_request("plan.narrative", %{show_nutrition: false, input: "x"})

      assert hidden.system =~ "Nutrition constraint"
      assert hidden.system =~ "weight unknown"
    end

    test "renders integer enums and non-negative integers as integer schema" do
      assert {:ok, template} = Prompts.fetch("plan.pool")
      schema = Schema.to_json_schema(template.schema)
      properties = get_in(schema, ["properties", "candidates", "items", "properties"])

      assert properties["est_skill_required"]["type"] == "integer"
      assert properties["est_skill_required"]["enum"] == [1, 2, 3, 4, 5]
      assert properties["est_time_minutes"]["type"] == "integer"
    end

    test "filters nutrition prose out of a partner-facing narrative" do
      configure(%{
        "plan.narrative" => %{
          "summary" => "A calm week of easy dinners. Each dinner has 500 calories.",
          "days" => [
            %{"day" => "Monday", "text" => "Onion soup, 2 portions, weight unknown."}
          ],
          "confidence" => 0.9
        }
      })

      assert {:ok, proposal} =
               Llm.propose("plan.narrative", %{show_nutrition: false, input: "x"})

      refute proposal.payload.summary =~ "calories"
      assert proposal.payload.summary =~ "calm week"
    end
  end

  describe "cost telemetry" do
    test "emits token and integer-money measurements" do
      attach_telemetry()
      configure(%{"qa.general" => %{"answer" => "ok", "confidence" => 0.9}})

      assert {:ok, _proposal} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "x"})

      assert_receive {:llm_telemetry, [:mise, :llm, :request], measurements, metadata}

      assert measurements.tokens_in == 12
      assert measurements.tokens_out == 24
      assert measurements.cost_micro_usd == 60
      assert is_integer(measurements.cost_micro_usd)
      assert metadata.intent == "qa.general"
      assert metadata.cache_hit == false
      assert metadata.outcome == :ok
    end
  end

  describe "OpenAI-compatible adapter" do
    test "parses a JSON completion and usage" do
      Req.Test.stub(:llm, fn conn ->
        assert conn.request_path == "/chat/completions"

        Req.Test.json(conn, %{
          "model" => "deepseek-chat",
          "choices" => [
            %{
              "message" => %{
                "content" => Jason.encode!(%{"answer" => "ok", "confidence" => 0.9})
              }
            }
          ],
          "usage" => %{"prompt_tokens" => 11, "completion_tokens" => 7}
        })
      end)

      use_deepseek_api_key("test-key")

      assert {:ok, proposal} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "x"})

      assert proposal.tokens_in == 11
      assert proposal.tokens_out == 7
      assert proposal.model == "deepseek-chat"
    end

    test "maps HTTP failures to typed errors" do
      Req.Test.stub(:llm, fn conn -> Plug.Conn.send_resp(conn, 500, "boom") end)
      use_deepseek_api_key("test-key")

      assert {:error, {:http_status, 500}} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "x"})
    end

    test "refuses to call without an API key" do
      use_deepseek_api_key(nil)

      assert {:error, :missing_api_key} =
               Llm.propose("qa.general", %{show_nutrition: false, input: "x"})
    end
  end

  describe "cache TTL" do
    test "ignores expired entries and purges them" do
      assert {:ok, _entry} =
               Cache.put("expired", %{
                 intent: "qa.general",
                 model: "fixture",
                 prompt_hash: "hash",
                 response_json: "{}",
                 expires_at: DateTime.add(DateTime.utc_now(), -1, :second)
               })

      assert Cache.get("expired") == :miss
      assert {count, nil} = Cache.purge_expired()
      assert count >= 1
      assert Repo.aggregate(Cache.Entry, :count) == 0
    end

    test "returns an unexpired entry" do
      assert {:ok, _entry} =
               Cache.put("fresh", %{
                 intent: "qa.general",
                 model: "fixture",
                 prompt_hash: "hash",
                 response_json: "{}"
               })

      assert {:ok, "{}"} = Cache.get("fresh")
    end
  end

  defp pool_payload do
    %{
      "candidates" => [
        %{
          "recipe_id" => 1,
          "title" => "Chicken traybake",
          "role" => "entree",
          "cuisine" => "British",
          "est_skill_required" => 2,
          "est_time_minutes" => 35,
          "core_proteins" => ["chicken"],
          "perishable_ingredients" => [
            %{"name" => "salt", "unit" => "pinch", "grams" => 1}
          ]
        }
      ],
      "discovered" => ["Miso noodles"],
      "confidence" => 0.8
    }
  end

  defp configure(fixture), do: Application.put_env(:mise, :llm_fixture, fixture)

  defp attach_telemetry do
    handler = "llm-test-#{System.unique_integer([:positive])}"
    parent = self()

    :telemetry.attach(
      handler,
      [:mise, :llm, :request],
      fn event, measurements, metadata, _config ->
        send(parent, {:llm_telemetry, event, measurements, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)
  end

  defp use_deepseek_api_key(api_key) do
    previous = Application.get_env(:mise, :llm)

    Application.put_env(
      :mise,
      :llm,
      previous
      |> Keyword.put(:adapter, Mise.Llm.OpenAiCompatible)
      |> Keyword.put(:api_key, api_key)
    )

    on_exit(fn -> Application.put_env(:mise, :llm, previous) end)
  end
end

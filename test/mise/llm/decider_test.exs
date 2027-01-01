defmodule Mise.Llm.DeciderTest do
  use ExUnit.Case, async: true

  alias Mise.Llm.Decider

  test "builds a router classification state and rejects unknown actions" do
    request = %{user: "User message: add onions"}
    state = Decider.build("router.classify", %{}, request)
    assert state.state == "User message: add onions"
    assert state.questions["intent"]["type"] == "choice"
    assert state.questions["entities_json"]["type"] == "extract_text"
    assert Decider.build("other.action", %{}, request) == %{unsupported: "other.action"}
    assert map_size(Decider.intent_criteria()) > 5
  end

  test "decodes router classifications with confidence, probabilities, entities and fallbacks" do
    assert {:ok, json} =
             Decider.decode_payload("router.classify", %{
               "answers" => %{
                 "intent" => %{
                   "type" => "choice",
                   "choice" => "shopping.add",
                   "confidence" => 0.91
                 },
                 "entities_json" => %{
                   "type" => "extract_text",
                   "value" => "```json\n{\"name\":\"onions\"}\n```"
                 }
               }
             })

    assert %{
             "intent" => "shopping.add",
             "confidence" => 0.91,
             "entities" => %{"name" => "onions"}
           } =
             Jason.decode!(json)

    assert {:ok, prob_json} =
             Decider.decode_payload("router.classify", %{
               "answers" => %{
                 "intent" => %{
                   "type" => "choice",
                   "choice" => "qa.general",
                   "probabilities" => %{"qa.general" => 0.8, "shopping.add" => 0.2}
                 }
               }
             })

    assert_in_delta Jason.decode!(prob_json)["confidence"], 0.8, 0.001

    assert {:ok, default_json} =
             Decider.decode_payload("router.classify", %{
               "answers" => %{"intent" => %{"type" => "choice", "choice" => "qa.general"}}
             })

    assert_in_delta Jason.decode!(default_json)["confidence"], 0.7, 0.001
    assert Jason.decode!(default_json)["entities"] == %{}

    assert {:ok, bad_entities} =
             Decider.decode_payload("router.classify", %{
               "answers" => %{
                 "intent" => %{"type" => "choice", "choice" => "qa.general"},
                 "entities_json" => %{"type" => "extract_text", "value" => "not json"}
               }
             })

    assert Jason.decode!(bad_entities)["entities"] == %{}

    assert {:ok, clamped} =
             Decider.decode_payload("router.classify", %{
               "answers" => %{
                 "intent" => %{
                   "type" => "choice",
                   "choice" => "qa.general",
                   "probabilities" => %{"qa.general" => 5}
                 }
               }
             })

    assert Jason.decode!(clamped)["confidence"] == 1.0

    assert {:ok, zero} =
             Decider.decode_payload("router.classify", %{
               "answers" => %{
                 "intent" => %{
                   "type" => "choice",
                   "choice" => "qa.general",
                   "probabilities" => %{"qa.general" => "bad"}
                 }
               }
             })

    assert Jason.decode!(zero)["confidence"] == 0.0

    assert {:error, :decider_refusal} =
             Decider.decode_payload("router.classify", %{
               "answers" => %{"intent" => %{"type" => "refusal"}}
             })

    assert {:error, :invalid_decision_answer} = Decider.decode_payload("router.classify", %{})
  end

  test "decodes recipe tags with defaults and refusal branches" do
    assert {:ok, json} =
             Decider.decode_payload("recipe.tag", %{
               "answers" => %{
                 "cuisine" => %{"type" => "extract_text", "value" => " Thai "},
                 "main_protein" => %{
                   "type" => "choice",
                   "choice" => "chicken",
                   "confidence" => 0.9
                 },
                 "skill_level" => %{"type" => "score", "score" => 2.4},
                 "meal_dinner" => %{"type" => "noul", "noul" => 0.9},
                 "meal_lunch" => %{"type" => "noul", "noul" => 0.2},
                 "meal_breakfast" => %{"type" => "noul", "noul" => "bad"}
               }
             })

    payload = Jason.decode!(json)
    assert payload["cuisine"] == "Thai"
    assert payload["main_protein"] == "chicken"
    assert payload["skill_level"] == 3
    assert payload["meal_dinner"] == true
    assert payload["meal_lunch"] == false
    assert payload["meal_breakfast"] == false
    assert_in_delta payload["confidence"], 0.9, 0.001

    assert {:ok, default_conf} =
             Decider.decode_payload("recipe.tag", %{
               "answers" => %{
                 "main_protein" => %{"choice" => "tofu"},
                 "skill_level" => %{"score" => "hard"}
               }
             })

    payload = Jason.decode!(default_conf)
    assert payload["skill_level"] == 1
    assert payload["cuisine"] == nil
    assert_in_delta payload["confidence"], 0.75, 0.001

    assert {:ok, prob_conf} =
             Decider.decode_payload("recipe.tag", %{
               "answers" => %{
                 "main_protein" => %{
                   "choice" => "chicken",
                   "probabilities" => %{"chicken" => 0.75}
                 },
                 "skill_level" => %{"score" => 4}
               }
             })

    assert payload_confidence(prob_conf) == 0.75

    assert {:error, :decider_refusal} =
             Decider.decode_payload("recipe.tag", %{
               "answers" => %{"main_protein" => %{"type" => "refusal"}}
             })

    assert {:error, :invalid_decision_answer} = Decider.decode_payload("recipe.tag", %{})
    assert {:error, :unsupported_decider_action} = Decider.decode_payload("other", %{})
  end

  defp payload_confidence(json), do: Jason.decode!(json)["confidence"]
end

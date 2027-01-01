defmodule Mise.Planning.PreferenceCaptureTest do
  use ExUnit.Case, async: true

  alias Mise.Planning.{PreferenceCapture, Profile}

  defp tunables(overrides \\ %{}) do
    settings = %{
      non_repeat_window_days: 7,
      protein_variety_min: 2,
      cuisine_max_per_week: %{"Thai" => 2, "Indian" => 1, "French" => 0},
      soup_max_per_month: 4,
      batch_ok: true
    }

    Map.new([:breakfast, :lunch, :dinner, :snack], fn meal ->
      {meal, Map.merge(settings, overrides)}
    end)
  end

  test "composes skill, availability, time, leftovers and variety clauses" do
    profile = %Profile{
      skill_level: 3,
      availability: %{
        "sun" => ["dinner", "lunch"],
        "mon" => ["dinner"],
        "tue" => ["dinner"],
        "wed" => []
      },
      time_budget_minutes: %{"sun" => 60, "mon" => 30},
      leftover_preference: :cook_own
    }

    text = PreferenceCapture.compose(profile, tunables())

    assert text =~ "skill level 3 of 5"
    assert text =~ "I'd rather cook something fresh"
    assert text =~ "Mon up to 30 minutes, Sun up to 60 minutes"
    assert text =~ "no dish repeated within 7 days"
    assert text =~ "at least 2 different proteins a week"
    assert text =~ "no French meals this week"
    assert text =~ "at most 1 Indian meal a week"
    assert text =~ "at most 2 Thai meals a week"
    assert text =~ "at most 4 soups a month"
    assert text =~ "batch cooking is welcome"
  end

  test "handles empty availability, budgets and tunables" do
    profile = %Profile{
      skill_level: 1,
      availability: %{},
      time_budget_minutes: %{},
      leftover_preference: :eat_leftovers
    }

    assert PreferenceCapture.compose(profile, %{}) =~ "not planning any meals at home"
    assert PreferenceCapture.compose(profile, %{}) =~ "glad to eat leftovers"

    sparse = %Profile{
      skill_level: 5,
      availability: nil,
      time_budget_minutes: nil,
      leftover_preference: :eat_leftovers
    }

    overrides = %{
      non_repeat_window_days: 0,
      protein_variety_min: 0,
      cuisine_max_per_week: %{},
      soup_max_per_month: 31,
      batch_ok: nil
    }

    text = PreferenceCapture.compose(sparse, tunables(overrides))
    refute text =~ "no dish repeated"
    refute text =~ "different proteins"
    refute text =~ "soup"
    refute text =~ "batch cooking"
    refute text =~ "minutes"
  end

  test "renders zero and singular variety special cases" do
    overrides = %{
      non_repeat_window_days: 3,
      protein_variety_min: 1,
      cuisine_max_per_week: %{"Thai" => 0, "Indian" => 1},
      soup_max_per_month: 0,
      batch_ok: false
    }

    profile = %Profile{skill_level: 2, availability: %{}, time_budget_minutes: %{}}
    text = PreferenceCapture.compose(profile, tunables(overrides))

    assert text =~ "no soup"
    assert text =~ "no batch cooking"
    assert text =~ "no Thai meals this week"
    assert text =~ "at most 1 Indian meal a week"
  end

  test "strips legacy goal sentences and summarizes days" do
    body = "I like bold flavours. My goal for now is to lose fat. Weeknights are quick."
    assert PreferenceCapture.strip_goal_language(body) =~ "I like bold flavours."
    refute PreferenceCapture.strip_goal_language(body) =~ "My goal"
    assert PreferenceCapture.strip_goal_language(nil) == ""

    assert PreferenceCapture.summarize_days(["mon", "tue", "wed", "fri"]) == "Mon-Wed, Fri"
    assert PreferenceCapture.summarize_days(["sun"]) == "Sun"
    assert PreferenceCapture.summarize_days(["bogus"]) == ""
  end

  test "formats a single clause without comma joining" do
    tunables = %{
      breakfast: %{
        non_repeat_window_days: 4,
        protein_variety_min: 0,
        cuisine_max_per_week: %{},
        soup_max_per_month: 31,
        batch_ok: nil
      }
    }

    profile = %Profile{skill_level: 2, availability: %{}, time_budget_minutes: %{}}

    assert PreferenceCapture.compose(profile, tunables) =~
             "For breakfast: no dish repeated within 4 days."
  end
end

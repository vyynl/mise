defmodule Mise.Ingredients.Matcher do
  @moduledoc """
  Ranked ingredient matching for imports.

  The old import path used `get_by_name/1` (exact key or substring, limit 1).
  That is unordered and loose: it cannot explain a match and it happily binds a
  long raw line to the first alias it finds. This matcher returns the top three
  candidates with a score and a reason, prefers human-verified catalog rows on
  ties, and only auto-links above `@auto_threshold`. Medium-confidence rows are
  suggestions the review screen can accept; low-confidence rows become a new
  stub only when the user confirms (or nothing is close).

  Matching is deterministic and uses no LLM. The caller must never supply an
  ingredient id from model output.
  """

  import Ecto.Query

  alias Mise.Ingredients.Ingredient
  alias Mise.Repo

  @auto_threshold 0.92
  @suggest_threshold 0.62
  @limit 3

  @descriptors ~w(chopped minced grated sliced diced crushed beaten peeled trimmed
                  roughly finely thinly thick optional fresh dried ground large small
                  medium whole cooked raw boneless skinless)

  @doc "Candidates for a cleaned ingredient name, best first (max 3)."
  def candidates(name, opts \\ []) do
    case variants(name) do
      [] ->
        []

      query ->
        opts
        |> ingredients()
        |> Enum.map(&score_ingredient(query, &1))
        |> Enum.reject(&(&1.score < 0.35))
        |> Enum.sort_by(fn candidate -> {-candidate.score, preference(candidate.ingredient)} end)
        |> Enum.take(Keyword.get(opts, :limit, @limit))
    end
  end

  @doc "The best candidate, or nil."
  def best(name, opts \\ []) do
    case candidates(name, opts) do
      [candidate | _] -> candidate
      [] -> nil
    end
  end

  @doc "The best candidate when it clears the auto-link threshold, otherwise nil."
  def auto(name, opts \\ []) do
    case best(name, opts) do
      %{score: score} = candidate when score >= @auto_threshold -> candidate
      _ -> nil
    end
  end

  def auto_threshold, do: @auto_threshold
  def suggest_threshold, do: @suggest_threshold

  @doc "True when a score is strong enough to auto-link."
  def auto_score?(score), do: is_number(score) and score >= @auto_threshold

  @doc "True when a score is worth showing as a suggestion."
  def suggest_score?(score), do: is_number(score) and score >= @suggest_threshold

  defp ingredients(opts) do
    case Keyword.get(opts, :ingredients) do
      nil -> Repo.all(from i in Ingredient, order_by: [asc: i.canonical_name])
      list when is_list(list) -> list
    end
  end

  defp score_ingredient(query, ingredient) do
    canonical = variants(ingredient.canonical_name)
    aliases = ingredient.aliases |> Enum.flat_map(&variants/1)

    canonical_score = best_pair(query, canonical, :name)
    alias_score = best_pair(query, aliases, :alias)
    best = max_pair(canonical_score, alias_score)

    %{
      ingredient: ingredient,
      score: Float.round(best.score, 3),
      reason: best.reason,
      auto?: best.score >= @auto_threshold,
      suggested?: best.score >= @suggest_threshold
    }
  end

  defp best_pair(query_variants, targets, kind) do
    Enum.reduce(query_variants, %{score: 0.0, reason: :none}, fn query, best ->
      Enum.reduce(targets, best, fn target, inner ->
        merge_pair(inner, pair_score(query, target, kind))
      end)
    end)
  end

  defp max_pair(left, right), do: merge_pair(left, right)

  defp merge_pair(best, candidate) do
    if candidate.score > best.score, do: candidate, else: best
  end

  defp pair_score(query, target, kind) do
    cond do
      query == target ->
        %{score: if(kind == :name, do: 1.0, else: 0.97), reason: reason_for(kind, :exact)}

      singular(query) == singular(target) ->
        %{score: if(kind == :name, do: 0.95, else: 0.93), reason: :plural}

      phrasal_contains?(query, target) ->
        %{score: 0.88, reason: reason_for(kind, :phrase)}

      true ->
        similarity = max(token_similarity(query, target), trigram_similarity(query, target))

        %{
          score: similarity,
          reason: if(similarity >= @suggest_threshold, do: reason_for(kind, :fuzzy), else: :none)
        }
    end
  end

  defp reason_for(:name, :exact), do: :exact_name
  defp reason_for(:alias, :exact), do: :exact_alias
  defp reason_for(:name, :phrase), do: :name_phrase
  defp reason_for(:alias, :phrase), do: :alias_phrase
  defp reason_for(_kind, :fuzzy), do: :fuzzy

  defp phrasal_contains?(query, target) do
    String.contains?(" #{query} ", " #{target} ") or
      String.contains?(" #{target} ", " #{query} ")
  end

  defp token_similarity(query, target) do
    query_tokens = MapSet.new(String.split(query, " ", trim: true))
    target_tokens = MapSet.new(String.split(target, " ", trim: true))

    if MapSet.size(query_tokens) == 0 or MapSet.size(target_tokens) == 0 do
      0.0
    else
      intersection = MapSet.intersection(query_tokens, target_tokens) |> MapSet.size()
      union = MapSet.union(query_tokens, target_tokens) |> MapSet.size()
      0.45 * (intersection / union)
    end
  end

  defp trigram_similarity(query, target) do
    query_grams = trigrams(query)
    target_grams = trigrams(target)

    if MapSet.size(query_grams) == 0 or MapSet.size(target_grams) == 0 do
      0.0
    else
      intersection = MapSet.intersection(query_grams, target_grams) |> MapSet.size()
      dice = 2 * intersection / (MapSet.size(query_grams) + MapSet.size(target_grams))
      0.9 * dice
    end
  end

  defp trigrams(text) do
    padded = "  #{text} "

    padded
    |> String.graphemes()
    |> Enum.chunk_every(3, 1, :discard)
    |> Enum.map(&Enum.join/1)
    |> MapSet.new()
  end

  @doc """
  Normalizes a name for matching.

  Lowercases, strips parentheticals and punctuation, splits slash-separated
  alternatives, removes prep/size descriptors, and singularizes tokens while
  keeping identity words ("red onion", "chicken thigh").
  """
  def normalize(name) when is_binary(name) do
    name
    |> strip_parentheticals()
    |> strip_leading_quantity()
    |> String.downcase()
    |> String.replace(~r{[^a-z0-9 /]+}u, " ")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  def normalize(_name), do: ""

  @doc "Identity tokens for a name, singularized and descriptor-free."
  def identity_tokens(name) do
    name
    |> normalize()
    |> String.split(" ", trim: true)
    |> Enum.reject(&(&1 in @descriptors or &1 in ["", "/"]))
    |> Enum.map(&singular/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp variants(name) do
    normalized = normalize(name)

    pieces =
      normalized
      |> String.split("/", trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    [normalized | pieces]
    |> Enum.flat_map(fn piece ->
      tokens = String.split(piece, " ", trim: true)
      stripped = Enum.reject(tokens, &(&1 in @descriptors))
      [piece, Enum.join(stripped, " "), Enum.map_join(stripped, " ", &singular/1)]
    end)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp strip_parentheticals(text) do
    text
    |> String.replace(~r/\([^)]*\)/u, " ")
    |> String.replace(~r/\[[^\]]*\]/u, " ")
  end

  defp strip_leading_quantity(text) do
    text
    |> String.replace(
      ~r{^\s*(?:\d+\s+\d+\s*/\s*\d+|\d+\s*/\s*\d+|\d+(?:[.,]\d+)?|[½⅓⅔¼¾⅛⅜⅝⅞])\s*}u,
      ""
    )
    |> String.trim()
  end

  defp singular(word) when is_binary(word) do
    cond do
      String.ends_with?(word, "ies") and String.length(word) > 4 ->
        String.replace_suffix(word, "ies", "y")

      String.ends_with?(word, "oes") ->
        String.replace_suffix(word, "oes", "o")

      String.ends_with?(word, "ses") ->
        String.replace_suffix(word, "ses", "s")

      String.ends_with?(word, "s") and not String.ends_with?(word, ["ss", "us", "is"]) ->
        String.trim_trailing(word, "s")

      true ->
        word
    end
  end

  defp preference(%Ingredient{source: source}) do
    if source == :generic_pending_review, do: 1, else: 0
  end
end

defmodule Mise.Llm.Cache do
  @moduledoc """
  Persistent cache for validated model responses.

  The cache is an optimization, never a source of truth: a hit is decoded,
  schema-validated and nutrition-filtered again before use, and an invalid or
  blocked entry is deleted and treated as a miss. Only successful, validated
  proposals are stored.

  TTL is configured with `config :mise, :llm, cache_ttl_days: N`. Expired entries
  are invisible to `get/2`; `purge_expired/1` is available for the maintenance
  queue.
  """

  import Ecto.Query

  alias Mise.Llm.Cache.Entry
  alias Mise.Repo

  @default_ttl_days 14

  @doc "Returns the cached JSON for an unexpired key, or `:miss`."
  def get(cache_key, now \\ DateTime.utc_now()) when is_binary(cache_key) do
    query =
      from entry in Entry,
        where: entry.cache_key == ^cache_key and entry.expires_at > ^now

    case Repo.one(query) do
      nil -> :miss
      entry -> {:ok, entry.response_json}
    end
  end

  @doc """
  Stores a validated response, replacing any existing entry for the key.

  `attrs` must include `:intent`, `:model`, `:prompt_hash` and `:response_json`.
  """
  def put(cache_key, attrs) when is_binary(cache_key) and is_map(attrs) do
    attrs =
      attrs
      |> Map.put(:cache_key, cache_key)
      |> Map.put_new_lazy(:expires_at, &expiry/0)

    %Entry{}
    |> Entry.changeset(attrs)
    |> Repo.insert(
      on_conflict: {:replace, [:response_json, :expires_at, :updated_at]},
      conflict_target: :cache_key
    )
  end

  def delete(cache_key) when is_binary(cache_key) do
    Repo.delete_all(from entry in Entry, where: entry.cache_key == ^cache_key)
  end

  @doc "Drops expired rows. Safe to call from the maintenance queue."
  def purge_expired(now \\ DateTime.utc_now()) do
    Repo.delete_all(from entry in Entry, where: entry.expires_at <= ^now)
  end

  @doc "Configured TTL in days (default 14)."
  def ttl_days do
    :mise
    |> Application.get_env(:llm, [])
    |> Keyword.get(:cache_ttl_days, @default_ttl_days)
  end

  defp expiry do
    DateTime.utc_now()
    |> DateTime.add(ttl_days() * 86_400, :second)
    |> DateTime.truncate(:second)
  end
end

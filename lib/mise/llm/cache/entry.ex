defmodule Mise.Llm.Cache.Entry do
  @moduledoc """
  A cached, validated model response.

  `cache_key` is a hash of intent + rendered prompt + model + nutrition mode, so
  a partner-filtered answer can never be served to an opted-in user (or the
  reverse). `response_json` is the validated payload; it is re-validated and
  re-filtered when read.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "llm_cache" do
    field :cache_key, :string
    field :intent, :string
    field :model, :string
    field :prompt_hash, :string
    field :response_json, :string
    field :expires_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  def changeset(entry, attrs) do
    entry
    |> cast(attrs, [:cache_key, :intent, :model, :prompt_hash, :response_json, :expires_at])
    |> validate_required([:cache_key, :intent, :model, :prompt_hash, :response_json, :expires_at])
    |> unique_constraint(:cache_key)
  end
end

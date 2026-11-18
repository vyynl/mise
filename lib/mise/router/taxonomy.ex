defmodule Mise.Router.Taxonomy do
  @moduledoc """
  Stable intent IDs from `mise-spec.md` §6.

  IDs are strings on purpose: they are persisted in logs, prompts and proposals,
  and a string never risks atom exhaustion. The classifier, validators, prompt
  registry and turn log all use this list as the single vocabulary.

  `admin.*` is UI-only by spec and is deliberately **not** a chat intent; the
  pipeline rejects it. `qa.general` is the only prose intent.
  """

  @ids Mise.Intents.ids()

  @prose ["qa.general"]
  @admin_prefix "admin."

  @doc "Every chat intent ID, in spec order."
  def ids, do: @ids

  def prose_ids, do: @prose

  def known?(id) when is_binary(id), do: id in @ids or admin_id?(id)

  @doc "The spec's `admin.*` family. UI-only; never routed from chat."
  def admin_id?(id) when is_binary(id), do: String.starts_with?(id, @admin_prefix)

  @doc "An action intent (everything except prose and admin surfaces)."
  def action?(id) when is_binary(id), do: id in @ids and id not in @prose

  def prose?(id) when is_binary(id), do: id in @prose

  @doc "Intents a chat turn may produce."
  def chat_ids, do: @ids
end

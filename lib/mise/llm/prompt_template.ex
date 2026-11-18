defmodule Mise.Llm.PromptTemplate do
  @moduledoc """
  A versioned prompt template and the schema of its expected output.

  `name`/`version` are recorded on every proposal and cache entry so a prompt
  change is traceable. `template` is a plain `{{placeholder}}` string rendered by
  `render/2`; it is deliberately not EEx, so prompt content cannot execute code.
  """

  @type t :: %__MODULE__{
          name: atom(),
          version: String.t(),
          intent: String.t(),
          system: String.t(),
          template: String.t(),
          schema: Keyword.t(),
          required_assigns: [atom()]
        }

  defstruct [:name, :version, :intent, :system, :template, :schema, required_assigns: [:input]]

  @doc """
  Renders `template` with the given assigns.

  Every entry in `required_assigns` must be present; a missing value is an error
  rather than a blank spot in the prompt.
  """
  def render(%__MODULE__{} = template, assigns) when is_map(assigns) do
    template.required_assigns
    |> Enum.reduce_while({:ok, template.template}, fn key, {:ok, acc} ->
      case Map.fetch(assigns, key) do
        {:ok, value} ->
          {:cont, {:ok, String.replace(acc, "{{#{key}}}", to_string(value))}}

        :error ->
          {:halt, {:error, {:missing_assign, key}}}
      end
    end)
  end
end

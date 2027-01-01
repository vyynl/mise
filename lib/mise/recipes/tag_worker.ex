defmodule Mise.Recipes.TagWorker do
  @moduledoc """
  Enriches recipe tags through the configured decision-model connection
  (Perplexity Decider), applying
  them through `Recipes.apply_auto_tags/2`. Manual tags are never overwritten;
  deterministic tags already exist as the no-key fallback.
  """

  use Oban.Worker,
    queue: :llm,
    max_attempts: 3,
    unique: [fields: [:args, :queue], period: 120]

  alias Mise.Llm
  alias Mise.Recipes
  alias Mise.Recipes.Recipe

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"recipe_id" => id}}) when is_integer(id) do
    case Recipes.get_recipe(id) do
      %Recipe{} = recipe ->
        context = %{
          show_nutrition: false,
          input: "#{recipe.title}\n#{Enum.join(recipe.raw_ingredients || [], "\n")}",
          context: %{
            role: recipe.role,
            cuisine: recipe.cuisine,
            main_protein: recipe.main_protein,
            prep_minutes: recipe.prep_minutes,
            cook_minutes: recipe.cook_minutes,
            notes: recipe.notes,
            instructions: String.slice(recipe.instructions || "", 0, 1500)
          }
        }

        case Llm.propose_internal("recipe.tag", context) do
          {:ok, proposal} ->
            _ = Recipes.apply_auto_tags(recipe, Map.drop(proposal.payload, [:confidence]))
            :ok

          _other ->
            :ok
        end

      nil ->
        :ok
    end
  end

  def perform(_job), do: :ok
end

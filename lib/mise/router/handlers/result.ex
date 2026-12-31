defmodule Mise.Router.Handlers.Result do
  @moduledoc """
  The typed value a production commit handler returns to a surface.

  `:kind` selects a card renderer in the chat LiveView. `:data` is plain display
  data: no planner pool, no candidate tags, no nutrition fields. `:value` is an
  internal carry that must never be rendered, today the
  `%Mise.Planner.Proposal{}` a later confirmation turn applies. Nothing in this
  struct is model output; a surface still passes composed text through
  `Mise.Nutrition.filter/2` for a hidden-nutrition viewer.
  """

  @type kind ::
          :recipe_matches
          | :plan_proposal
          | :plan_applied
          | :plan_approved
          | :slot_updated
          | :waste_resolved
          | :shopping_added
          | :shopping_checked
          | :shopping_removed
          | :shopping_moved
          | :profile_goals_set
          | :recipe_draft
          | :recipe_created
          | :recipe_adapted

  @type t :: %__MODULE__{kind: kind(), data: map(), value: term()}

  defstruct [:kind, :value, data: %{}]
end

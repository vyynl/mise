defmodule Mise.Planner.Proposal do
  @moduledoc """
  A proposed meal plan. It is a value until `Mise.Planner.apply/3` writes it.

  `audit` is the waste audit of the proposed slots. `pool` records where the
  candidates came from (`:llm` or deterministic `:catalog` fallback) so a later
  surface can explain a less preference-aware plan. The pool is internal data;
  a renderer must use the narrative path, never render `pool` directly.
  """

  @type t :: %__MODULE__{
          week_plan_id: integer(),
          selection: Mise.Planner.Solver.Selection.t(),
          audit: map(),
          pool: Mise.Planner.Pool.t()
        }

  defstruct [:week_plan_id, :selection, :audit, :pool]
end

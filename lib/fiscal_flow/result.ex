defmodule FiscalFlow.Result do
  @moduledoc """
  What `FiscalFlow.run/3` returns.

    * `outcome` - `:skipped` (trigger did not match), `:changed`, `:unchanged` (no change was
      made) or `:rejected` (a `fail` node ran).
    * `payload` - the final payload. In every outcome but `:changed` it is the original,
      untouched.
    * `changes` - `%{path, before, after, node_id, flow}` per write (the node that wrote it and
      the key of its sub-flow, `nil` for the main definition), with the concrete path
      (`"items.2.icms.cst"`). `before` is `nil` when the path did not exist; `after` is `nil`
      after an `unset`. Empty unless `:changed`.
    * `trace` - `%{node_id, flow, type, result, item_index}` in execution order. `flow` is the
      sub-flow key (`nil` for the main definition), `item_index` is set inside `for_each_item`.
      The trigger appears as `node_id: "trigger"`, `type: :trigger`.
    * `side_effects` - `:webhook` and `:email` requests with resolved values. Nothing is sent.
      Empty unless `:changed` or `:unchanged`.
    * `rejection` - `%{node_id, message}` when `:rejected`, else `nil`.
    * `nodes_executed` - how many nodes ran (counts against `:max_nodes_executed`).
  """

  @type outcome :: :skipped | :changed | :unchanged | :rejected

  @type change :: %{
          path: String.t(),
          before: term(),
          after: term(),
          node_id: String.t(),
          flow: String.t() | nil
        }

  @type trace_entry :: %{
          node_id: String.t(),
          flow: String.t() | nil,
          type: atom(),
          result: term(),
          item_index: non_neg_integer() | nil
        }

  @type side_effect :: %{
          required(:type) => :webhook | :email,
          required(:node_id) => String.t(),
          optional(atom()) => term()
        }

  @type t :: %__MODULE__{
          outcome: outcome(),
          payload: map(),
          changes: [change()],
          trace: [trace_entry()],
          side_effects: [side_effect()],
          rejection: %{node_id: String.t(), message: String.t()} | nil,
          nodes_executed: non_neg_integer()
        }

  @enforce_keys [:outcome, :payload]
  defstruct [
    :outcome,
    :payload,
    changes: [],
    trace: [],
    side_effects: [],
    rejection: nil,
    nodes_executed: 0
  ]
end

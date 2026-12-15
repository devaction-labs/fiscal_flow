defmodule FiscalFlow.Limits do
  @moduledoc false

  @defaults %{
    max_nodes_executed: 2000,
    max_depth: 5,
    max_definition_nodes: 500,
    timeout_ms: 200
  }

  @type t :: %{
          max_nodes_executed: non_neg_integer(),
          max_depth: non_neg_integer(),
          max_definition_nodes: non_neg_integer(),
          timeout_ms: non_neg_integer()
        }

  @spec defaults() :: t()
  def defaults, do: @defaults

  @spec from_opts(keyword()) :: t()
  def from_opts(opts) do
    given = opts |> Keyword.get(:limits, []) |> Map.new()
    Map.merge(@defaults, Map.take(given, Map.keys(@defaults)))
  end
end

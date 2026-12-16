defmodule FiscalFlow do
  @moduledoc """
  A pure engine for fiscal automations: no database, no network, no Phoenix.

  A flow is a tree (see the README for the full JSON): a `trigger` with conditions and a list
  of `steps`. `validate/2` checks a definition and returns every problem found; `run/3`
  applies it to a payload and reports what changed, what was traced and which side effects
  (webhooks, e-mails) the caller should schedule. Nothing is sent from here.

  Definitions and payloads are maps with string keys (decoded JSON). Error messages are in
  Brazilian Portuguese and always come with a stable `code` atom.

  ## Options

  Both `validate/2` and `run/3` take:

    * `:subflows` - `%{key => definition}`, the sub-flows `run_flow` and `for_each_item`
      can call. A sub-flow has the same shape as a main definition. Its `trigger` is optional
      and ignored.
    * `:context` - `%{"company" => %{...}}`: read-only roots (`company.cnpj`). `company` is
      always a reserved root; every key of the map is one. `set`/`unset` on them is a
      validation error.
    * `:tax_catalog` - see `FiscalFlow.TaxCatalog`. Without it `set_tax` is a validation error
      (`:tax_catalog_missing`).
    * `:limits` - `[max_nodes_executed: 2000, max_depth: 5, max_definition_nodes: 500,
      timeout_ms: 200]`. `max_definition_nodes` counts the nodes of each definition
      separately; `max_depth` is how deep `run_flow`/`for_each_item` calls may nest.

  `validate/2` also accepts `kind: :subflow` (trigger not required) and `scope: :item` (check
  the definition as one executed by `for_each_item`) to validate a sub-flow on its own.

  `run/3` also takes `:number_output`: how numbers computed by formulas (a literal `number` keeps its JSON type)
  are written to the payload. `:float` (default) writes an integer when the value is whole
  and a float otherwise; `:string` writes `"12.50"`; `:decimal` writes the `Decimal`.
  Values copied with `path` are never converted.
  """

  alias FiscalFlow.{Error, Result, Runner, Validator}

  @type definition :: map()
  @type payload :: map()

  @doc """
  Validates a definition and the sub-flows it reaches. Returns all the errors, not just the
  first.

      iex> FiscalFlow.validate(%{"schema_version" => 1, "steps" => []}, [])
      {:error, [
        %FiscalFlow.Error{code: :trigger_required, message: "O fluxo precisa de um gatilho (trigger) com condições.", path: "trigger"},
        %FiscalFlow.Error{code: :branch_not_terminated, message: "Todo ramo deve terminar em finish ou fail.", path: "steps"}
      ]}
  """
  @spec validate(definition(), keyword()) :: :ok | {:error, [Error.t()]}
  def validate(definition, opts \\ []) do
    case Validator.validate(definition, opts) do
      [] -> :ok
      errors -> {:error, errors}
    end
  end

  @doc """
  Runs a main definition over a payload.

  The definition is validated first (with the same options); if it is invalid the first
  validation error is returned, so call `validate/2` when you need all of them. An execution
  error (missing path, division by zero, limit exceeded...) is `{:error, error}` with the
  `node_id`; a `fail` node is not an error, it is a `:rejected` result.
  """
  @spec run(definition(), payload(), keyword()) :: {:ok, Result.t()} | {:error, Error.t()}
  def run(definition, payload, opts \\ [])

  def run(definition, payload, opts) when is_map(payload) do
    opts = Keyword.drop(opts, [:kind, :scope])
    output = Keyword.get(opts, :number_output, :float)

    unless output in [:float, :string, :decimal] do
      raise ArgumentError,
            ":number_output must be :float, :string or :decimal, got: #{inspect(output)}"
    end

    case Validator.validate(definition, opts) do
      [] -> Runner.run(definition, payload, opts)
      [first | _] -> {:error, first}
    end
  end

  def run(_definition, _payload, _opts) do
    {:error, Error.new(:invalid_payload, "O documento deve ser um objeto JSON.")}
  end
end

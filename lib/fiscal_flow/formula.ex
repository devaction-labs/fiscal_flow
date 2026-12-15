defmodule FiscalFlow.Formula do
  @moduledoc """
  The formula language: a small expression language interpreted by the library. Nothing is
  ever compiled or evaluated as Elixir code.

  ## Syntax

    * numbers: `12`, `0.12` (decimal literals, no exponent)
    * text: `"between double quotes"` (escapes: `\\"` and `\\\\`)
    * paths: `item.unit_price`, `document.recipient.address.state`, `company.state`
    * operators: unary `-`, `* /`, `+ -`, parentheses
    * comparisons (only meaningful as the first argument of `if`): `== != > >= < <=`
      joined with `and`, `or`, `not`
    * functions: `round(x, places)` (half-up), `min(...)`, `max(...)`, `abs(x)`,
      `concat(...)`, `upper(x)`, `lower(x)`, `coalesce(a, b, ...)`, `if(cond, a, b)`

  Arithmetic is Decimal (28 digits, half-up). A numeric string in the payload (`"12.50"`)
  works as a number. A missing path outside `coalesce` is a runtime error, and so is a
  division by zero or a value of the wrong type.

  A formula is limited to 2000 bytes and 64 levels of nesting.
  """

  alias FiscalFlow.Error
  alias FiscalFlow.Formula.{Evaluator, Parser, Tokenizer, Types}

  @type ast :: term()

  @max_length 2000

  @doc """
  Parses and type-checks a formula.

      iex> {:ok, ast} = FiscalFlow.Formula.parse("round(item.price * 2, 2)")
      iex> FiscalFlow.Formula.paths(ast)
      [["item", "price"]]

      iex> {:error, error} = FiscalFlow.Formula.parse("1 +")
      iex> error.code
      :formula_syntax
  """
  @spec parse(term()) :: {:ok, ast()} | {:error, Error.t()}
  def parse(source) when is_binary(source) and byte_size(source) <= @max_length do
    with {:ok, tokens} <- Tokenizer.tokenize(source),
         {:ok, ast} <- Parser.parse(tokens),
         :ok <- Types.check(ast) do
      {:ok, ast}
    end
  end

  def parse(source) when is_binary(source) do
    {:error,
     Error.new(
       :formula_too_complex,
       "Fórmula longa demais (máximo de #{@max_length} caracteres)."
     )}
  end

  def parse(_) do
    {:error, Error.new(:formula_syntax, "A fórmula deve ser um texto.")}
  end

  @doc "Every payload path a formula reads, as segment lists."
  @spec paths(ast()) :: [[String.t()]]
  def paths(ast), do: ast |> collect_paths([]) |> Enum.reverse() |> Enum.uniq()

  defp collect_paths({:path, segments}, acc), do: [segments | acc]
  defp collect_paths({:num, _}, acc), do: acc
  defp collect_paths({:str, _}, acc), do: acc
  defp collect_paths({:neg, a}, acc), do: collect_paths(a, acc)
  defp collect_paths({:not, a}, acc), do: collect_paths(a, acc)
  defp collect_paths({:call, _, args}, acc), do: Enum.reduce(args, acc, &collect_paths/2)
  defp collect_paths({_op, a, b}, acc), do: collect_paths(b, collect_paths(a, acc))

  @doc """
  Evaluates a parsed formula against a scope (`%{payload:, context:, item_index:}`).
  Returns a `Decimal` or a string.
  """
  @spec eval(ast(), map()) :: {:ok, Decimal.t() | String.t()} | {:error, Error.t()}
  def eval(ast, scope), do: Evaluator.eval(ast, scope)
end

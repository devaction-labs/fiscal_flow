defmodule FiscalFlow.Formula.Types do
  @moduledoc false
  # Static check of a parsed formula: arities and the kind of value each position takes.
  # Kinds: :num, :text, :bool, :any (a path, only known at run time).

  alias FiscalFlow.Error

  @spec check(term()) :: :ok | {:error, Error.t()}
  def check(ast) do
    case kind(ast) do
      {:ok, :bool} ->
        {:error,
         Error.new(:formula_type, "A fórmula não pode resultar em uma comparação; use if(...).")}

      {:ok, _} ->
        :ok

      {:error, _} = error ->
        error
    end
  end

  defp kind({:num, _}), do: {:ok, :num}
  defp kind({:str, _}), do: {:ok, :text}
  defp kind({:path, _}), do: {:ok, :any}
  defp kind({:neg, a}), do: numeric([a], :num)
  defp kind({op, a, b}) when op in [:add, :sub, :mul, :div], do: numeric([a, b], :num)
  defp kind({op, a, b}) when op in [:gt, :gte, :lt, :lte], do: numeric([a, b], :bool)
  defp kind({op, a, b}) when op in [:eq, :neq], do: scalar([a, b], :bool)
  defp kind({op, a, b}) when op in [:and, :or], do: boolean([a, b])
  defp kind({:not, a}), do: boolean([a])

  defp kind({:call, name, args}) do
    case arity(name, length(args)) do
      :ok ->
        call_kind(name, args)

      :error ->
        {:error, Error.new(:formula_arity, "Número de argumentos inválido para #{name}().")}
    end
  end

  defp call_kind(name, args) when name in [:round, :min, :max, :abs], do: numeric(args, :num)
  defp call_kind(name, args) when name in [:concat, :upper, :lower], do: scalar(args, :text)
  defp call_kind(:coalesce, args), do: scalar(args, :any)

  defp call_kind(:if, [cond_expr, a, b]) do
    with {:ok, :bool} <- kind(cond_expr) |> expect_bool(),
         {:ok, _} <- scalar([a, b], :any) do
      {:ok, :any}
    end
  end

  defp expect_bool({:ok, :bool}), do: {:ok, :bool}

  defp expect_bool({:ok, _}),
    do:
      {:error,
       Error.new(
         :formula_type,
         "O primeiro argumento de if() deve ser uma condição (a == b, a > b, ...)."
       )}

  defp expect_bool(error), do: error

  defp arity(:round, 2), do: :ok
  defp arity(:abs, 1), do: :ok
  defp arity(:upper, 1), do: :ok
  defp arity(:lower, 1), do: :ok
  defp arity(:if, 3), do: :ok
  defp arity(name, n) when name in [:min, :max, :concat] and n >= 1, do: :ok
  defp arity(:coalesce, n) when n >= 2, do: :ok
  defp arity(_, _), do: :error

  defp numeric(args, result),
    do: all(args, [:num, :any], result, "Operação numérica com valor que não é número.")

  defp scalar(args, result),
    do: all(args, [:num, :text, :any], result, "Uma condição não pode ser usada como valor.")

  defp boolean(args), do: all(args, [:bool], :bool, "and, or e not só aceitam condições.")

  defp all(args, allowed, result, message) do
    Enum.reduce_while(args, {:ok, result}, fn arg, acc ->
      case check_arg(arg, allowed, message) do
        :ok -> {:cont, acc}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp check_arg(arg, allowed, message) do
    case kind(arg) do
      {:ok, k} -> if k in allowed, do: :ok, else: {:error, Error.new(:formula_type, message)}
      {:error, _} = error -> error
    end
  end
end

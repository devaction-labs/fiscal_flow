defmodule FiscalFlow.Formula.Evaluator do
  @moduledoc false
  # Tree-walking interpreter. Internal failures are thrown as `{:formula_error, %Error{}}`
  # and turned into `{:error, _}` at the boundary.

  alias FiscalFlow.{Compare, Error, Number, Path}

  @places 0..20

  @spec eval(term(), map()) :: {:ok, Decimal.t() | String.t()} | {:error, Error.t()}
  def eval(ast, scope) do
    context = %Decimal.Context{precision: 28, rounding: :half_up}

    try do
      {:ok, Decimal.Context.with(context, fn -> value(ast, scope) end)}
    catch
      {:formula_error, %Error{} = error} -> {:error, error}
    end
  end

  defp value({:num, number}, _scope), do: number
  defp value({:str, string}, _scope), do: string
  defp value({:path, segments}, scope), do: read(segments, scope)
  defp value({:neg, a}, scope), do: a |> value(scope) |> num!() |> Decimal.negate()

  defp value({:add, a, b}, scope), do: Decimal.add(num!(value(a, scope)), num!(value(b, scope)))
  defp value({:sub, a, b}, scope), do: Decimal.sub(num!(value(a, scope)), num!(value(b, scope)))
  defp value({:mul, a, b}, scope), do: Decimal.mult(num!(value(a, scope)), num!(value(b, scope)))

  defp value({:div, a, b}, scope) do
    x = num!(value(a, scope))
    y = num!(value(b, scope))

    if Decimal.eq?(y, 0),
      do: fail(:division_by_zero, "Divisão por zero na fórmula."),
      else: Decimal.div(x, y)
  end

  defp value({:call, :round, [x, places]}, scope) do
    n = num!(value(places, scope))

    if Number.integral?(n) and Decimal.to_integer(n) in @places do
      Decimal.round(num!(value(x, scope)), Decimal.to_integer(n), :half_up)
    else
      fail(:formula_argument, "round() aceita de 0 a 20 casas decimais.")
    end
  end

  defp value({:call, :min, args}, scope), do: fold_numbers(args, scope, &Decimal.min/2)
  defp value({:call, :max, args}, scope), do: fold_numbers(args, scope, &Decimal.max/2)
  defp value({:call, :abs, [a]}, scope), do: a |> value(scope) |> num!() |> Decimal.abs()

  defp value({:call, :concat, args}, scope),
    do: args |> Enum.map(&(&1 |> value(scope) |> text!())) |> IO.iodata_to_binary()

  defp value({:call, :upper, [a]}, scope), do: a |> value(scope) |> text!() |> String.upcase()
  defp value({:call, :lower, [a]}, scope), do: a |> value(scope) |> text!() |> String.downcase()
  defp value({:call, :coalesce, args}, scope), do: coalesce(args, scope)

  defp value({:call, :if, [condition, a, b]}, scope) do
    if truthy(condition, scope), do: value(a, scope), else: value(b, scope)
  end

  defp value(other, _scope) do
    # comparison nodes are only valid under `if`, and `Types` guarantees that
    fail(:formula_type, "Expressão inválida na fórmula: #{inspect(elem(other, 0))}.")
  end

  defp truthy({:and, a, b}, scope), do: truthy(a, scope) and truthy(b, scope)
  defp truthy({:or, a, b}, scope), do: truthy(a, scope) or truthy(b, scope)
  defp truthy({:not, a}, scope), do: not truthy(a, scope)
  defp truthy({:eq, a, b}, scope), do: Compare.eq?(value(a, scope), value(b, scope))
  defp truthy({:neq, a, b}, scope), do: not Compare.eq?(value(a, scope), value(b, scope))

  defp truthy({op, a, b}, scope) when op in [:gt, :gte, :lt, :lte] do
    case Compare.compare(value(a, scope), value(b, scope)) do
      nil -> fail(:formula_type, "Comparação numérica com valor que não é número.")
      order -> ordered?(op, order)
    end
  end

  defp truthy(_other, _scope), do: fail(:formula_type, "Condição inválida na fórmula.")

  defp ordered?(:gt, order), do: order == :gt
  defp ordered?(:gte, order), do: order in [:gt, :eq]
  defp ordered?(:lt, order), do: order == :lt
  defp ordered?(:lte, order), do: order in [:lt, :eq]

  defp fold_numbers([first | rest], scope, fun) do
    Enum.reduce(rest, num!(value(first, scope)), fn arg, acc ->
      fun.(acc, num!(value(arg, scope)))
    end)
  end

  # Missing paths and empty values fall through to the next argument; the last one is
  # evaluated for real, so `coalesce(a, 0)` never fails on `a`.
  defp coalesce([last], scope), do: value(last, scope)

  defp coalesce([arg | rest], scope) do
    result =
      try do
        {:ok, value(arg, scope)}
      catch
        {:formula_error, %Error{code: :path_not_found}} -> :skip
      end

    case result do
      {:ok, ""} -> coalesce(rest, scope)
      {:ok, found} -> found
      :skip -> coalesce(rest, scope)
    end
  end

  defp read(segments, scope) do
    case Path.fetch(segments, scope) do
      {:ok, nil} -> missing(segments)
      {:ok, found} -> scalar!(found, segments)
      :missing -> missing(segments)
    end
  end

  defp scalar!(found, segments) do
    cond do
      is_binary(found) or is_boolean(found) ->
        found

      Number.number?(found) ->
        elem(Number.to_decimal(found), 1)

      true ->
        fail(
          :formula_type,
          "O caminho #{Path.to_string(segments)} não é um valor simples.",
          Path.to_string(segments)
        )
    end
  end

  @spec missing([term()]) :: no_return()
  defp missing(segments) do
    path = Path.to_string(segments)
    fail(:path_not_found, "Caminho não encontrado no documento: #{path}.", path)
  end

  defp num!(%Decimal{} = decimal), do: decimal

  defp num!(other) do
    case Number.to_decimal(other) do
      {:ok, decimal} -> decimal
      :error -> fail(:formula_type, "Esperava um número, mas o valor não é numérico.")
    end
  end

  defp text!(%Decimal{} = decimal), do: Decimal.to_string(decimal, :normal)

  defp text!(other) do
    case Number.to_text(other) do
      {:ok, text} -> text
      :error -> fail(:formula_type, "Esperava um texto, mas o valor não é um valor simples.")
    end
  end

  @spec fail(atom(), String.t()) :: no_return()
  defp fail(code, message), do: fail(code, message, nil)

  @spec fail(atom(), String.t(), String.t() | nil) :: no_return()
  defp fail(code, message, path),
    do: throw({:formula_error, Error.new(code, message, path: path)})
end

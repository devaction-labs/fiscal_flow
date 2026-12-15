defmodule FiscalFlow.Formula.Parser do
  @moduledoc false
  # Pratt parser. One grammar for arithmetic and boolean expressions; `Types` rejects the
  # combinations that make no sense (a comparison as a result, text in arithmetic, ...).

  alias FiscalFlow.Error

  @max_depth 64

  @functions %{
    "round" => :round,
    "min" => :min,
    "max" => :max,
    "abs" => :abs,
    "concat" => :concat,
    "upper" => :upper,
    "lower" => :lower,
    "coalesce" => :coalesce,
    "if" => :if
  }

  # left binding power, AST tag
  @infix %{
    {:kw, :or} => {10, :or},
    {:kw, :and} => {20, :and},
    {:op, :eq} => {40, :eq},
    {:op, :neq} => {40, :neq},
    {:op, :gt} => {40, :gt},
    {:op, :gte} => {40, :gte},
    {:op, :lt} => {40, :lt},
    {:op, :lte} => {40, :lte},
    {:op, :plus} => {50, :add},
    {:op, :minus} => {50, :sub},
    {:op, :star} => {60, :mul},
    {:op, :slash} => {60, :div}
  }

  @not_bp 30
  @neg_bp 70

  @spec parse([FiscalFlow.Formula.Tokenizer.token()]) :: {:ok, term()} | {:error, Error.t()}
  def parse([]), do: {:error, syntax("Fórmula vazia.")}

  def parse(tokens) do
    case expr(tokens, 0, 0) do
      {:ok, ast, []} ->
        {:ok, ast}

      {:ok, _ast, [token | _]} ->
        {:error, syntax("Trecho inesperado na fórmula: #{show(token)}.")}

      {:error, _} = error ->
        error
    end
  end

  defp expr(_tokens, _min_bp, depth) when depth > @max_depth do
    {:error, Error.new(:formula_too_complex, "Fórmula aninhada demais.")}
  end

  defp expr(tokens, min_bp, depth) do
    with {:ok, left, rest} <- prefix(tokens, depth) do
      infix(left, rest, min_bp, depth)
    end
  end

  defp infix(left, [token | rest] = tokens, min_bp, depth) do
    case Map.fetch(@infix, token) do
      {:ok, {bp, tag}} when bp >= min_bp ->
        with {:ok, right, rest} <- expr(rest, bp + 1, depth + 1) do
          infix({tag, left, right}, rest, min_bp, depth)
        end

      _ ->
        {:ok, left, tokens}
    end
  end

  defp infix(left, [], _min_bp, _depth), do: {:ok, left, []}

  defp prefix([{:num, number} | rest], _depth), do: {:ok, {:num, number}, rest}
  defp prefix([{:str, string} | rest], _depth), do: {:ok, {:str, string}, rest}

  defp prefix([{:ident, name}, {:op, :lparen} | rest], depth), do: call(name, rest, depth)
  defp prefix([{:ident, name} | rest], _depth), do: {:ok, {:path, String.split(name, ".")}, rest}

  defp prefix([{:op, :minus} | rest], depth) do
    with {:ok, operand, rest} <- expr(rest, @neg_bp, depth + 1), do: {:ok, {:neg, operand}, rest}
  end

  defp prefix([{:kw, :not} | rest], depth) do
    with {:ok, operand, rest} <- expr(rest, @not_bp, depth + 1), do: {:ok, {:not, operand}, rest}
  end

  defp prefix([{:op, :lparen} | rest], depth) do
    with {:ok, inner, rest} <- expr(rest, 0, depth + 1) do
      case rest do
        [{:op, :rparen} | rest] -> {:ok, inner, rest}
        _ -> {:error, syntax("Parêntese sem fechamento.")}
      end
    end
  end

  defp prefix([token | _], _depth),
    do: {:error, syntax("Trecho inesperado na fórmula: #{show(token)}.")}

  defp prefix([], _depth), do: {:error, syntax("A fórmula terminou antes do esperado.")}

  defp call(name, tokens, depth) do
    case Map.fetch(@functions, name) do
      {:ok, function} ->
        with {:ok, args, rest} <- args(tokens, depth) do
          {:ok, {:call, function, args}, rest}
        end

      :error ->
        {:error,
         Error.new(
           :formula_unknown_function,
           "Função desconhecida na fórmula: #{truncate(name)}."
         )}
    end
  end

  defp args([{:op, :rparen} | rest], _depth), do: {:ok, [], rest}
  defp args(tokens, depth), do: args(tokens, depth, [])

  defp args(tokens, depth, acc) do
    with {:ok, arg, rest} <- expr(tokens, 0, depth + 1) do
      case rest do
        [{:op, :comma} | rest] -> args(rest, depth, [arg | acc])
        [{:op, :rparen} | rest] -> {:ok, Enum.reverse([arg | acc]), rest}
        _ -> {:error, syntax("Esperava vírgula ou fecha-parêntese nos argumentos da função.")}
      end
    end
  end

  defp show({:num, number}), do: Decimal.to_string(number)
  defp show({:str, _}), do: "texto"
  defp show({:ident, name}), do: truncate(name)
  defp show({:kw, kw}), do: Atom.to_string(kw)
  defp show({:op, op}), do: Atom.to_string(op)

  defp truncate(name), do: String.slice(name, 0, 40)

  defp syntax(message), do: Error.new(:formula_syntax, message)
end

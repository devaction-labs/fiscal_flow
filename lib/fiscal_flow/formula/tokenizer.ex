defmodule FiscalFlow.Formula.Tokenizer do
  @moduledoc false

  alias FiscalFlow.Error

  @type token ::
          {:num, Decimal.t()}
          | {:str, String.t()}
          | {:ident, String.t()}
          | {:kw, :and | :or | :not}
          | {:op, atom()}

  @spec tokenize(binary()) :: {:ok, [token()]} | {:error, Error.t()}
  def tokenize(source), do: lex(source, [])

  defp lex(<<>>, acc), do: {:ok, Enum.reverse(acc)}
  defp lex(<<c, rest::binary>>, acc) when c in [?\s, ?\t, ?\n, ?\r], do: lex(rest, acc)

  defp lex(<<"==", rest::binary>>, acc), do: lex(rest, [{:op, :eq} | acc])
  defp lex(<<"!=", rest::binary>>, acc), do: lex(rest, [{:op, :neq} | acc])
  defp lex(<<">=", rest::binary>>, acc), do: lex(rest, [{:op, :gte} | acc])
  defp lex(<<"<=", rest::binary>>, acc), do: lex(rest, [{:op, :lte} | acc])
  defp lex(<<">", rest::binary>>, acc), do: lex(rest, [{:op, :gt} | acc])
  defp lex(<<"<", rest::binary>>, acc), do: lex(rest, [{:op, :lt} | acc])
  defp lex(<<"+", rest::binary>>, acc), do: lex(rest, [{:op, :plus} | acc])
  defp lex(<<"-", rest::binary>>, acc), do: lex(rest, [{:op, :minus} | acc])
  defp lex(<<"*", rest::binary>>, acc), do: lex(rest, [{:op, :star} | acc])
  defp lex(<<"/", rest::binary>>, acc), do: lex(rest, [{:op, :slash} | acc])
  defp lex(<<"(", rest::binary>>, acc), do: lex(rest, [{:op, :lparen} | acc])
  defp lex(<<")", rest::binary>>, acc), do: lex(rest, [{:op, :rparen} | acc])
  defp lex(<<",", rest::binary>>, acc), do: lex(rest, [{:op, :comma} | acc])

  defp lex(<<"\"", rest::binary>>, acc) do
    case lex_string(rest, []) do
      {:ok, string, rest} -> lex(rest, [{:str, string} | acc])
      :error -> {:error, syntax("Texto sem aspas de fechamento.")}
    end
  end

  defp lex(<<c, _::binary>> = source, acc) when c in ?0..?9 do
    {int, rest} = take_while(source, &digit?/1)

    case rest do
      <<".", d, _::binary>> when d in ?0..?9 ->
        <<".", after_dot::binary>> = rest
        {frac, rest} = take_while(after_dot, &digit?/1)
        lex(rest, [{:num, Decimal.new(int <> "." <> frac)} | acc])

      _ ->
        lex(rest, [{:num, Decimal.new(int)} | acc])
    end
  end

  defp lex(<<c, _::binary>> = source, acc) when c in ?a..?z or c in ?A..?Z or c == ?_ do
    {ident, rest} = lex_ident(source)

    token =
      case ident do
        "and" -> {:kw, :and}
        "or" -> {:kw, :or}
        "not" -> {:kw, :not}
        _ -> {:ident, ident}
      end

    lex(rest, [token | acc])
  end

  defp lex(<<c, _::binary>>, _acc) do
    shown = if c in 32..126, do: <<c>>, else: "byte #{c}"
    {:error, syntax("Caractere inesperado na fórmula: #{shown}.")}
  end

  defp lex_string(<<"\\\"", rest::binary>>, acc), do: lex_string(rest, ["\"" | acc])
  defp lex_string(<<"\\\\", rest::binary>>, acc), do: lex_string(rest, ["\\" | acc])

  defp lex_string(<<"\"", rest::binary>>, acc),
    do: {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary(), rest}

  defp lex_string(<<c, rest::binary>>, acc), do: lex_string(rest, [<<c>> | acc])
  defp lex_string(<<>>, _acc), do: :error

  # identifier: name(.segment)*, a segment may be numeric (items.0.x)
  defp lex_ident(source) do
    {head, rest} = take_while(source, &word?/1)
    lex_ident_tail(rest, head)
  end

  defp lex_ident_tail(<<".", c, _::binary>> = rest, acc) do
    if word?(c) do
      <<".", after_dot::binary>> = rest
      {segment, rest} = take_while(after_dot, &word?/1)
      lex_ident_tail(rest, acc <> "." <> segment)
    else
      {acc, rest}
    end
  end

  defp lex_ident_tail(rest, acc), do: {acc, rest}

  defp take_while(binary, fun), do: take_while(binary, fun, <<>>)

  defp take_while(<<c, rest::binary>> = binary, fun, acc) do
    if fun.(c), do: take_while(rest, fun, <<acc::binary, c>>), else: {acc, binary}
  end

  defp take_while(<<>>, _fun, acc), do: {acc, <<>>}

  defp digit?(c), do: c in ?0..?9
  defp word?(c), do: c in ?a..?z or c in ?A..?Z or c in ?0..?9 or c == ?_

  defp syntax(message), do: Error.new(:formula_syntax, message)
end

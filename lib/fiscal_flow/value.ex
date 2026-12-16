defmodule FiscalFlow.Value do
  @moduledoc """
  The value of a `set` field, a webhook body entry or a tax field. One of:

      {"text": "fixed"}
      {"number": "12.50"}          # integer, float or decimal string
      {"path": "recipient.address.state"}
      {"formula": "round(item.unit_price * item.quantity * 0.12, 2)"}

  `text` is written as is. `path` copies whatever is at the path (a missing path is an
  error). `number` is written with the JSON type it has in the definition (`3` stays the integer
  `3`, `"300.00"` stays the string `"300.00"`, `1.5` stays a float), so it can fill an integer
  or a string field alike. A `formula` that computes a number yields a Decimal, written
  according to the `:number_output` option (see `FiscalFlow.run/3`).
  """

  alias FiscalFlow.{Error, Formula, Number, Path, PathCheck}

  @kinds ~w(text number path formula)

  @doc false
  @spec validate(term(), map(), String.t() | nil, String.t()) :: [Error.t()]
  def validate(%{} = value, ctx, node_id, at) when map_size(value) == 1 do
    [{kind, content}] = Map.to_list(value)
    validate_kind(kind, content, ctx, node_id, at <> "." <> shown(kind))
  end

  def validate(_value, _ctx, node_id, at) do
    [
      Error.new(
        :invalid_value,
        "O valor deve ser um objeto com uma única chave: text, number, path ou formula.",
        node_id: node_id,
        path: at
      )
    ]
  end

  defp validate_kind("text", content, _ctx, node_id, at) do
    if is_binary(content),
      do: [],
      else: [error(:invalid_value, "O texto fixo deve ser uma string.", node_id, at)]
  end

  defp validate_kind("number", content, _ctx, node_id, at) do
    case Number.to_decimal(content) do
      {:ok, _} when is_integer(content) or is_float(content) or is_binary(content) ->
        []

      {:ok, _} ->
        [
          error(
            :invalid_value,
            "O número fixo deve ser um número ou um texto decimal.",
            node_id,
            at
          )
        ]

      :error ->
        [error(:invalid_value, "O número fixo deve ser numérico (ex.: 12.50).", node_id, at)]
    end
  end

  defp validate_kind("path", content, ctx, node_id, at),
    do: PathCheck.validate(content, ctx, node_id, at, :read)

  defp validate_kind("formula", content, ctx, node_id, at) do
    case Formula.parse(content) do
      {:ok, ast} ->
        ast
        |> Formula.paths()
        |> Enum.flat_map(&PathCheck.validate(Enum.join(&1, "."), ctx, node_id, at, :read))

      {:error, error} ->
        [%{error | node_id: node_id, path: at}]
    end
  end

  defp validate_kind(kind, _content, _ctx, node_id, at) do
    [
      error(
        :invalid_value,
        "Tipo de valor desconhecido: #{shown(kind)} (use #{Enum.join(@kinds, ", ")}).",
        node_id,
        at
      )
    ]
  end

  @doc false
  @spec resolve(map(), map(), :float | :string | :decimal) :: {:ok, term()} | {:error, Error.t()}
  def resolve(%{"text" => text}, _scope, _output), do: {:ok, text}

  def resolve(%{"number" => number}, _scope, _output), do: {:ok, number}

  def resolve(%{"path" => path}, scope, _output) do
    {:ok, segments} = Path.parse(path)

    case Path.fetch(segments, scope) do
      {:ok, value} when not is_nil(value) ->
        {:ok, value}

      _ ->
        {:error,
         Error.new(:path_not_found, "Caminho não encontrado no documento: #{path}.", path: path)}
    end
  end

  def resolve(%{"formula" => source}, scope, output) do
    {:ok, ast} = Formula.parse(source)

    case Formula.eval(ast, scope) do
      {:ok, %Decimal{} = decimal} -> {:ok, Number.output(decimal, output)}
      {:ok, text} -> {:ok, text}
      {:error, _} = error -> error
    end
  end

  defp shown(kind) when is_binary(kind), do: String.slice(kind, 0, 40)
  defp shown(_), do: "?"

  defp error(code, message, node_id, at), do: Error.new(code, message, node_id: node_id, path: at)
end

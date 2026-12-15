defmodule FiscalFlow.Condition do
  @moduledoc """
  Condition groups: `{"all": [...]}` or `{"any": [...]}`, nestable, never empty. A leaf is
  `{"path": ..., "op": ..., "value": ..., "match": ...}`.

  ## Operators

    * `present` / `absent` - the path exists and is not empty / does not exist or is empty.
      Empty means `nil`, `""`, `[]` or `%{}`.
    * `eq` / `neq` - if either side is a number (integer, float, Decimal) both are compared as
      Decimal, so `"12.5"` equals `12.50`. Two texts are compared as exact strings.
      A missing path is never `eq` to anything (so it is always `neq`).
    * `in` / `not_in` - `eq` against any element of a list.
    * `starts_with` - text prefix (an integer value is read as its digits).
    * `gt` `gte` `lt` `lte` - Decimal comparison. A missing or non-numeric value is `false`.

  ## `[]` paths

  `items[].ncm` reads that field from every element of `items`. `match` decides how the
  per-element results combine: `"any"` (default) or `"all"`. On an empty list (or when the
  parent is not a list) both are `false`.
  """

  alias FiscalFlow.{Compare, Error, Number, Path}

  @ops ~w(present absent eq neq in not_in starts_with gt gte lt lte)

  @doc false
  @spec validate(term(), map(), String.t() | nil, String.t()) :: [Error.t()]
  def validate(group, ctx, node_id, at) when is_map(group) do
    case group do
      %{"all" => list} when map_size(group) == 1 ->
        validate_list(list, ctx, node_id, at <> ".all")

      %{"any" => list} when map_size(group) == 1 ->
        validate_list(list, ctx, node_id, at <> ".any")

      _ ->
        validate_leaf(group, ctx, node_id, at)
    end
  end

  def validate(_group, _ctx, node_id, at) do
    [error(:invalid_condition, "A condição deve ser um objeto.", node_id, at, nil)]
  end

  defp validate_list([], _ctx, node_id, at),
    do: [error(:empty_condition_group, "Grupo de condições vazio.", node_id, at, nil)]

  defp validate_list(list, ctx, node_id, at) when is_list(list) do
    list
    |> Enum.with_index()
    |> Enum.flat_map(fn {item, i} -> validate(item, ctx, node_id, "#{at}.#{i}") end)
  end

  defp validate_list(_, _ctx, node_id, at),
    do: [
      error(:invalid_condition, "O grupo deve conter uma lista de condições.", node_id, at, nil)
    ]

  defp validate_leaf(leaf, ctx, node_id, at) do
    op = Map.get(leaf, "op")

    if op in @ops do
      validate_path(leaf, ctx, node_id, at) ++
        validate_value(op, leaf, node_id, at) ++ validate_match(leaf, node_id, at)
    else
      [
        error(
          :unknown_operator,
          "Operador de condição desconhecido ou ausente (use all/any ou op).",
          node_id,
          at,
          nil
        )
      ]
    end
  end

  defp validate_path(leaf, ctx, node_id, at) do
    FiscalFlow.PathCheck.validate(Map.get(leaf, "path"), ctx, node_id, at <> ".path", :wildcard)
  end

  defp validate_value(op, _leaf, _node_id, _at) when op in ["present", "absent"], do: []

  defp validate_value(op, leaf, node_id, at) do
    value = Map.get(leaf, "value")

    if valid_value?(op, value),
      do: [],
      else: [error(:invalid_condition_value, value_message(op), node_id, at <> ".value", nil)]
  end

  defp valid_value?(op, value) when op in ["eq", "neq"], do: scalar?(value)

  defp valid_value?(op, value) when op in ["in", "not_in"],
    do: is_list(value) and Enum.all?(value, &scalar?/1)

  defp valid_value?("starts_with", value), do: is_binary(value) and value != ""
  defp valid_value?(_numeric, value), do: match?({:ok, _}, Number.to_decimal(value))

  defp scalar?(value), do: is_binary(value) or is_number(value) or is_boolean(value)

  defp value_message(op) when op in ["eq", "neq"],
    do: "O valor deve ser texto, número ou booleano."

  defp value_message(op) when op in ["in", "not_in"],
    do: "O valor deve ser uma lista de textos, números ou booleanos."

  defp value_message("starts_with"), do: "O valor deve ser um texto não vazio."
  defp value_message(_), do: "O valor deve ser numérico."

  defp validate_match(leaf, node_id, at) do
    case Map.fetch(leaf, "match") do
      :error ->
        []

      {:ok, match} when match in ["any", "all"] ->
        []

      {:ok, _} ->
        [
          error(
            :invalid_match,
            ~s(O campo match deve ser "any" ou "all".),
            node_id,
            at <> ".match",
            nil
          )
        ]
    end
  end

  defp error(code, message, node_id, path, flow),
    do: Error.new(code, message, node_id: node_id, path: path, flow: flow)

  @doc """
  Evaluates a (validated) group against a scope `%{payload:, context:, item_index:}`.
  """
  @spec evaluate(map(), map()) :: boolean()
  def evaluate(%{"all" => list}, scope), do: Enum.all?(list, &evaluate(&1, scope))
  def evaluate(%{"any" => list}, scope), do: Enum.any?(list, &evaluate(&1, scope))

  def evaluate(%{"op" => op, "path" => path} = leaf, scope) do
    {:ok, segments} = Path.parse(path)
    values = segments |> Path.read(scope) |> Enum.map(&unwrap/1)

    if Path.wildcard?(segments) do
      case Map.get(leaf, "match", "any") do
        "all" -> values != [] and Enum.all?(values, &apply_op(op, &1, leaf))
        _any -> Enum.any?(values, &apply_op(op, &1, leaf))
      end
    else
      apply_op(op, List.first(values), leaf)
    end
  end

  defp unwrap({:ok, value}), do: value
  defp unwrap(:missing), do: nil

  defp apply_op("present", value, _), do: not empty?(value)
  defp apply_op("absent", value, _), do: empty?(value)
  defp apply_op("eq", value, %{"value" => expected}), do: Compare.eq?(value, expected)
  defp apply_op("neq", value, %{"value" => expected}), do: not Compare.eq?(value, expected)
  defp apply_op("in", value, %{"value" => list}), do: Enum.any?(list, &Compare.eq?(value, &1))

  defp apply_op("not_in", value, %{"value" => list}),
    do: not Enum.any?(list, &Compare.eq?(value, &1))

  defp apply_op("starts_with", value, %{"value" => prefix}) do
    case value do
      text when is_binary(text) -> String.starts_with?(text, prefix)
      int when is_integer(int) -> String.starts_with?(Integer.to_string(int), prefix)
      _ -> false
    end
  end

  defp apply_op(op, value, %{"value" => expected}) when op in ["gt", "gte", "lt", "lte"] do
    case Compare.compare(value, expected) do
      nil -> false
      order -> ordered?(op, order)
    end
  end

  defp ordered?("gt", order), do: order == :gt
  defp ordered?("gte", order), do: order in [:gt, :eq]
  defp ordered?("lt", order), do: order == :lt
  defp ordered?("lte", order), do: order in [:lt, :eq]

  defp empty?(nil), do: true
  defp empty?(""), do: true
  defp empty?([]), do: true
  defp empty?(map) when is_map(map), do: map_size(map) == 0
  defp empty?(_), do: false
end

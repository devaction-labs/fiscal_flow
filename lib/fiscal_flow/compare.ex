defmodule FiscalFlow.Compare do
  @moduledoc false
  # Comparison semantics shared by conditions and formulas.

  alias FiscalFlow.Number

  @doc """
  Equality. If at least one side is a real number (integer, float, Decimal) both sides are
  compared as Decimal (`"12.5"` equals `12.50`). Two texts are compared as exact strings.
  `nil` equals nothing.
  """
  @spec eq?(term(), term()) :: boolean()
  def eq?(nil, _), do: false
  def eq?(_, nil), do: false

  def eq?(a, b) do
    cond do
      Number.number?(a) or Number.number?(b) ->
        case {Number.to_decimal(a), Number.to_decimal(b)} do
          {{:ok, x}, {:ok, y}} -> Decimal.equal?(x, y)
          _ -> false
        end

      is_binary(a) and is_binary(b) ->
        a == b

      true ->
        a === b
    end
  end

  @doc "Numeric ordering. `nil` unless both sides are numbers or decimal strings."
  @spec compare(term(), term()) :: :lt | :eq | :gt | nil
  def compare(a, b) do
    case {Number.to_decimal(a), Number.to_decimal(b)} do
      {{:ok, x}, {:ok, y}} -> Decimal.compare(x, y)
      _ -> nil
    end
  end
end

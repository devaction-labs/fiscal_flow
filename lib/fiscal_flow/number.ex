defmodule FiscalFlow.Number do
  @moduledoc false
  # Number coercion. Floats are only ever converted to Decimal, never computed with.

  @numeric ~r/\A-?\d+(\.\d+)?\z/

  @spec number?(term()) :: boolean()
  def number?(value), do: is_integer(value) or is_float(value) or match?(%Decimal{}, value)

  @doc "Decimal from a number or a decimal string. Anything else is `:error`."
  @spec to_decimal(term()) :: {:ok, Decimal.t()} | :error
  def to_decimal(%Decimal{coef: coef} = d) when is_integer(coef), do: {:ok, d}
  def to_decimal(value) when is_integer(value), do: {:ok, Decimal.new(value)}

  def to_decimal(value) when is_float(value) do
    if abs(value) < 1.0e300, do: {:ok, Decimal.from_float(value)}, else: :error
  end

  def to_decimal(value) when is_binary(value) do
    if byte_size(value) <= 64 and Regex.match?(@numeric, value),
      do: {:ok, Decimal.new(value)},
      else: :error
  end

  def to_decimal(_), do: :error

  @doc "Renders a Decimal the way `number_output` asks for."
  @spec output(Decimal.t(), :float | :string | :decimal) :: number() | String.t() | Decimal.t()
  def output(decimal, :decimal), do: decimal
  def output(decimal, :string), do: Decimal.to_string(decimal, :normal)

  def output(decimal, _float) do
    if integral?(decimal), do: Decimal.to_integer(decimal), else: Decimal.to_float(decimal)
  end

  @spec integral?(Decimal.t()) :: boolean()
  def integral?(decimal), do: Decimal.equal?(decimal, Decimal.round(decimal, 0, :down))

  @doc "Text form of a scalar, used by `concat` and `{{path}}` interpolation."
  @spec to_text(term()) :: {:ok, String.t()} | :error
  def to_text(value) when is_binary(value), do: {:ok, value}
  def to_text(nil), do: {:ok, ""}
  def to_text(value) when is_boolean(value), do: {:ok, Atom.to_string(value)}
  def to_text(value) when is_integer(value), do: {:ok, Integer.to_string(value)}

  def to_text(value) do
    case {number?(value), to_decimal(value)} do
      {true, {:ok, decimal}} -> {:ok, Decimal.to_string(decimal, :normal)}
      _ -> :error
    end
  end
end

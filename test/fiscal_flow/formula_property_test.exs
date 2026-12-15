defmodule FiscalFlow.FormulaPropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias FiscalFlow.Formula

  @scope %{payload: %{}, context: %{}, item_index: nil}

  # The formulas run with a fixed context (28 digits, half-up); the reference uses the same.
  @context %Decimal.Context{precision: 28, rounding: :half_up}

  defp reference(fun), do: Decimal.Context.with(@context, fun)

  # Decimal literals with up to 4 fraction digits, magnitude below 10^6.
  defp decimal_text do
    gen all(
          int <- integer(0..999_999),
          frac <- one_of([constant(nil), integer(0..9999)]),
          width <- integer(1..4)
        ) do
      case frac do
        nil -> Integer.to_string(int)
        f -> "#{int}." <> String.pad_leading(Integer.to_string(f), width, "0")
      end
    end
  end

  defp expr(depth) when depth <= 0, do: map(decimal_text(), &{&1, Decimal.new(&1)})

  defp expr(depth) do
    gen all(
          kind <- member_of([:leaf, :add, :sub, :mul, :neg, :paren]),
          a <- expr(depth - 1),
          b <- expr(depth - 1),
          leaf <- expr(0)
        ) do
      {sa, da} = a
      {sb, db} = b

      case kind do
        :leaf -> leaf
        :add -> {"#{sa} + #{sb}", reference(fn -> Decimal.add(da, db) end)}
        :sub -> {"#{sa} - (#{sb})", reference(fn -> Decimal.sub(da, db) end)}
        :mul -> {"(#{sa}) * (#{sb})", reference(fn -> Decimal.mult(da, db) end)}
        :neg -> {"-(#{sa})", Decimal.negate(da)}
        :paren -> {"(#{sa})", da}
      end
    end
  end

  property "decimal arithmetic matches Decimal applied directly" do
    check all({source, expected} <- expr(3), max_runs: 300) do
      assert {:ok, ast} = Formula.parse(source)
      assert {:ok, result} = Formula.eval(ast, @scope)
      assert Decimal.equal?(result, expected), "#{source}: #{result} != #{expected}"
    end
  end

  property "division matches Decimal.div for non-zero divisors" do
    check all(
            a <- decimal_text(),
            b <- decimal_text(),
            not Decimal.eq?(Decimal.new(b), 0),
            max_runs: 200
          ) do
      {:ok, ast} = Formula.parse("#{a} / #{b}")
      {:ok, result} = Formula.eval(ast, @scope)

      assert Decimal.equal?(
               result,
               reference(fn -> Decimal.div(Decimal.new(a), Decimal.new(b)) end)
             )
    end
  end

  property "round(x, n) matches Decimal.round half-up" do
    check all(a <- decimal_text(), n <- integer(0..6), max_runs: 200) do
      {:ok, ast} = Formula.parse("round(#{a}, #{n})")
      {:ok, result} = Formula.eval(ast, @scope)
      assert Decimal.equal?(result, Decimal.round(Decimal.new(a), n, :half_up))
    end
  end

  property "the parser never raises, whatever the input" do
    check all(input <- one_of([string(:printable), binary(), formula_soup()]), max_runs: 1000) do
      assert match?({:ok, _}, Formula.parse(input)) or
               match?({:error, %FiscalFlow.Error{}}, Formula.parse(input))
    end
  end

  property "evaluating whatever parses never raises" do
    check all(input <- formula_soup(), max_runs: 1000) do
      case Formula.parse(input) do
        {:ok, ast} ->
          assert match?({:ok, _}, Formula.eval(ast, @scope)) or
                   match?({:error, %FiscalFlow.Error{}}, Formula.eval(ast, @scope))

        {:error, _} ->
          :ok
      end
    end
  end

  # Strings made of formula tokens, so a good share of them gets past the tokenizer.
  defp formula_soup do
    token =
      one_of([
        member_of(
          ~w[+ - * / ( ) , == != > >= < <= and or not if round min max abs concat upper lower coalesce]
        ),
        member_of(["1", "0", "2.5", "10", "item.x", "document.y", ~s("t"), "0.0", " "])
      ])

    map(list_of(token, max_length: 14), &Enum.join(&1, " "))
  end
end

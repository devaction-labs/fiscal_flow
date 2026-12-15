defmodule FiscalFlow.FormulaTest do
  use ExUnit.Case, async: true

  alias FiscalFlow.Formula

  @scope %{
    payload: %{
      "items" => [
        %{
          "unit_price" => "10.50",
          "quantity" => 3,
          "name" => "Chapéu",
          "ncm" => "65651000",
          "disc" => nil
        }
      ],
      "total" => 99.9,
      "uf" => "SC",
      "zero" => 0,
      "blank" => ""
    },
    context: %{"company" => %{"state" => "SP"}},
    item_index: 0
  }

  defp run(source) do
    with {:ok, ast} <- Formula.parse(source), do: Formula.eval(ast, @scope)
  end

  defp value(source) do
    {:ok, result} = run(source)
    if is_struct(result, Decimal), do: Decimal.to_string(result, :normal), else: result
  end

  defp error_code(source) do
    {:error, error} = run(source)
    error.code
  end

  describe "arithmetic" do
    test "precedence, parentheses and unary minus" do
      assert value("1 + 2 * 3") == "7"
      assert value("(1 + 2) * 3") == "9"
      assert value("10 - 4 - 3") == "3"
      assert value("100 / 10 / 5") == "2"
      assert value("-2 * 3") == "-6"
      assert value("- (1 + 2)") == "-3"
      assert value("2 - -2") == "4"
    end

    test "decimals are exact" do
      assert value("0.1 + 0.2") == "0.3"
      assert value("1.10 * 3") == "3.30"
      assert value("1 / 4") == "0.25"
    end

    test "reads paths, numeric strings and floats as decimals" do
      assert value("item.unit_price * item.quantity") == "31.50"
      assert value("document.total + 0.1") == "100.0"
      assert value("round(item.unit_price * item.quantity * 0.12, 2)") == "3.78"
    end
  end

  describe "functions" do
    test "round is half-up" do
      assert value("round(2.5, 0)") == "3"
      assert value("round(0.125, 2)") == "0.13"
      assert value("round(-2.5, 0)") == "-3"
      assert value("round(1.005, 2)") == "1.01"
    end

    test "min max abs" do
      assert value("min(3, 1, 2)") == "1"
      assert value("max(3, 1.5)") == "3"
      assert value("abs(-4.2)") == "4.2"
    end

    test "text functions" do
      assert value(~s|concat("NCM ", item.ncm, "-", 1)|) == "NCM 65651000-1"
      assert value("upper(item.name)") == "CHAPÉU"
      assert value("lower(\"ABC\")") == "abc"
      assert value(~S["say \"hi\" \\"]) == ~s(say "hi" \\)
    end

    test "coalesce skips missing, null and empty values" do
      assert value("coalesce(item.nope, 5)") == "5"
      assert value("coalesce(item.disc, document.blank, \"x\")") == "x"
      assert value("coalesce(item.quantity, 9)") == "3"
      assert error_code("coalesce(item.nope, document.nope2)") == :path_not_found
    end

    test "if with comparisons and boolean operators" do
      assert value(~s|if(document.uf == "SC", 1, 2)|) == "1"
      assert value(~s|if(document.uf != "SC", 1, 2)|) == "2"
      assert value("if(item.quantity >= 3 and item.quantity < 10, 1, 0)") == "1"
      assert value("if(item.quantity > 3 or not item.quantity > 1, 1, 0)") == "0"

      assert value("if((item.quantity > 1 or item.quantity < 0) and document.total > 1, 1, 0)") ==
               "1"

      assert value(~s[if(item.unit_price == 10.5, "eq", "ne")]) == "eq"
      assert value("if(item.quantity <= 2, 1 / 0, 7)") == "7"
    end

    test "company paths" do
      assert value("company.state") == "SP"
    end
  end

  describe "parse errors" do
    test "syntax" do
      for bad <- [
            "",
            "1 +",
            "(1",
            "1 2",
            "*3",
            "round(1,",
            "\"abc",
            "a..b",
            "1 = 1",
            "#",
            "a.",
            "round(1 2)"
          ] do
        assert {:error, %{code: :formula_syntax}} = Formula.parse(bad), bad
      end
    end

    test "unknown function and arity" do
      assert {:error, %{code: :formula_unknown_function}} = Formula.parse("sqrt(4)")
      assert {:error, %{code: :formula_arity}} = Formula.parse("round(1)")
      assert {:error, %{code: :formula_arity}} = Formula.parse("coalesce(1)")
      assert {:error, %{code: :formula_arity}} = Formula.parse("abs(1, 2)")
      assert {:error, %{code: :formula_arity}} = Formula.parse("min()")
    end

    test "types" do
      for bad <- [
            "1 == 1",
            "\"a\" + 1",
            "if(1, 2, 3)",
            "1 and 2",
            "-\"a\"",
            "1 < 2 < 3",
            "if(1 < 2, 1 > 0, 3)"
          ] do
        assert {:error, %{code: :formula_type}} = Formula.parse(bad), bad
      end
    end

    test "size and nesting limits" do
      assert {:error, %{code: :formula_too_complex}} =
               Formula.parse(String.duplicate("1+", 1500) <> "1")

      deep = String.duplicate("(", 200) <> "1" <> String.duplicate(")", 200)
      assert {:error, %{code: :formula_too_complex}} = Formula.parse(deep)
    end

    test "non-binaries" do
      assert {:error, %{code: :formula_syntax}} = Formula.parse(nil)
    end

    test "messages are in Portuguese and every error has a code" do
      {:error, error} = Formula.parse("1 +")
      assert error.message =~ "fórmula"
    end
  end

  describe "runtime errors" do
    test "division by zero" do
      assert error_code("1 / 0") == :division_by_zero
      assert error_code("1 / document.zero") == :division_by_zero
    end

    test "missing path outside coalesce" do
      {:error, error} = run("item.nope + 1")
      assert error.code == :path_not_found
      assert error.path == "item.nope"
    end

    test "wrong types at run time" do
      assert error_code("item.name + 1") == :formula_type
      assert error_code("document.items * 2") == :formula_type
      assert error_code("if(item.name > 1, 1, 2)") == :formula_type
      assert error_code("round(1, 25)") == :formula_argument
      assert error_code("round(1, 1.5)") == :formula_argument
    end
  end

  test "paths/1 lists every path once" do
    {:ok, ast} = Formula.parse("item.a + item.a * document.b + coalesce(company.c, 1)")
    assert Formula.paths(ast) == [["item", "a"], ["document", "b"], ["company", "c"]]
  end
end

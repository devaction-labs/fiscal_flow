defmodule FiscalFlow.ConditionTest do
  use ExUnit.Case, async: true

  alias FiscalFlow.Condition

  @payload %{
    "uf" => "SC",
    "price" => "12.5",
    "qty" => 3,
    "empty" => "",
    "list" => [],
    "ncm" => 65_651_000,
    "items" => [%{"ncm" => "65651000"}, %{"ncm" => "12345678"}],
    "flag" => true
  }
  @scope %{payload: @payload, context: %{"company" => %{"state" => "SP"}}, item_index: nil}
  @ctx %{scope: :document, readonly: ["company"]}

  defp leaf(path, op, value \\ nil, extra \\ %{}) do
    base = %{"path" => path, "op" => op}
    base = if value == nil, do: base, else: Map.put(base, "value", value)
    Map.merge(base, extra)
  end

  defp eval(leaf), do: Condition.evaluate(%{"all" => [leaf]}, @scope)

  test "present and absent treat nil, empty text, list and map as empty" do
    assert eval(leaf("uf", "present"))
    refute eval(leaf("empty", "present"))
    refute eval(leaf("list", "present"))
    refute eval(leaf("nope", "present"))
    assert eval(leaf("empty", "absent"))
    assert eval(leaf("nope", "absent"))
    refute eval(leaf("uf", "absent"))
  end

  test "eq compares texts exactly and numbers as decimals" do
    assert eval(leaf("uf", "eq", "SC"))
    refute eval(leaf("uf", "eq", "sc"))
    assert eval(leaf("price", "eq", 12.50))
    assert eval(leaf("price", "eq", 12.5))
    refute eval(leaf("price", "eq", "12.50"))
    assert eval(leaf("qty", "eq", "3.0"))
    assert eval(leaf("qty", "eq", 3))
    refute eval(leaf("nope", "eq", "x"))
    assert eval(leaf("flag", "eq", true))
  end

  test "neq is the negation, true for a missing path" do
    assert eval(leaf("uf", "neq", "SP"))
    refute eval(leaf("uf", "neq", "SC"))
    assert eval(leaf("nope", "neq", "SC"))
  end

  test "in and not_in" do
    assert eval(leaf("uf", "in", ["SP", "SC"]))
    refute eval(leaf("uf", "in", ["SP"]))
    assert eval(leaf("uf", "not_in", ["SP"]))
    assert eval(leaf("qty", "in", ["3", 4]))
    assert eval(leaf("nope", "not_in", ["SP"]))
  end

  test "starts_with on text and integers" do
    assert eval(leaf("items.0.ncm", "starts_with", "6565"))
    assert eval(leaf("ncm", "starts_with", "6565"))
    refute eval(leaf("items.1.ncm", "starts_with", "6565"))
    refute eval(leaf("nope", "starts_with", "6"))
  end

  test "numeric comparisons use Decimal and are false for non-numbers" do
    assert eval(leaf("price", "gt", 12.49))
    assert eval(leaf("price", "gte", "12.5"))
    assert eval(leaf("price", "lte", 12.5))
    assert eval(leaf("price", "lt", 13))
    refute eval(leaf("price", "lt", 12.5))
    refute eval(leaf("uf", "gt", 1))
    refute eval(leaf("nope", "lt", 1))
  end

  test "all/any nest" do
    group = %{
      "all" => [
        leaf("uf", "eq", "SC"),
        %{"any" => [leaf("qty", "gt", 10), leaf("price", "lt", 20)]}
      ]
    }

    assert Condition.evaluate(group, @scope)
    refute Condition.evaluate(%{"all" => [group, leaf("uf", "eq", "SP")]}, @scope)
  end

  test "wildcard paths honour match, default any" do
    assert eval(leaf("items[].ncm", "starts_with", "6565"))
    assert eval(leaf("items[].ncm", "starts_with", "6565", %{"match" => "any"}))
    refute eval(leaf("items[].ncm", "starts_with", "6565", %{"match" => "all"}))

    assert eval(
             leaf("items[].ncm", "starts_with", "", %{"match" => "all"})
             |> Map.put("op", "present")
           )
  end

  test "wildcard over an empty list or a non-list is false for both matches" do
    refute eval(leaf("list[].x", "present", nil, %{"match" => "any"}))
    refute eval(leaf("list[].x", "present", nil, %{"match" => "all"}))
    refute eval(leaf("uf[].x", "present", nil, %{"match" => "all"}))
  end

  test "company reads the context" do
    assert eval(leaf("company.state", "eq", "SP"))
  end

  describe "validate/4" do
    defp validate(group), do: Condition.validate(group, @ctx, "n1", "when") |> Enum.map(& &1.code)

    test "accepts good groups" do
      assert validate(%{
               "all" => [leaf("uf", "eq", "SC"), %{"any" => [leaf("price", "gt", "1.5")]}]
             }) == []
    end

    test "reports every problem" do
      group = %{
        "all" => [
          leaf("uf", "wat", 1),
          leaf("uf", "eq", [1]),
          leaf("uf", "gt", "abc"),
          leaf("uf", "in", "x"),
          leaf("uf", "starts_with", 3),
          leaf("a..b", "present"),
          leaf("uf", "present", nil, %{"match" => "most"}),
          %{"any" => []},
          "nope"
        ]
      }

      assert validate(group) == [
               :unknown_operator,
               :invalid_condition_value,
               :invalid_condition_value,
               :invalid_condition_value,
               :invalid_condition_value,
               :invalid_path,
               :invalid_match,
               :empty_condition_group,
               :invalid_condition
             ]
    end

    test "company is read only but readable; wildcard allowed" do
      assert validate(%{
               "all" => [leaf("company.state", "eq", "SP"), leaf("items[].ncm", "present")]
             }) == []
    end

    test "item. outside an item scope is an error" do
      assert validate(%{"all" => [leaf("item.ncm", "present")]}) == [:path_scope]
    end
  end
end

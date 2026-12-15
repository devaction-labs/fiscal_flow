defmodule FiscalFlow.PathTest do
  use ExUnit.Case, async: true

  alias FiscalFlow.Path

  @scope %{
    payload: %{
      "a" => %{"b" => "x", "n" => nil},
      "items" => [%{"ncm" => "6565", "t" => %{"v" => 1}}, %{"ncm" => "1000"}, %{}]
    },
    context: %{"company" => %{"state" => "SP"}},
    item_index: nil
  }

  describe "parse/1" do
    test "dotted, indexed and wildcard paths" do
      assert Path.parse("a.b") == {:ok, ["a", "b"]}
      assert Path.parse("items.0.ncm") == {:ok, ["items", "0", "ncm"]}
      assert Path.parse("items[].ncm") == {:ok, ["items", :each, "ncm"]}
    end

    test "rejects malformed paths" do
      for bad <- ["", "a..b", ".a", "a.", "a b", "a[0]", nil, 12, String.duplicate("a", 300)] do
        assert Path.parse(bad) == :error, inspect(bad)
      end
    end

    test "round trips" do
      {:ok, segments} = Path.parse("items[].ncm")
      assert Path.to_string(segments) == "items[].ncm"
    end
  end

  describe "read/2" do
    test "maps, list indexes and missing keys" do
      assert Path.read(["a", "b"], @scope) == [{:ok, "x"}]
      assert Path.read(["items", "1", "ncm"], @scope) == [{:ok, "1000"}]
      assert Path.read(["items", "9", "ncm"], @scope) == [:missing]
      assert Path.read(["a", "zz"], @scope) == [:missing]
      assert Path.read(["a", "b", "c"], @scope) == [:missing]
      assert Path.read(["a", "n"], @scope) == [{:ok, nil}]
    end

    test "wildcard fans out" do
      assert Path.read(["items", :each, "ncm"], @scope) == [
               {:ok, "6565"},
               {:ok, "1000"},
               :missing
             ]

      assert Path.read(["a", :each, "x"], @scope) == []
    end

    test "company root reads the context" do
      assert Path.read(["company", "state"], @scope) == [{:ok, "SP"}]
    end

    test "item. and document. inside an item scope" do
      scope = %{@scope | item_index: 1}
      assert Path.read(["item", "ncm"], scope) == [{:ok, "1000"}]
      assert Path.read(["document", "a", "b"], scope) == [{:ok, "x"}]
      assert Path.concrete(["item", "icms"], scope) == {:payload, ["items", "1", "icms"]}
    end
  end

  describe "classify/3" do
    test "scopes" do
      assert Path.classify(["a"], :document, ["company"]) == {:ok, :payload}
      assert Path.classify(["company", "cnpj"], :document, ["company"]) == {:ok, :readonly}
      assert Path.classify(["item", "x"], :item, ["company"]) == {:ok, :item}
      assert Path.classify(["document", "x"], :item, ["company"]) == {:ok, :document}
      assert Path.classify(["item", "x"], :document, ["company"]) == {:error, :path_scope}
      assert Path.classify(["x"], :item, ["company"]) == {:error, :ambiguous_path}
      assert Path.classify(["item"], :item, ["company"]) == {:error, :invalid_path}
      assert Path.classify(["company"], :document, ["company"]) == {:error, :invalid_path}
    end
  end

  describe "put/3" do
    test "creates intermediate maps" do
      assert Path.put(%{}, ["a", "b", "c"], 1) == {:ok, %{"a" => %{"b" => %{"c" => 1}}}}
      assert Path.put(%{"a" => nil}, ["a", "b"], 1) == {:ok, %{"a" => %{"b" => 1}}}
    end

    test "writes into an existing list slot" do
      assert Path.put(%{"l" => [%{}, %{}]}, ["l", "1", "k"], 1) ==
               {:ok, %{"l" => [%{}, %{"k" => 1}]}}
    end

    test "never creates list slots" do
      assert Path.put(%{"l" => []}, ["l", "0", "k"], 1) == {:error, :list_index_out_of_range}
      assert Path.put(%{}, ["l", "0"], 1) == {:error, :list_index_out_of_range}
      assert Path.put(%{"l" => []}, ["l", "x"], 1) == {:error, :path_type_conflict}
    end

    test "refuses to cross a scalar" do
      assert Path.put(%{"a" => "s"}, ["a", "b"], 1) == {:error, :path_type_conflict}
    end
  end

  describe "delete/2" do
    test "removes keys and reports whether anything was removed" do
      assert Path.delete(%{"a" => %{"b" => 1, "c" => 2}}, ["a", "b"]) ==
               {:ok, %{"a" => %{"c" => 2}}, true}

      assert Path.delete(%{"a" => 1}, ["z"]) == {:ok, %{"a" => 1}, false}
      assert Path.delete(%{"a" => 1}, ["a", "b", "c"]) == {:ok, %{"a" => 1}, false}
    end

    test "goes through list slots but never removes one" do
      assert Path.delete(%{"l" => [%{"k" => 1}]}, ["l", "0", "k"]) == {:ok, %{"l" => [%{}]}, true}
      assert Path.delete(%{"l" => [1]}, ["l", "0"]) == {:error, :unset_list_index}
    end
  end
end

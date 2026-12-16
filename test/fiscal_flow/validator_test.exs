defmodule FiscalFlow.ValidatorTest do
  use ExUnit.Case, async: true

  import FiscalFlow.FlowHelpers

  @catalog %{
    "icms" => %{
      "20" => %{
        "fields" => %{
          "orig" => %{"required" => true, "type" => "integer", "values" => [0, 1]},
          "modBC" => %{"required" => true, "type" => "integer", "values" => [0, 1, 2, 3]},
          "pICMS" => %{"type" => "decimal"}
        }
      }
    }
  }

  defp errors(definition, opts \\ []) do
    case FiscalFlow.validate(definition, opts) do
      :ok -> []
      {:error, errors} -> errors
    end
  end

  test "a minimal valid definition" do
    assert FiscalFlow.validate(flow([finish()])) == :ok
  end

  describe "definition shape" do
    test "not a map, no steps, wrong version, no trigger" do
      assert codes(FiscalFlow.validate("x", [])) == [:invalid_definition]

      assert codes(FiscalFlow.validate(%{"schema_version" => 2, "trigger" => %{}}, []))
             |> Enum.sort() ==
               [:invalid_steps, :trigger_conditions_required, :unsupported_schema_version]
               |> Enum.sort()

      assert :trigger_required in codes(
               FiscalFlow.validate(%{"schema_version" => 1, "steps" => [finish()]}, [])
             )
    end

    test "trigger needs at least one condition and a text event" do
      empty = flow([finish()], %{"trigger" => %{"conditions" => %{"all" => []}}})
      assert codes(FiscalFlow.validate(empty)) == [:empty_condition_group]

      bad_event =
        flow([finish()], %{
          "trigger" => %{
            "event" => 1,
            "conditions" => %{"all" => [%{"path" => "a", "op" => "present"}]}
          }
        })

      assert codes(FiscalFlow.validate(bad_event)) == [:invalid_trigger_event]
    end

    test "a sub-flow needs no trigger" do
      assert FiscalFlow.validate(subflow([finish()]), kind: :subflow) == :ok
    end
  end

  describe "branches" do
    test "every branch must end in finish or fail" do
      def = flow([set("a", "x", text("1"))])
      assert [%{code: :branch_not_terminated, node_id: "a"}] = errors(def)
    end

    test "nothing after finish, fail or a condition" do
      def = flow([finish("f1"), set("late", "x", text("1")), finish("f2")])

      assert [
               %{code: :unreachable_node, node_id: "late"},
               %{code: :unreachable_node, node_id: "f2"}
             ] = errors(def)

      cond_node = %{
        "id" => "c",
        "type" => "condition",
        "when" => %{"all" => [%{"path" => "a", "op" => "present"}]},
        "then" => [finish("t")],
        "else" => [finish("e")]
      }

      assert [%{code: :unreachable_node, node_id: "after"}] =
               errors(flow([cond_node, finish("after")]))
    end

    test "empty or missing branches" do
      cond_node = %{
        "id" => "c",
        "type" => "condition",
        "when" => %{"all" => [%{"path" => "a", "op" => "present"}]},
        "then" => []
      }

      assert codes(FiscalFlow.validate(flow([cond_node]))) == [
               :branch_not_terminated,
               :branch_not_terminated
             ]

      assert codes(FiscalFlow.validate(flow([]))) == [:branch_not_terminated]
    end
  end

  describe "nodes" do
    test "duplicate ids, including across branches" do
      cond_node = %{
        "id" => "dup",
        "type" => "condition",
        "when" => %{"all" => [%{"path" => "a", "op" => "present"}]},
        "then" => [finish("x")],
        "else" => [finish("x")]
      }

      assert [%{code: :duplicate_node_id, node_id: "x"}] = errors(flow([cond_node]))
    end

    test "unknown type, missing id, non-map step" do
      assert [%{code: :unknown_node_type, node_id: "n"}] =
               errors(flow([%{"id" => "n", "type" => "jump"}, finish()]))

      assert :invalid_node_id in codes(FiscalFlow.validate(flow([%{"type" => "finish"}])))
      assert :invalid_node in codes(FiscalFlow.validate(flow(["x"])))
    end

    test "set and unset: bad paths, read-only roots, wildcards, bad values" do
      def =
        flow([
          set("s1", "company.cnpj", text("1")),
          set("s2", "items[].x", text("1")),
          set("s3", "x", %{"text" => 1}),
          set("s4", "x", %{"text" => "a", "number" => 1}),
          set("s5", "x", %{"number" => "abc"}),
          set("s6", "x", %{"formula" => "1 +"}),
          set("s7", "x", %{"formula" => "item.a + 1"}),
          set("s8", "x", %{"nope" => 1}),
          %{"id" => "u1", "type" => "unset", "path" => "company.x"},
          finish()
        ])

      assert [
               {:readonly_path, "s1"},
               {:wildcard_not_allowed, "s2"},
               {:invalid_value, "s3"},
               {:invalid_value, "s4"},
               {:invalid_value, "s5"},
               {:formula_syntax, "s6"},
               {:path_scope, "s7"},
               {:invalid_value, "s8"},
               {:readonly_path, "u1"}
             ] == Enum.map(errors(def), &{&1.code, &1.node_id})
    end

    test "custom context roots are read-only too" do
      def = flow([set("s", "tenant.name", text("x")), finish()])
      assert codes(FiscalFlow.validate(def, context: %{"tenant" => %{}})) == [:readonly_path]
    end

    test "webhook" do
      good = %{
        "id" => "w",
        "type" => "webhook",
        "webhook_id" => "wh_1",
        "body" => %{"uf" => %{"path" => "a"}}
      }

      assert FiscalFlow.validate(flow([good, finish()])) == :ok

      bad = %{
        "id" => "w",
        "type" => "webhook",
        "webhook_id" => "",
        "body" => %{"uf" => %{"path" => "a..b"}}
      }

      assert codes(FiscalFlow.validate(flow([bad, finish()]))) == [
               :invalid_webhook_id,
               :invalid_path
             ]

      assert codes(
               FiscalFlow.validate(
                 flow([%{"id" => "w", "type" => "webhook", "webhook_id" => 3}, finish()])
               )
             ) ==
               [:invalid_webhook_body]
    end

    test "email" do
      good = %{
        "id" => "m",
        "type" => "email",
        "to" => ["a@b.co"],
        "subject" => "Nota {{id}}",
        "body" => "{{ recipient.name }}"
      }

      assert FiscalFlow.validate(flow([good, finish()])) == :ok

      bad = %{
        "id" => "m",
        "type" => "email",
        "to" => ["nope"],
        "subject" => "{{a..b}}",
        "body" => "oops {{x"
      }

      assert codes(FiscalFlow.validate(flow([bad, finish()]))) == [
               :invalid_email_address,
               :invalid_path,
               :invalid_template
             ]

      assert codes(FiscalFlow.validate(flow([%{bad | "to" => []}, finish()]))) |> hd() ==
               :invalid_email_address
    end

    test "fail needs a message" do
      assert codes(FiscalFlow.validate(flow([%{"id" => "f", "type" => "fail"}]))) == [
               :invalid_fail_message
             ]
    end
  end

  describe "sub-flows" do
    defp call(id, type, key), do: %{"id" => id, "type" => type, "flow" => key}

    test "unknown key" do
      assert [%{code: :subflow_not_found, node_id: "r"}] =
               errors(flow([call("r", "run_flow", "missing"), finish()]))
    end

    test "direct and indirect recursion" do
      subflows = %{
        "a" => subflow([call("a1", "run_flow", "b"), finish("a2")]),
        "b" => subflow([call("b1", "run_flow", "a"), finish("b2")])
      }

      assert [%{code: :recursive_subflow, node_id: "b1", flow: "b", message: message}] =
               errors(flow([call("r", "run_flow", "a"), finish()]), subflows: subflows)

      assert message =~ "a -> b -> a"

      self_call = %{"x" => subflow([call("x1", "run_flow", "x"), finish("x2")])}

      assert :recursive_subflow in codes(
               FiscalFlow.validate(flow([call("r", "run_flow", "x"), finish()]),
                 subflows: self_call
               )
             )
    end

    test "max depth" do
      subflows =
        for n <- 1..7, into: %{} do
          next = if n < 7, do: [call("c#{n}", "run_flow", "f#{n + 1}")], else: []
          {"f#{n}", subflow(next ++ [finish("e#{n}")])}
        end

      def = flow([call("r", "run_flow", "f1"), finish()])
      assert [%{code: :max_depth_exceeded, node_id: "c5"}] = errors(def, subflows: subflows)
      assert FiscalFlow.validate(def, subflows: subflows, limits: [max_depth: 8]) == :ok
    end

    test "errors inside a sub-flow carry its key" do
      subflows = %{"s" => subflow([set("bad", "company.x", text("1")), finish("e")])}

      assert [%{code: :readonly_path, node_id: "bad", flow: "s"}] =
               errors(flow([call("r", "run_flow", "s"), finish()]), subflows: subflows)
    end

    test "scope follows the caller: item. only under for_each_item" do
      subflows = %{"s" => subflow([set("x", "item.flag", %{"path" => "item.ncm"}), finish("e")])}

      assert FiscalFlow.validate(flow([call("r", "for_each_item", "s"), finish()]),
               subflows: subflows
             ) == :ok

      assert [%{code: :path_scope}, %{code: :path_scope}] =
               errors(flow([call("r", "run_flow", "s"), finish()]), subflows: subflows)
    end

    test "unprefixed paths are ambiguous inside an item sub-flow" do
      subflows = %{"s" => subflow([set("x", "flag", text("1")), finish("e")])}

      assert [%{code: :ambiguous_path}] =
               errors(flow([call("r", "for_each_item", "s"), finish()]), subflows: subflows)
    end

    test "no sub-flow calls inside an item sub-flow" do
      subflows = %{
        "s" => subflow([call("n", "run_flow", "t"), finish("e")]),
        "t" => subflow([finish("t1")])
      }

      assert [%{code: :nested_flow_in_item, node_id: "n"}] =
               errors(flow([call("r", "for_each_item", "s"), finish()]), subflows: subflows)
    end

    test "a sub-flow can be validated on its own" do
      def = subflow([set("x", "flag", text("1")), finish("e")])
      assert codes(FiscalFlow.validate(def, kind: :subflow, scope: :item)) == [:ambiguous_path]
      assert FiscalFlow.validate(def, kind: :subflow) == :ok
    end
  end

  describe "set_tax" do
    defp tax(fields, extra \\ %{}) do
      Map.merge(
        %{"id" => "t", "type" => "set_tax", "tax" => "icms", "cst" => "20", "fields" => fields},
        extra
      )
    end

    defp tax_subflows(node), do: %{"s" => subflow([node, finish("e")])}
    defp each, do: flow([call("r", "for_each_item", "s"), finish()])

    test "valid node" do
      node =
        tax(%{
          "orig" => %{"number" => 0},
          "modBC" => %{"number" => 3},
          "pICMS" => %{"formula" => "item.rate"}
        })

      assert FiscalFlow.validate(each(), subflows: tax_subflows(node), tax_catalog: @catalog) ==
               :ok
    end

    test "without a catalog" do
      node = tax(%{"orig" => %{"number" => 0}})

      assert [%{code: :tax_catalog_missing, node_id: "t", flow: "s"}] =
               errors(each(), subflows: tax_subflows(node))
    end

    test "fields outside the catalog, missing required ones and bad literals, all reported" do
      node =
        tax(%{
          "modBC" => %{"number" => 9},
          "vBC" => %{"number" => 1},
          "orig" => %{"number" => "1.5"}
        })

      assert [:tax_field_invalid_value, :tax_field_invalid_value, :tax_field_not_allowed] ==
               each()
               |> FiscalFlow.validate(subflows: tax_subflows(node), tax_catalog: @catalog)
               |> codes()
               |> Enum.sort()

      missing = tax(%{"pICMS" => %{"number" => 12}})

      assert [:tax_field_required, :tax_field_required] ==
               codes(
                 FiscalFlow.validate(each(),
                   subflows: tax_subflows(missing),
                   tax_catalog: @catalog
                 )
               )
    end

    test "fields that only go together: groups, optional members and nested groups" do
      catalog = %{
        "icms" => %{
          "20" => %{
            "fields" => %{
              "orig" => %{"required" => true, "type" => "integer"},
              "op_base" => %{"type" => "decimal", "group" => "operation"},
              "op_rate" => %{"type" => "decimal", "group" => "operation"},
              "op_note" => %{
                "type" => "decimal",
                "group" => "operation",
                "group_optional" => true
              },
              "fcp_base" => %{"type" => "decimal", "group" => "fcp", "requires" => "operation"},
              "fcp_rate" => %{"type" => "decimal", "group" => "fcp", "requires" => "operation"}
            }
          }
        }
      }

      check = fn fields ->
        each()
        |> FiscalFlow.validate(subflows: tax_subflows(tax(fields)), tax_catalog: catalog)
        |> case do
          :ok -> :ok
          {:error, errors} -> Enum.map(errors, &{&1.code, &1.node_id, &1.message})
        end
      end

      n = &%{"number" => &1}
      base = %{"orig" => n.(0)}

      assert check.(base) == :ok
      assert check.(Map.merge(base, %{"op_base" => n.(1), "op_rate" => n.(2)})) == :ok

      assert check.(
               Map.merge(base, %{"op_base" => n.(1), "op_rate" => n.(2), "op_note" => n.(3)})
             ) ==
               :ok

      assert [{:tax_group_incomplete, "t", message}] = check.(Map.put(base, "op_base", n.(1)))
      assert message =~ "operation" and message =~ "op_rate"
      refute message =~ "op_note"

      operation = %{"op_base" => n.(1), "op_rate" => n.(2)}
      fcp = %{"fcp_base" => n.(1), "fcp_rate" => n.(2)}
      assert check.(Map.merge(base, Map.merge(operation, fcp))) == :ok

      assert [{:tax_group_requires, "t", message}] = check.(Map.merge(base, fcp))
      assert message =~ "fcp" and message =~ "operation"

      assert [{:tax_group_incomplete, _, _}, {:tax_group_requires, _, _}] =
               check.(Map.put(base, "fcp_base", n.(1)))
    end

    test "unknown tax, code, and bad code keys" do
      opts = fn node ->
        codes(FiscalFlow.validate(each(), subflows: tax_subflows(node), tax_catalog: @catalog))
      end

      assert opts.(tax(%{}, %{"tax" => "ipi"})) == [:unknown_tax]
      assert :unknown_tax_code in opts.(tax(%{}, %{"cst" => "99"}))
      assert opts.(tax(%{}, %{"csosn" => "101"})) == [:invalid_tax_code]

      assert opts.(tax(%{}, %{"tax" => "pis", "csosn" => "101", "cst" => nil})) |> hd() ==
               :invalid_tax_code
    end

    test "only inside an item sub-flow" do
      node = tax(%{"orig" => %{"number" => 0}, "modBC" => %{"number" => 0}})
      def = flow([call("r", "run_flow", "s"), finish()])

      assert [%{code: :set_tax_outside_item}] =
               errors(def, subflows: tax_subflows(node), tax_catalog: @catalog)

      assert [%{code: :set_tax_outside_item}] =
               errors(flow([node, finish()]), tax_catalog: @catalog)
    end
  end

  describe "limits" do
    test "max_definition_nodes counts nested nodes" do
      def = flow([set("a", "x", text("1")), set("b", "x", text("1")), finish()])

      assert [%{code: :max_definition_nodes_exceeded}] =
               errors(def, limits: [max_definition_nodes: 2])

      assert FiscalFlow.validate(def, limits: [max_definition_nodes: 3]) == :ok
    end
  end

  test "reports every problem at once" do
    def =
      flow(
        [
          set("a", "company.x", text("1")),
          set("a", "y", %{"formula" => "round(1)"}),
          call("c", "run_flow", "ghost"),
          %{"id" => "z", "type" => "email", "to" => [], "subject" => "s", "body" => "b"}
        ],
        %{"trigger" => %{"conditions" => %{"all" => [%{"path" => "x", "op" => "bad"}]}}}
      )

    assert [
             :unknown_operator,
             :duplicate_node_id,
             :readonly_path,
             :formula_arity,
             :subflow_not_found,
             :invalid_email_address,
             :branch_not_terminated
           ] == codes(FiscalFlow.validate(def))
  end
end

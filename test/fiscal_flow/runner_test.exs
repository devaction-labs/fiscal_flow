defmodule FiscalFlow.RunnerTest do
  use ExUnit.Case, async: true

  import FiscalFlow.FlowHelpers

  alias FiscalFlow.{Error, Result}

  @payload %{
    "id" => "n1",
    "operation_nature" => "Venda",
    "recipient" => %{"name" => "Ana", "address" => %{"state" => "SC"}},
    "items" => [
      %{"ncm" => "65651000", "unit_price" => "10.50", "quantity" => 2},
      %{"ncm" => "11111111", "unit_price" => 3, "quantity" => 1}
    ]
  }

  defp run!(def, payload \\ @payload, opts \\ []) do
    {:ok, %Result{} = result} = FiscalFlow.run(def, payload, opts)
    result
  end

  defp call(id, type, key), do: %{"id" => id, "type" => type, "flow" => key}

  describe "trigger" do
    test "not matching skips with only the trigger in the trace" do
      def =
        flow([set("a", "x", text("1")), finish()], %{
          "trigger" => %{"conditions" => %{"all" => [%{"path" => "nope", "op" => "present"}]}}
        })

      result = run!(def)

      assert %Result{
               outcome: :skipped,
               payload: @payload,
               changes: [],
               side_effects: [],
               nodes_executed: 0
             } = result

      assert [%{node_id: "trigger", type: :trigger, result: false, flow: nil}] = result.trace
    end
  end

  describe "set / unset" do
    test "set records the concrete change and creates intermediate keys" do
      result =
        run!(
          flow([
            set("a", "extra.deep.key", text("v")),
            set("b", "recipient.name", text("Bia")),
            finish()
          ])
        )

      assert result.outcome == :changed
      assert get_in(result.payload, ["extra", "deep", "key"]) == "v"
      assert result.payload["recipient"]["name"] == "Bia"

      assert result.changes == [
               %{path: "extra.deep.key", before: nil, after: "v", node_id: "a", flow: nil},
               %{path: "recipient.name", before: "Ana", after: "Bia", node_id: "b", flow: nil}
             ]

      assert Enum.map(result.trace, & &1.result) == [true, "v", "Bia", nil]
    end

    test "writing the same value is not a change" do
      result = run!(flow([set("a", "operation_nature", text("Venda")), finish()]))
      assert %Result{outcome: :unchanged, changes: [], payload: @payload} = result
    end

    test "set can write into an existing list slot but never create one" do
      ok = run!(flow([set("a", "items.1.ncm", text("22")), finish()]))
      assert Enum.at(ok.payload["items"], 1)["ncm"] == "22"
      assert [%{path: "items.1.ncm", before: "11111111", after: "22"}] = ok.changes

      assert {:error, %Error{code: :list_index_out_of_range, node_id: "a"}} =
               FiscalFlow.run(flow([set("a", "items.5.ncm", text("22")), finish()]), @payload)
    end

    test "set through a scalar is an error" do
      assert {:error, %Error{code: :path_type_conflict, node_id: "a", path: "operation_nature.x"}} =
               FiscalFlow.run(
                 flow([set("a", "operation_nature.x", text("1")), finish()]),
                 @payload
               )
    end

    test "set from a missing path is an error" do
      assert {:error, %Error{code: :path_not_found, node_id: "a"}} =
               FiscalFlow.run(
                 flow([set("a", "x", %{"path" => "recipient.nope"}), finish()]),
                 @payload
               )
    end

    test "set copies path values untouched" do
      result = run!(flow([set("a", "copy", %{"path" => "recipient.address"}), finish()]))
      assert result.payload["copy"] == %{"state" => "SC"}
    end

    test "unset removes and reports; a missing path is a quiet no-op" do
      def =
        flow([
          %{"id" => "u", "type" => "unset", "path" => "recipient.name"},
          %{"id" => "u2", "type" => "unset", "path" => "nope.x"},
          finish()
        ])

      result = run!(def)

      assert result.changes == [
               %{path: "recipient.name", before: "Ana", after: nil, node_id: "u", flow: nil}
             ]

      refute Map.has_key?(result.payload["recipient"], "name")
      assert [true, true, false, nil] = Enum.map(result.trace, & &1.result)
    end

    test "unset of a list element is refused" do
      assert {:error, %Error{code: :unset_list_index}} =
               FiscalFlow.run(
                 flow([%{"id" => "u", "type" => "unset", "path" => "items.0"}, finish()]),
                 @payload
               )
    end

    test "company is readable from the context" do
      def = flow([set("a", "issuer_state", %{"path" => "company.state"}), finish()])
      result = run!(def, @payload, context: %{"company" => %{"state" => "SP"}})
      assert result.payload["issuer_state"] == "SP"
    end
  end

  describe "values and number_output" do
    defp number_flow(value), do: flow([set("a", "out", value), finish()])

    test "a literal number keeps the JSON type it has in the definition" do
      assert run!(number_flow(%{"number" => 3})).payload["out"] === 3
      assert run!(number_flow(%{"number" => 1.5})).payload["out"] === 1.5
      assert run!(number_flow(%{"number" => "300.00"})).payload["out"] === "300.00"

      assert run!(number_flow(%{"number" => "12.5"}), @payload, number_output: :decimal).payload[
               "out"
             ] === "12.5"

      assert run!(number_flow(%{"number" => 3}), @payload, number_output: :string).payload["out"] ===
               3
    end

    test "a literal number fills an integer field of the payload" do
      payload = Map.put(@payload, "identification", %{"operation_type" => 0})
      def = flow([set("a", "identification.operation_type", %{"number" => 1}), finish()])

      assert run!(def, payload).payload["identification"]["operation_type"] === 1
    end

    test "a literal number must be a number or a decimal string" do
      for bad <- ["abc", nil, true, [1], %{"x" => 1}, ""] do
        assert {:error, [%Error{code: :invalid_value, node_id: "a"}]} =
                 FiscalFlow.validate(number_flow(%{"number" => bad}), [])
      end
    end

    test "float output writes whole formula results as integers" do
      assert run!(number_flow(%{"formula" => "round(10.5 * 2, 2)"})).payload["out"] === 21

      assert run!(number_flow(%{"formula" => "round(item_price, 2)"}), %{
               "id" => "x",
               "item_price" => "1.005"
             }).payload["out"] === 1.01
    end

    test "string output keeps the scale" do
      assert run!(number_flow(%{"formula" => "round(12.5, 2)"}), @payload, number_output: :string).payload[
               "out"
             ] == "12.50"

      assert run!(number_flow(%{"formula" => "round(1 / 3, 2)"}), @payload,
               number_output: :string
             ).payload["out"] == "0.33"
    end

    test "decimal output writes Decimal structs" do
      out =
        run!(number_flow(%{"formula" => "1.5 + 1.5"}), @payload, number_output: :decimal).payload[
          "out"
        ]

      assert %Decimal{} = out
      assert Decimal.equal?(out, 3)
    end

    test "a formula can return text" do
      result =
        run!(number_flow(%{"formula" => ~s|concat(upper(recipient.address.state), "-", 1)|}))

      assert result.payload["out"] == "SC-1"
    end

    test "formula errors carry the node id" do
      assert {:error, %Error{code: :division_by_zero, node_id: "a"}} =
               FiscalFlow.run(number_flow(%{"formula" => "1 / 0"}), @payload)

      assert {:error, %Error{code: :path_not_found, node_id: "a", path: "nope"}} =
               FiscalFlow.run(number_flow(%{"formula" => "nope + 1"}), @payload)
    end

    test "an invalid option is a programming error" do
      assert_raise ArgumentError, fn ->
        FiscalFlow.run(flow([finish()]), @payload, number_output: :int)
      end
    end
  end

  describe "condition" do
    @cond_flow flow([
                 %{
                   "id" => "c",
                   "type" => "condition",
                   "when" => %{
                     "all" => [
                       %{"path" => "recipient.address.state", "op" => "eq", "value" => "SC"}
                     ]
                   },
                   "then" => [set("t", "branch", text("then")), finish("tf")],
                   "else" => [set("e", "branch", text("else")), finish("ef")]
                 }
               ])

    test "takes then or else and traces the result" do
      yes = run!(@cond_flow)
      assert yes.payload["branch"] == "then"

      assert [
               %{type: :trigger},
               %{node_id: "c", type: :condition, result: true},
               %{node_id: "t"},
               %{node_id: "tf"}
             ] = yes.trace

      other = put_in(@payload, ["recipient", "address", "state"], "SP")
      no = run!(@cond_flow, other)
      assert no.payload["branch"] == "else"
      assert [_, %{node_id: "c", result: false}, %{node_id: "e"}, %{node_id: "ef"}] = no.trace
    end
  end

  describe "run_flow" do
    test "runs a sub-flow over the whole document and continues after its finish" do
      subflows = %{"s" => subflow([set("s1", "from_sub", text("yes")), finish("s2")])}
      def = flow([call("r", "run_flow", "s"), set("after", "after", text("yes")), finish()])
      result = run!(def, @payload, subflows: subflows)

      assert result.payload["from_sub"] == "yes"
      assert result.payload["after"] == "yes"

      assert Enum.map(result.trace, &{&1.node_id, &1.flow}) == [
               {"trigger", nil},
               {"r", nil},
               {"s1", "s"},
               {"s2", "s"},
               {"after", nil},
               {"fin", nil}
             ]
    end

    test "fail inside a sub-flow rejects the whole run" do
      subflows = %{
        "s" =>
          subflow([
            set("s1", "x", text("1")),
            %{"id" => "boom", "type" => "fail", "message" => "Recusado"}
          ])
      }

      result = run!(flow([call("r", "run_flow", "s"), finish()]), @payload, subflows: subflows)

      assert %Result{
               outcome: :rejected,
               payload: @payload,
               changes: [],
               side_effects: [],
               rejection: %{node_id: "boom", message: "Recusado"}
             } = result
    end
  end

  describe "for_each_item" do
    @item_flow %{
      "s" =>
        subflow([
          %{
            "id" => "c",
            "type" => "condition",
            "when" => %{
              "all" => [%{"path" => "item.ncm", "op" => "starts_with", "value" => "6565"}]
            },
            "then" => [
              set("t", "item.total", %{"formula" => "round(item.unit_price * item.quantity, 2)"}),
              set("d", "item.state", %{"path" => "document.recipient.address.state"}),
              finish("tf")
            ],
            "else" => [finish("ef")]
          }
        ])
    }

    test "item. points at the current item, changes use concrete paths" do
      result =
        run!(flow([call("e", "for_each_item", "s"), finish()]), @payload, subflows: @item_flow)

      assert result.changes == [
               %{path: "items.0.total", before: nil, after: 21, node_id: "t", flow: "s"},
               %{path: "items.0.state", before: nil, after: "SC", node_id: "d", flow: "s"}
             ]

      assert Enum.at(result.payload["items"], 1) == Enum.at(@payload["items"], 1)

      assert Enum.filter(result.trace, &(&1.node_id == "c"))
             |> Enum.map(&{&1.item_index, &1.result}) == [{0, true}, {1, false}]

      assert Enum.find(result.trace, &(&1.node_id == "e")).result == 2
    end

    test "document. sees changes made by earlier iterations" do
      subflows = %{
        "s" =>
          subflow([
            set("a", "document.counter", %{"formula" => "coalesce(document.counter, 0) + 1"}),
            set("b", "item.seen", %{"path" => "document.counter"}),
            finish("f")
          ])
      }

      result =
        run!(flow([call("e", "for_each_item", "s"), finish()]), @payload, subflows: subflows)

      assert result.payload["counter"] == 2
      assert Enum.map(result.payload["items"], & &1["seen"]) == [1, 2]
    end

    test "no items is fine, a non-list is an error" do
      subflows = %{"s" => subflow([finish("f")])}
      def = flow([call("e", "for_each_item", "s"), finish()])

      assert run!(def, %{"id" => "x"}, subflows: subflows).outcome == :unchanged
      assert run!(def, %{"id" => "x", "items" => []}, subflows: subflows).outcome == :unchanged

      assert {:error, %Error{code: :items_not_list, node_id: "e"}} =
               FiscalFlow.run(def, %{"id" => "x", "items" => "no"}, subflows: subflows)
    end

    test "fail on an item stops everything and keeps the original payload" do
      subflows = %{
        "s" => subflow([%{"id" => "x", "type" => "fail", "message" => "Item inválido"}])
      }

      result =
        run!(flow([call("e", "for_each_item", "s"), finish()]), @payload, subflows: subflows)

      assert result.outcome == :rejected
      assert result.payload == @payload
    end
  end

  describe "set_tax" do
    @catalog %{
      "icms" => %{
        "20" => %{
          "fields" => %{
            "orig" => %{"required" => true, "type" => "integer", "values" => [0, 1, 2]},
            "modBC" => %{"required" => true, "type" => "integer", "values" => [0, 1, 2, 3]},
            "pRedBC" => %{"type" => "decimal"},
            "vICMS" => %{"type" => "decimal"},
            "note" => %{"type" => "string"}
          }
        },
        "102" => %{"fields" => %{"orig" => %{"required" => true, "type" => "integer"}}}
      }
    }

    defp tax_flow(node),
      do:
        {flow([call("e", "for_each_item", "s"), finish()]),
         %{"s" => subflow([node, finish("sf")])}}

    defp tax_node(fields, extra \\ %{}),
      do:
        Map.merge(
          %{"id" => "t", "type" => "set_tax", "tax" => "icms", "cst" => "20", "fields" => fields},
          extra
        )

    test "writes the group, reports field by field" do
      node =
        tax_node(%{
          "orig" => %{"number" => 0},
          "modBC" => %{"number" => "3"},
          "vICMS" => %{"formula" => "round(item.unit_price * 0.12, 2)"},
          "note" => %{"number" => 5}
        })

      {def, subflows} = tax_flow(node)

      payload =
        put_in(@payload, ["items"], [
          %{"unit_price" => "10.50", "icms" => %{"cst" => "00", "vBC" => 1}}
        ])

      result = run!(def, payload, subflows: subflows, tax_catalog: @catalog)

      assert hd(result.payload["items"])["icms"] == %{
               "cst" => "20",
               "orig" => 0,
               "modBC" => 3,
               "vICMS" => 1.26,
               "note" => "5"
             }

      assert result.changes == [
               %{path: "items.0.icms.cst", before: "00", after: "20", node_id: "t", flow: "s"},
               %{path: "items.0.icms.modBC", before: nil, after: 3, node_id: "t", flow: "s"},
               %{path: "items.0.icms.note", before: nil, after: "5", node_id: "t", flow: "s"},
               %{path: "items.0.icms.orig", before: nil, after: 0, node_id: "t", flow: "s"},
               %{path: "items.0.icms.vBC", before: 1, after: nil, node_id: "t", flow: "s"},
               %{path: "items.0.icms.vICMS", before: nil, after: 1.26, node_id: "t", flow: "s"}
             ]
    end

    test "csosn" do
      node = %{
        "id" => "t",
        "type" => "set_tax",
        "tax" => "icms",
        "csosn" => "102",
        "fields" => %{"orig" => %{"number" => 1}}
      }

      {def, subflows} = tax_flow(node)
      result = run!(def, @payload, subflows: subflows, tax_catalog: @catalog)
      assert hd(result.payload["items"])["icms"] == %{"csosn" => "102", "orig" => 1}
    end

    test "a dynamic value outside the catalog domain fails at run time with the node id" do
      node = tax_node(%{"orig" => %{"path" => "item.quantity"}, "modBC" => %{"number" => 0}})
      {def, subflows} = tax_flow(node)
      payload = %{"id" => "x", "items" => [%{"quantity" => 7}]}

      assert {:error, %Error{code: :tax_field_invalid_value, node_id: "t", flow: "s"}} =
               FiscalFlow.run(def, payload, subflows: subflows, tax_catalog: @catalog)
    end

    test "decimal fields follow number_output" do
      node =
        tax_node(%{
          "orig" => %{"number" => 0},
          "modBC" => %{"number" => 0},
          "pRedBC" => %{"number" => "33.33"}
        })

      {def, subflows} = tax_flow(node)
      payload = %{"id" => "x", "items" => [%{}]}

      string =
        run!(def, payload, subflows: subflows, tax_catalog: @catalog, number_output: :string)

      assert hd(string.payload["items"])["icms"]["pRedBC"] == "33.33"
      assert hd(string.payload["items"])["icms"]["orig"] == 0
    end
  end

  describe "side effects" do
    test "webhook and email carry resolved values and never touch the network" do
      def =
        flow([
          %{
            "id" => "w",
            "type" => "webhook",
            "webhook_id" => "wh_1",
            "body" => %{
              "state" => %{"path" => "recipient.address.state"},
              "total" => %{"formula" => "round(10.5 * 2, 2)"},
              "tag" => %{"text" => "fiscal"}
            }
          },
          %{
            "id" => "m",
            "type" => "email",
            "to" => ["fiscal@acme.com.br", "dono@acme.com.br"],
            "subject" => "Nota {{id}} para {{ recipient.address.state }}",
            "body" =>
              "Cliente {{recipient.name}}, ref {{missing.path}}, itens: {{items.0.quantity}}."
          },
          finish()
        ])

      result = run!(def)

      assert result.outcome == :unchanged

      assert result.side_effects == [
               %{
                 type: :webhook,
                 node_id: "w",
                 webhook_id: "wh_1",
                 body: %{"state" => "SC", "total" => 21, "tag" => "fiscal"},
                 item_index: nil
               },
               %{
                 type: :email,
                 node_id: "m",
                 to: ["fiscal@acme.com.br", "dono@acme.com.br"],
                 subject: "Nota n1 para SC",
                 body: "Cliente Ana, ref , itens: 2.",
                 item_index: nil
               }
             ]
    end

    test "interpolated payload text is not interpolated again" do
      def =
        flow([
          %{
            "id" => "m",
            "type" => "email",
            "to" => ["a@b.co"],
            "subject" => "{{a}} {{b}}",
            "body" => "x"
          },
          finish()
        ])

      result = run!(def, %{"id" => "1", "a" => "{{b}}", "b" => "B"})
      assert hd(result.side_effects).subject == "{{b}} B"
    end

    test "inside for_each_item there is one effect per item, with its index" do
      subflows = %{
        "s" =>
          subflow([
            %{
              "id" => "w",
              "type" => "webhook",
              "webhook_id" => "h",
              "body" => %{"ncm" => %{"path" => "item.ncm"}}
            },
            finish("f")
          ])
      }

      result =
        run!(flow([call("e", "for_each_item", "s"), finish()]), @payload, subflows: subflows)

      assert Enum.map(result.side_effects, &{&1.item_index, &1.body["ncm"]}) == [
               {0, "65651000"},
               {1, "11111111"}
             ]
    end

    test "a rejected run discards side effects" do
      def =
        flow([
          %{"id" => "w", "type" => "webhook", "webhook_id" => "h", "body" => %{}},
          %{"id" => "f", "type" => "fail", "message" => "não"}
        ])

      assert %Result{outcome: :rejected, side_effects: []} = run!(def)
    end
  end

  describe "limits" do
    test "max_nodes_executed" do
      def = flow([set("a", "x", text("1")), set("b", "y", text("1")), finish()])
      assert run!(def, @payload, limits: [max_nodes_executed: 4]).nodes_executed == 3

      assert {:error, %Error{code: :max_nodes_executed_exceeded, node_id: "fin"}} =
               FiscalFlow.run(def, @payload, limits: [max_nodes_executed: 2])
    end

    test "for_each_item counts every node it executes" do
      items = Enum.map(1..50, &%{"n" => &1})
      subflows = %{"s" => subflow([set("a", "item.k", text("1")), finish("f")])}
      def = flow([call("e", "for_each_item", "s"), finish()])

      assert {:error, %Error{code: :max_nodes_executed_exceeded}} =
               FiscalFlow.run(def, %{"id" => "x", "items" => items},
                 subflows: subflows,
                 limits: [max_nodes_executed: 60]
               )
    end

    test "timeout is checked on every node" do
      assert {:error, %Error{code: :timeout, node_id: "a"}} =
               FiscalFlow.run(flow([set("a", "x", text("1")), finish()]), @payload,
                 limits: [timeout_ms: 0]
               )
    end

    test "defaults are generous enough for a normal run" do
      assert run!(flow([set("a", "x", text("1")), finish()])).outcome == :changed
    end
  end

  describe "run/3 entry" do
    test "an invalid definition returns the first validation error" do
      assert {:error, %Error{code: :trigger_required}} =
               FiscalFlow.run(%{"schema_version" => 1, "steps" => [finish()]}, @payload)
    end

    test "the payload must be a map" do
      assert {:error, %Error{code: :invalid_payload}} = FiscalFlow.run(flow([finish()]), "nope")
    end

    test "the input payload is never mutated" do
      before = @payload
      run!(flow([set("a", "recipient.name", text("Z")), finish()]))
      assert @payload == before
    end
  end
end

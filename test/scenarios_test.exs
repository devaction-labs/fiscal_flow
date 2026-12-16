defmodule FiscalFlow.ScenariosTest do
  @moduledoc "End-to-end scenarios from the automations spec (sections 5 and 6)."
  use ExUnit.Case, async: true

  import FiscalFlow.FlowHelpers

  alias FiscalFlow.Result

  @catalog %{
    "icms" => %{
      "20" => %{
        "fields" => %{
          "orig" => %{
            "required" => true,
            "type" => "integer",
            "values" => [0, 1, 2, 3, 4, 5, 6, 7, 8]
          },
          "modBC" => %{"required" => true, "type" => "integer", "values" => [0, 1, 2, 3]},
          "pRedBC" => %{"required" => true, "type" => "decimal"},
          "vBC" => %{"required" => true, "type" => "decimal"},
          "pICMS" => %{"required" => true, "type" => "decimal"},
          "vICMS" => %{"required" => true, "type" => "decimal"}
        }
      }
    }
  }

  # The example of section 5 of the spec.
  @main %{
    "schema_version" => 1,
    "trigger" => %{
      "event" => "nfe.issue",
      "conditions" => %{"all" => [%{"path" => "recipient.cnpj", "op" => "present"}]}
    },
    "steps" => [
      %{
        "id" => "n1",
        "type" => "condition",
        "label" => "Destino SC",
        "when" => %{
          "all" => [%{"path" => "recipient.address.state", "op" => "eq", "value" => "SC"}]
        },
        "then" => [
          %{
            "id" => "n2",
            "type" => "set",
            "label" => "Natureza SC",
            "path" => "operation_nature",
            "value" => %{"text" => "Venda de mercadoria adquirida de terceiros para SC"}
          },
          %{"id" => "n3", "type" => "for_each_item", "flow" => "icms_sc"},
          %{"id" => "n4", "type" => "finish"}
        ],
        "else" => [%{"id" => "n5", "type" => "finish"}]
      }
    ]
  }

  # Applies ICMS CST 20 only to the items whose NCM starts with 6565.
  @icms_sc subflow([
             %{
               "id" => "i1",
               "type" => "condition",
               "when" => %{
                 "all" => [%{"path" => "item.ncm", "op" => "starts_with", "value" => "6565"}]
               },
               "then" => [
                 %{
                   "id" => "i2",
                   "type" => "set_tax",
                   "tax" => "icms",
                   "cst" => "20",
                   "fields" => %{
                     "orig" => %{"path" => "item.origin"},
                     "modBC" => %{"number" => 3},
                     "pRedBC" => %{"number" => "33.33"},
                     "vBC" => %{"formula" => "round(item.unit_price * item.quantity, 2)"},
                     "pICMS" => %{"number" => "17"},
                     "vICMS" => %{
                       "formula" => "round(item.unit_price * item.quantity * 0.6667 * 0.17, 2)"
                     }
                   }
                 },
                 %{"id" => "i3", "type" => "finish"}
               ],
               "else" => [%{"id" => "i4", "type" => "finish"}]
             }
           ])

  @opts [subflows: %{"icms_sc" => @icms_sc}, tax_catalog: @catalog]

  defp payload(state) do
    %{
      "id" => "doc-1",
      "operation_nature" => "Venda",
      "recipient" => %{"cnpj" => "11222333000181", "address" => %{"state" => state}},
      "items" => [
        %{"ncm" => "65651000", "origin" => 0, "unit_price" => "100.00", "quantity" => 3},
        %{"ncm" => "61091000", "origin" => 0, "unit_price" => 50, "quantity" => 1},
        %{"ncm" => "65659000", "origin" => 1, "unit_price" => 10.5, "quantity" => 2}
      ]
    }
  end

  test "the spec example is a valid definition" do
    assert FiscalFlow.validate(@main, @opts) == :ok
  end

  test "1. recipient in SC: sets operation_nature, changes are exact" do
    {:ok, %Result{} = result} = FiscalFlow.run(@main, payload("SC"), @opts)

    assert result.outcome == :changed

    assert result.payload["operation_nature"] ==
             "Venda de mercadoria adquirida de terceiros para SC"

    assert hd(result.changes) == %{
             path: "operation_nature",
             before: "Venda",
             after: "Venda de mercadoria adquirida de terceiros para SC",
             node_id: "n2",
             flow: nil
           }

    assert result.changes
           |> Enum.filter(&String.starts_with?(&1.path, "items."))
           |> Enum.all?(&(&1.flow == "icms_sc"))

    assert Enum.map(result.changes, & &1.path) |> Enum.take(1) == ["operation_nature"]

    assert Enum.slice(result.trace, 0, 3) |> Enum.map(&{&1.node_id, &1.result}) == [
             {"trigger", true},
             {"n1", true},
             {"n2", "Venda de mercadoria adquirida de terceiros para SC"}
           ]
  end

  test "1b. recipient elsewhere: unchanged and identical" do
    original = payload("SP")
    {:ok, result} = FiscalFlow.run(@main, original, @opts)

    assert result.outcome == :unchanged
    assert result.payload == original
    assert result.changes == []

    assert Enum.map(result.trace, &{&1.node_id, &1.result}) == [
             {"trigger", true},
             {"n1", false},
             {"n5", nil}
           ]
  end

  test "2. trigger that does not match: skipped" do
    original = put_in(payload("SC"), ["recipient", "cnpj"], "")
    {:ok, result} = FiscalFlow.run(@main, original, @opts)

    assert result.outcome == :skipped
    assert result.payload == original
    assert [%{node_id: "trigger", result: false}] = result.trace
    assert result.nodes_executed == 0
  end

  test "3. for_each_item applies ICMS CST 20 only to NCM starting with 6565" do
    {:ok, result} = FiscalFlow.run(@main, payload("SC"), @opts)
    [first, second, third] = result.payload["items"]

    assert first["icms"] == %{
             "cst" => "20",
             "orig" => 0,
             "modBC" => 3,
             "pRedBC" => 33.33,
             "vBC" => 300,
             "pICMS" => 17,
             "vICMS" => 34.0
           }

    refute Map.has_key?(second, "icms")
    assert third["icms"]["cst"] == "20"
    assert third["icms"]["orig"] == 1
    assert third["icms"]["vBC"] == 21
    assert third["icms"]["vICMS"] == 2.38

    paths = Enum.map(result.changes, & &1.path)
    assert "items.0.icms.cst" in paths
    assert "items.2.icms.vICMS" in paths
    refute Enum.any?(paths, &String.starts_with?(&1, "items.1."))
    assert Enum.count(result.changes, &(&1.path == "operation_nature")) == 1

    item_trace = Enum.filter(result.trace, &(&1.node_id == "i1"))

    assert Enum.map(item_trace, &{&1.flow, &1.item_index, &1.result}) == [
             {"icms_sc", 0, true},
             {"icms_sc", 1, false},
             {"icms_sc", 2, true}
           ]
  end

  test "3b. the same flow with decimal strings as output" do
    {:ok, result} = FiscalFlow.run(@main, payload("SC"), @opts ++ [number_output: :string])
    icms = hd(result.payload["items"])["icms"]
    assert icms["vBC"] == "300.00"
    assert icms["pRedBC"] == "33.33"
    assert icms["modBC"] == 3
  end

  test "4. fail rejects with the message and leaves the payload alone" do
    main =
      flow([
        %{
          "id" => "c",
          "type" => "condition",
          "when" => %{
            "all" => [
              %{"path" => "recipient.address.state", "op" => "in", "value" => ["AM", "AC"]}
            ]
          },
          "then" => [
            set("s", "touched", text("yes")),
            %{
              "id" => "f",
              "type" => "fail",
              "message" => "Operação não permitida para este estado."
            }
          ],
          "else" => [finish("ok")]
        }
      ])

    original = put_in(payload("AM"), ["id"], "doc-9")
    {:ok, result} = FiscalFlow.run(main, original)

    assert result.outcome == :rejected

    assert result.rejection == %{
             node_id: "f",
             message: "Operação não permitida para este estado."
           }

    assert result.payload == original
    assert result.changes == []

    assert List.last(result.trace) == %{
             node_id: "f",
             flow: nil,
             type: :fail,
             result: "Operação não permitida para este estado.",
             item_index: nil
           }
  end

  test "5. webhook and email become side effects with resolved values" do
    main =
      flow([
        set("s", "recipient.address.state", %{"formula" => "upper(\"sc\")"}),
        %{
          "id" => "w",
          "type" => "webhook",
          "webhook_id" => "d5a5c0e0-0000-4000-8000-000000000001",
          "body" => %{
            "document" => %{"path" => "id"},
            "total" => %{"formula" => "round(items.0.unit_price * items.0.quantity, 2)"},
            "origin" => %{"text" => "fiscal_flow"}
          }
        },
        %{
          "id" => "m",
          "type" => "email",
          "to" => ["fiscal@empresa.com.br"],
          "subject" => "Nota {{id}} alterada",
          "body" =>
            "UF do destinatário: {{recipient.address.state}}. CNPJ da empresa: {{company.cnpj}}."
        },
        finish()
      ])

    {:ok, result} =
      FiscalFlow.run(main, payload("sc"), context: %{"company" => %{"cnpj" => "99888777000166"}})

    assert result.outcome == :changed

    assert [
             %{
               type: :webhook,
               node_id: "w",
               webhook_id: "d5a5c0e0-0000-4000-8000-000000000001",
               body: %{"document" => "doc-1", "total" => 300, "origin" => "fiscal_flow"}
             },
             %{
               type: :email,
               node_id: "m",
               to: ["fiscal@empresa.com.br"],
               subject: "Nota doc-1 alterada",
               body: "UF do destinatário: SC. CNPJ da empresa: 99888777000166."
             }
           ] = result.side_effects
  end

  test "6. a recursive sub-flow is refused at validation time" do
    subflows = %{
      "a" => subflow([%{"id" => "a1", "type" => "run_flow", "flow" => "b"}, finish("a2")]),
      "b" => subflow([%{"id" => "b1", "type" => "run_flow", "flow" => "a"}, finish("b2")])
    }

    main = flow([%{"id" => "r", "type" => "run_flow", "flow" => "a"}, finish()])

    assert {:error, [%FiscalFlow.Error{code: :recursive_subflow, node_id: "b1", flow: "b"}]} =
             FiscalFlow.validate(main, subflows: subflows)

    assert {:error, %FiscalFlow.Error{code: :recursive_subflow}} =
             FiscalFlow.run(main, payload("SC"), subflows: subflows)
  end

  test "flows are chainable: the payload of one run feeds the next" do
    first = flow([set("a", "step", text("one")), finish()])

    second =
      flow([
        %{
          "id" => "c",
          "type" => "condition",
          "when" => %{"all" => [%{"path" => "step", "op" => "eq", "value" => "one"}]},
          "then" => [set("b", "step", text("two")), finish("f1")],
          "else" => [finish("f2")]
        }
      ])

    {:ok, r1} = FiscalFlow.run(first, payload("SC"))
    {:ok, r2} = FiscalFlow.run(second, r1.payload)
    assert r2.payload["step"] == "two"
    assert [%{path: "step", before: "one", after: "two"}] = r2.changes
  end
end

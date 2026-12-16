# fiscal_flow

> **0.1.0, in development.** The API may still change. Not published on Hex yet.

A pure Elixir engine for **fiscal automations**: it validates and runs tree-shaped flows
("if the recipient is in SC, set the operation nature; for each item whose NCM starts with
`6565`, apply ICMS CST 20") over a JSON-like document.

No database, no network, no Phoenix, no `eval`. It does not know any application: it receives
the flow definition (JSON decoded to maps with string keys), the document and a few options,
and returns the transformed document plus what changed, a trace of the nodes that ran and the
side effects (webhooks, e-mails) the caller should schedule. **Nothing is ever sent from the
library.**

Error messages meant for end users are in Brazilian Portuguese, and every error carries a stable
`code` atom. Code, identifiers and docs are in English.

## Installation

```elixir
def deps do
  [
    {:fiscal_flow, github: "devaction-labs/fiscal_flow"}
  ]
end
```

Requires Elixir 1.20 or later. The only runtime dependency is `decimal`.

## Example

```elixir
definition = %{
  "schema_version" => 1,
  "trigger" => %{
    "event" => "nfe.issue",
    "conditions" => %{"all" => [%{"path" => "recipient.cnpj", "op" => "present"}]}
  },
  "steps" => [
    %{
      "id" => "n1",
      "type" => "condition",
      "when" => %{"all" => [%{"path" => "recipient.address.state", "op" => "eq", "value" => "SC"}]},
      "then" => [
        %{"id" => "n2", "type" => "set", "path" => "operation_nature",
          "value" => %{"text" => "Venda de mercadoria adquirida de terceiros para SC"}},
        %{"id" => "n3", "type" => "for_each_item", "flow" => "icms_sc"},
        %{"id" => "n4", "type" => "finish"}
      ],
      "else" => [%{"id" => "n5", "type" => "finish"}]
    }
  ]
}

icms_sc = %{
  "schema_version" => 1,
  "steps" => [
    %{
      "id" => "i1",
      "type" => "condition",
      "when" => %{"all" => [%{"path" => "item.ncm", "op" => "starts_with", "value" => "6565"}]},
      "then" => [
        %{"id" => "i2", "type" => "set_tax", "tax" => "icms", "cst" => "20",
          "fields" => %{
            "orig" => %{"path" => "item.origin"},
            "modBC" => %{"number" => 3},
            "vBC" => %{"formula" => "round(item.unit_price * item.quantity, 2)"}
          }},
        %{"id" => "i3", "type" => "finish"}
      ],
      "else" => [%{"id" => "i4", "type" => "finish"}]
    }
  ]
}

catalog = %{
  "icms" => %{
    "20" => %{
      "fields" => %{
        "orig" => %{"required" => true, "type" => "integer", "values" => [0, 1, 2]},
        "modBC" => %{"required" => true, "type" => "integer", "values" => [0, 1, 2, 3]},
        "vBC" => %{"required" => true, "type" => "decimal"}
      }
    }
  }
}

opts = [subflows: %{"icms_sc" => icms_sc}, tax_catalog: catalog,
        context: %{"company" => %{"state" => "SP"}}]

:ok = FiscalFlow.validate(definition, opts)

payload = %{
  "recipient" => %{"cnpj" => "11222333000181", "address" => %{"state" => "SC"}},
  "items" => [
    %{"ncm" => "65651000", "origin" => 0, "unit_price" => "100.00", "quantity" => 3},
    %{"ncm" => "61091000", "origin" => 0, "unit_price" => 50, "quantity" => 1}
  ]
}

{:ok, result} = FiscalFlow.run(definition, payload, opts)

result.outcome
#=> :changed
result.changes
#=> [
#=>   %{path: "operation_nature", before: nil, after: "Venda de mercadoria adquirida de terceiros para SC", node_id: "n2", flow: nil},
#=>   %{path: "items.0.icms.cst", before: nil, after: "20", node_id: "i2", flow: "icms_sc"},
#=>   %{path: "items.0.icms.modBC", before: nil, after: 3, node_id: "i2", flow: "icms_sc"},
#=>   %{path: "items.0.icms.orig", before: nil, after: 0, node_id: "i2", flow: "icms_sc"},
#=>   %{path: "items.0.icms.vBC", before: nil, after: 300, node_id: "i2", flow: "icms_sc"}
#=> ]
```

## API

```elixir
FiscalFlow.validate(definition, opts) :: :ok | {:error, [FiscalFlow.Error.t()]}
FiscalFlow.run(definition, payload, opts) :: {:ok, FiscalFlow.Result.t()} | {:error, FiscalFlow.Error.t()}
```

`validate/2` returns **every** problem it finds, each with the `node_id` when there is one.
`run/3` validates first (cheap) and, if the definition is invalid, returns the first validation
error. An execution error (missing path, division by zero, limit exceeded) is
`{:error, error}` with `code` and `node_id`; a `fail` node is not an error, it is a
`:rejected` result.

`FiscalFlow.Error`: `%{code, message (pt-BR), node_id, path, flow}`.

`FiscalFlow.Result`:

| Field | Meaning |
|---|---|
| `outcome` | `:skipped` (trigger did not match), `:changed`, `:unchanged` (nothing was written), `:rejected` (`fail` ran) |
| `payload` | Final payload. The original, untouched, in every outcome but `:changed`. |
| `changes` | `[%{path, before, after, node_id, flow}]` with concrete paths (`items.2.icms.cst`); `node_id` is the node that wrote it and `flow` the key of its sub-flow (`nil` for the main definition) |
| `trace` | `[%{node_id, flow, type, result, item_index}]` in execution order; the trigger is `node_id: "trigger"` |
| `side_effects` | `[%{type: :webhook \| :email, node_id, item_index, ...}]` with resolved values |
| `rejection` | `%{node_id, message}` when `:rejected` |
| `nodes_executed` | How many nodes ran |

On `:rejected`, `changes` and `side_effects` are empty: nothing of the run survives.

### Options

| Option | Meaning |
|---|---|
| `:subflows` | `%{key => definition}` that `run_flow` and `for_each_item` can call |
| `:context` | `%{"company" => %{...}}`: read-only roots. `company` is always reserved; every key of the map is a read-only root. `set`/`unset` on them is a validation error |
| `:tax_catalog` | Catalog for `set_tax` (see below). Without it `set_tax` is the validation error `:tax_catalog_missing` |
| `:limits` | See below |
| `:number_output` | (`run/3`) `:float` (default), `:string` or `:decimal` |
| `:kind`, `:scope` | (`validate/2`) validate a sub-flow on its own: `kind: :subflow` (no trigger required), `scope: :item` (as run by `for_each_item`) |

`:number_output` decides how the numbers a **formula** computes are written (a literal `number` keeps its JSON type, see Values):
`:float` writes an integer when the value is whole (`300`) and a float otherwise (`33.33`);
`:string` writes `"300.00"` (scale kept); `:decimal` writes the `Decimal`. Values copied with
`path` are never converted. Float and string both lose nothing a fiscal field needs, but use
`:string` or `:decimal` if you need exact decimal places end to end.

## Definition

A flow is a tree: `schema_version` (1), `trigger` and `steps`. Every branch (the root list and
each `then`/`else`) must end in `finish` or `fail`, and nothing may come after them. A
`condition` ends its list too (both its branches end the flow), so nothing follows a condition
either. Node ids are unique inside a definition; `label` is free text and ignored.

A sub-flow has the same shape. Its `trigger` is optional and **ignored** (not even validated).

`trigger.conditions` is required and must contain at least one condition. If it does not match,
the outcome is `:skipped`.

Reaching `finish` inside a sub-flow ends only that sub-flow and returns to the caller;
`fail` anywhere rejects the whole run.

### Nodes

| `type` | Fields | What it does |
|---|---|---|
| `condition` | `when`, `then`, `else` | Branches. Both branches required |
| `set` | `path`, `value` | Writes the value; creates intermediate maps; never creates list slots |
| `unset` | `path` | Removes a key (no-op if absent). Removing a list element is an error |
| `set_tax` | `tax` (`icms`/`pis`/`cofins`), `cst` or `csosn`, `fields` | Writes `item.<tax>` with the code and the fields, validated against the catalog. Only inside a sub-flow run by `for_each_item` |
| `run_flow` | `flow` | Runs the sub-flow over the whole document |
| `for_each_item` | `flow` | Runs the sub-flow once per element of `items`, with `item.` pointing at it |
| `webhook` | `webhook_id`, `body` (`%{name => value}`) | Side effect with the resolved body. Never calls the network |
| `email` | `to` (fixed addresses), `subject`, `body` | Side effect. `{{path}}` is interpolated; a missing path renders as an empty string |
| `finish` | | Ends the branch successfully |
| `fail` | `message` | Rejects the run |

Inside a `for_each_item` sub-flow every path must start with `item.` (the current item),
`document.` (the whole current payload, with earlier changes) or `company.`; unprefixed paths
are rejected as ambiguous. `item.` and `document.` outside one are errors. Sub-flows cannot call
other sub-flows from inside a `for_each_item` sub-flow. Recursion (direct or indirect), unknown
keys and depth beyond `max_depth` are validation errors.

Fields of the catalog that are only valid together carry `"group"` (and `"group_optional": true`
for a member that is optional inside its group, and `"requires"` for a nested group that needs
its parent). Naming any field of a group requires the others (`:tax_group_incomplete`), and
naming a nested group without its parent is `:tax_group_requires`. This is checked by `validate/2`;
it depends only on the keys of `fields`.

`set_tax` replaces the whole tax group and reports a change per field
(`items.0.icms.vBC`). It does not recalculate totals.

### Paths

Dots between keys: `recipient.address.state`. A numeric segment indexes a list for reading and
for writing into an existing slot (`items.0.ncm`). `items[].ncm` (conditions only) fans out over
every element.

### Conditions

`{"all": [...]}` or `{"any": [...]}`, nestable, never empty. A leaf is
`{"path": ..., "op": ..., "value": ..., "match": "any" | "all"}`.

| `op` | Meaning | `value` |
|---|---|---|
| `present` / `absent` | Path exists and is not empty / does not exist or is empty (`nil`, `""`, `[]`, `%{}`) | none |
| `eq` / `neq` | Equal / different. If either side is a number, both are compared as Decimal (`"12.5"` equals `12.50`); two texts are compared exactly. A missing path is never `eq` | scalar |
| `in` / `not_in` | `eq` against any element of the list | list |
| `starts_with` | Text prefix (an integer value is read as its digits) | text |
| `gt` `gte` `lt` `lte` | Decimal comparison; `false` for missing or non-numeric values | number |

`match` only matters for `[]` paths (default `any`). On an empty list, or when the parent is
not a list, **both `any` and `all` are `false`**.

### Values

```json
{"text": "fixed"}
{"number": "12.50"}
{"path": "recipient.address.state"}
{"formula": "round(item.unit_price * item.quantity * 0.12, 2)"}
```

A `number` literal must be a JSON number or a decimal string, and is written **as it is in the
definition**: `3` stays the integer `3` (fits an integer field such as `operation_type`), `"300.00"`
stays the string `"300.00"` (fits a string field of exact decimals), `1.5` stays a float.
`number_output` only applies to what a formula computes.

A missing path (or `null`) in a `path` value is an execution error.

### Formulas

A hand-written tokenizer and Pratt parser; the AST is checked when the definition is validated.
Arithmetic is Decimal (28 digits, half-up), never float. Numeric strings from the payload
(`"12.50"`) count as numbers. Limited to 2000 bytes and 64 levels of nesting.

| Syntax | |
|---|---|
| numbers | `12`, `0.12` |
| text | `"between double quotes"` (`\"` and `\\` escapes) |
| paths | `item.unit_price`, `document.total`, `company.state`, `items.0.price` |
| operators | `+ - * /`, unary `-`, parentheses |
| conditions (first argument of `if` only) | `== != > >= < <=`, `and`, `or`, `not` |

| Function | |
|---|---|
| `round(x, places)` | Half-up, `places` 0 to 20 |
| `min(a, ...)`, `max(a, ...)`, `abs(x)` | |
| `concat(a, ...)` | Joins texts and numbers |
| `upper(x)`, `lower(x)` | |
| `coalesce(a, b, ...)` | First argument that exists and is not `""`/`null`; the last one is always returned |
| `if(cond, a, b)` | Lazy: only the chosen branch is evaluated |

Runtime errors (with `code` and `node_id`): `:division_by_zero`, `:path_not_found` (a missing
path outside `coalesce`), `:formula_type`, `:formula_argument`.

### Limits

```elixir
limits: [max_nodes_executed: 2000, max_depth: 5, max_definition_nodes: 500, timeout_ms: 200]
```

| Limit | Default | Error code |
|---|---|---|
| `max_nodes_executed` | 2000 | `:max_nodes_executed_exceeded` |
| `timeout_ms` (monotonic clock, checked at every node) | 200 | `:timeout` |
| `max_definition_nodes` (per definition, including nested branches) | 500 | `:max_definition_nodes_exceeded` |
| `max_depth` (nesting of `run_flow` / `for_each_item`) | 5 | `:max_depth_exceeded` |

### Tax catalog

Plain maps with string keys, loadable from JSON. Tax, then CST/CSOSN code, then fields:

```elixir
%{
  "icms" => %{
    "20" => %{
      "fields" => %{
        "modBC" => %{"required" => true, "type" => "integer", "values" => [0, 1, 2, 3]},
        "pRedBC" => %{"required" => true, "type" => "decimal"},
        "xInfo" => %{"type" => "string"}
      }
    }
  },
  "pis" => %{...},
  "cofins" => %{...}
}
```

Per field: `"required"` (default `false`), `"type"` (`"string"` default, `"integer"`, `"decimal"`),
`"values"` (optional allowed values). CST and CSOSN share the second level (they never collide:
CST has two digits, CSOSN three). `csosn` is only valid for `icms`. Validation reports, with the
`node_id`: unknown tax or code, fields outside the catalog, required fields missing and
literal values outside `values`/`type`. Values that are only known at run time (`path`,
`formula`) are checked again when the node runs (`:tax_field_invalid_value`).

Whether `set_tax` makes sense for a given emission mode (for example only when the caller sends
its own tax values) is the caller's business, not the library's.

## Security

Formulas are interpreted, never compiled or evaluated as Elixir; no atoms are created from
input; payload text interpolated into e-mails is never interpolated again; the library does no
I/O.

## Development

```
mix deps.get
mix precommit   # compile --warnings-as-errors, format --check-formatted, credo --strict, test
mix docs
```

## License

Apache-2.0. See [LICENSE](LICENSE).

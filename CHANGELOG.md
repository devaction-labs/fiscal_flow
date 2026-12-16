# Changelog

## 0.1.0 - unreleased

In development. First version of the engine:

- `FiscalFlow.validate/2` (all errors, with `node_id`) and `FiscalFlow.run/3`.
- Triggers and condition groups (`all`/`any`), 11 operators, `[]` paths with `match`.
- Nodes: `condition`, `set`, `unset`, `set_tax`, `run_flow`, `for_each_item`, `webhook`, `email`, `finish`, `fail`.
- Hand-written formula language (tokenizer + Pratt parser, Decimal arithmetic, no `eval`).
- Sub-flows with recursion, depth and node-count checks; execution limits (nodes, time).
- Tax catalog validation for `set_tax`.
- Every item of `Result.changes` carries the `node_id` that wrote it and the `flow` key of its sub-flow.
- A literal `{"number": x}` is written with the JSON type it has in the definition (integer, float or decimal string); `number_output` only applies to formula results.
- Tax catalog groups: fields with the same `group` are all-or-nothing (`group_optional` exempts a member), and `requires` ties a nested group to its parent (`:tax_group_incomplete`, `:tax_group_requires`).

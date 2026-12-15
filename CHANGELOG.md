# Changelog

## 0.1.0 - unreleased

In development. First version of the engine:

- `FiscalFlow.validate/2` (all errors, with `node_id`) and `FiscalFlow.run/3`.
- Triggers and condition groups (`all`/`any`), 11 operators, `[]` paths with `match`.
- Nodes: `condition`, `set`, `unset`, `set_tax`, `run_flow`, `for_each_item`, `webhook`, `email`, `finish`, `fail`.
- Hand-written formula language (tokenizer + Pratt parser, Decimal arithmetic, no `eval`).
- Sub-flows with recursion, depth and node-count checks; execution limits (nodes, time).
- Tax catalog validation for `set_tax`.

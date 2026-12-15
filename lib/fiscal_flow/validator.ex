defmodule FiscalFlow.Validator do
  @moduledoc false
  # Structural validation of a definition and of every sub-flow it can reach. Collects every
  # error instead of stopping at the first one.

  alias FiscalFlow.{Condition, Error, Limits, PathCheck, TaxCatalog, Template, Value}

  @node_types ~w(condition set unset set_tax run_flow for_each_item webhook email finish fail)
  @email ~r/\A[^@\s]+@[^@\s]+\.[^@\s]+\z/

  @spec validate(term(), keyword()) :: [Error.t()]
  def validate(definition, opts) do
    context = Keyword.get(opts, :context, %{})

    ctx = %{
      flow: nil,
      kind: Keyword.get(opts, :kind, :main),
      scope: Keyword.get(opts, :scope, :document),
      stack: [],
      depth: 0,
      readonly: Enum.uniq(["company" | context |> Map.keys() |> Enum.filter(&is_binary/1)]),
      subflows: Keyword.get(opts, :subflows, %{}),
      catalog: Keyword.get(opts, :tax_catalog),
      limits: Limits.from_opts(opts)
    }

    definition
    |> definition(ctx, %{errors: [], visited: %{}})
    |> Map.fetch!(:errors)
    |> Enum.reverse()
    |> Enum.uniq()
  end

  defp add(acc, errors, ctx) do
    stamped = Enum.map(errors, &Error.put_location(&1, flow: ctx.flow))
    %{acc | errors: Enum.reverse(stamped, acc.errors)}
  end

  defp err(code, message, node_id \\ nil, path \\ nil),
    do: Error.new(code, message, node_id: node_id, path: path)

  # --- definition ------------------------------------------------------------------------

  defp definition(%{} = def, ctx, acc) do
    acc
    |> add(version(def) ++ trigger(def, ctx) ++ size_and_ids(def, ctx), ctx)
    |> then(fn acc ->
      case Map.get(def, "steps") do
        steps when is_list(steps) ->
          steps(steps, ctx, acc, "steps")

        _ ->
          add(
            acc,
            [
              err(
                :invalid_steps,
                "A definição precisa de uma lista de passos (steps).",
                nil,
                "steps"
              )
            ],
            ctx
          )
      end
    end)
  end

  defp definition(_def, ctx, acc),
    do: add(acc, [err(:invalid_definition, "A definição do fluxo deve ser um objeto.")], ctx)

  defp version(%{"schema_version" => 1}), do: []

  defp version(_),
    do: [
      err(
        :unsupported_schema_version,
        "Versão de esquema não suportada (esperado schema_version 1).",
        nil,
        "schema_version"
      )
    ]

  defp trigger(_def, %{kind: :subflow}), do: []

  defp trigger(def, ctx) do
    case Map.get(def, "trigger") do
      %{} = trigger ->
        event =
          if is_map_key(trigger, "event") and not is_binary(trigger["event"]),
            do: [
              err(
                :invalid_trigger_event,
                "O evento do gatilho deve ser um texto.",
                nil,
                "trigger.event"
              )
            ],
            else: []

        conditions =
          case Map.get(trigger, "conditions") do
            nil ->
              [
                err(
                  :trigger_conditions_required,
                  "O gatilho precisa de ao menos uma condição.",
                  nil,
                  "trigger.conditions"
                )
              ]

            conditions ->
              Condition.validate(conditions, %{ctx | scope: :document}, nil, "trigger.conditions")
          end

        event ++ conditions

      _ ->
        [
          err(
            :trigger_required,
            "O fluxo precisa de um gatilho (trigger) com condições.",
            nil,
            "trigger"
          )
        ]
    end
  end

  defp size_and_ids(def, ctx) do
    nodes = def |> Map.get("steps") |> all_nodes()
    max = ctx.limits.max_definition_nodes

    size =
      if length(nodes) > max,
        do: [err(:max_definition_nodes_exceeded, "O fluxo tem nós demais (máximo de #{max}).")],
        else: []

    duplicates =
      nodes
      |> Enum.map(&Map.get(&1, "id"))
      |> Enum.filter(&is_binary/1)
      |> Enum.frequencies()
      |> Enum.filter(fn {_id, count} -> count > 1 end)
      |> Enum.sort()
      |> Enum.map(fn {id, _} ->
        err(:duplicate_node_id, "O id de nó #{id} aparece mais de uma vez.", id)
      end)

    size ++ duplicates
  end

  defp all_nodes(steps) when is_list(steps) do
    steps
    |> Enum.filter(&is_map/1)
    |> Enum.flat_map(fn node ->
      [node | all_nodes(Map.get(node, "then")) ++ all_nodes(Map.get(node, "else"))]
    end)
  end

  defp all_nodes(_), do: []

  # --- steps -----------------------------------------------------------------------------

  defp steps([], ctx, acc, at),
    do:
      add(
        acc,
        [err(:branch_not_terminated, "Todo ramo deve terminar em finish ou fail.", nil, at)],
        ctx
      )

  defp steps(steps, ctx, acc, at) do
    last = length(steps) - 1

    {acc, _} =
      steps
      |> Enum.with_index()
      |> Enum.reduce({acc, :open}, fn {step, i}, {acc, state} ->
        step_at = "#{at}.#{i}"
        acc = node(step, ctx, acc, step_at)
        acc = ordering(step, i == last, state, ctx, acc, step_at)
        {acc, next_state(step, state)}
      end)

    acc
  end

  defp ordering(step, last?, state, ctx, acc, at) do
    unreachable =
      if state == :closed,
        do: [
          err(
            :unreachable_node,
            "Este nó nunca executa: vem depois de finish, fail ou condition.",
            id(step),
            at
          )
        ],
        else: []

    unterminated =
      if last? and not terminal?(step),
        do: [
          err(:branch_not_terminated, "Todo ramo deve terminar em finish ou fail.", id(step), at)
        ],
        else: []

    add(acc, unreachable ++ unterminated, ctx)
  end

  defp next_state(step, state), do: if(terminal?(step), do: :closed, else: state)

  defp terminal?(%{"type" => type}), do: type in ["finish", "fail", "condition"]
  defp terminal?(_), do: false

  defp id(%{"id" => id}) when is_binary(id), do: id
  defp id(_), do: nil

  # --- nodes -----------------------------------------------------------------------------

  defp node(%{} = node, ctx, acc, at) do
    id = id(node)

    acc =
      if is_binary(node["id"]) and node["id"] != "",
        do: acc,
        else:
          add(
            acc,
            [err(:invalid_node_id, "Todo nó precisa de um id (texto não vazio).", nil, at)],
            ctx
          )

    case Map.get(node, "type") do
      type when type in @node_types -> typed(type, node, id, ctx, acc, at)
      _ -> add(acc, [err(:unknown_node_type, "Tipo de nó desconhecido ou ausente.", id, at)], ctx)
    end
  end

  defp node(_node, ctx, acc, at),
    do: add(acc, [err(:invalid_node, "Cada passo deve ser um objeto.", nil, at)], ctx)

  defp typed("condition", node, id, ctx, acc, at) do
    acc = add(acc, Condition.validate(Map.get(node, "when"), ctx, id, at <> ".when"), ctx)

    Enum.reduce(["then", "else"], acc, fn branch, acc ->
      case Map.get(node, branch) do
        list when is_list(list) ->
          steps(list, ctx, acc, "#{at}.#{branch}")

        _ ->
          add(
            acc,
            [
              err(
                :branch_not_terminated,
                "A condição precisa dos ramos then e else, ambos terminando em finish ou fail.",
                id,
                "#{at}.#{branch}"
              )
            ],
            ctx
          )
      end
    end)
  end

  defp typed("set", node, id, ctx, acc, at) do
    errors =
      PathCheck.validate(Map.get(node, "path"), ctx, id, at <> ".path", :write) ++
        Value.validate(Map.get(node, "value"), ctx, id, at <> ".value")

    add(acc, errors, ctx)
  end

  defp typed("unset", node, id, ctx, acc, at),
    do: add(acc, PathCheck.validate(Map.get(node, "path"), ctx, id, at <> ".path", :write), ctx)

  defp typed("set_tax", node, id, ctx, acc, at) do
    scope_errors =
      if ctx.scope == :item,
        do: [],
        else: [
          err(
            :set_tax_outside_item,
            "set_tax só pode ser usado em um subfluxo executado por for_each_item.",
            id,
            at
          )
        ]

    add(acc, scope_errors ++ TaxCatalog.validate_node(node, ctx, ctx.catalog, at), ctx)
  end

  defp typed("run_flow", node, id, ctx, acc, at), do: call(node, id, :document, ctx, acc, at)
  defp typed("for_each_item", node, id, ctx, acc, at), do: call(node, id, :item, ctx, acc, at)

  defp typed("webhook", node, id, ctx, acc, at) do
    hook =
      case Map.get(node, "webhook_id") do
        value when (is_binary(value) and value != "") or is_integer(value) ->
          []

        _ ->
          [
            err(
              :invalid_webhook_id,
              "webhook_id deve ser o id de um webhook cadastrado.",
              id,
              at <> ".webhook_id"
            )
          ]
      end

    body =
      case Map.get(node, "body") do
        %{} = body ->
          Enum.flat_map(body, fn {name, value} ->
            Value.validate(value, ctx, id, at <> ".body." <> String.slice(to_string(name), 0, 40))
          end)

        _ ->
          [
            err(
              :invalid_webhook_body,
              "O corpo do webhook deve ser um objeto campo => valor.",
              id,
              at <> ".body"
            )
          ]
      end

    add(acc, hook ++ body, ctx)
  end

  defp typed("email", node, id, ctx, acc, at) do
    recipients =
      case Map.get(node, "to") do
        [_ | _] = list ->
          if Enum.all?(list, &(is_binary(&1) and Regex.match?(@email, &1))),
            do: [],
            else: [
              err(
                :invalid_email_address,
                "Há um endereço de e-mail inválido em to.",
                id,
                at <> ".to"
              )
            ]

        _ ->
          [
            err(
              :invalid_email_address,
              "to deve ser uma lista com ao menos um e-mail.",
              id,
              at <> ".to"
            )
          ]
      end

    errors =
      recipients ++
        Template.validate(Map.get(node, "subject"), ctx, id, at <> ".subject") ++
        Template.validate(Map.get(node, "body"), ctx, id, at <> ".body")

    add(acc, errors, ctx)
  end

  defp typed("finish", _node, _id, _ctx, acc, _at), do: acc

  defp typed("fail", node, id, ctx, acc, at) do
    case Map.get(node, "message") do
      message when is_binary(message) and message != "" ->
        acc

      _ ->
        add(
          acc,
          [
            err(:invalid_fail_message, "O nó fail precisa de uma mensagem.", id, at <> ".message")
          ],
          ctx
        )
    end
  end

  # --- sub-flows -------------------------------------------------------------------------

  defp call(node, id, new_scope, ctx, acc, at) do
    key = Map.get(node, "flow")
    depth = ctx.depth + 1

    cond do
      not is_binary(key) ->
        add(
          acc,
          [err(:invalid_flow_key, "flow deve ser a chave de um subfluxo.", id, at <> ".flow")],
          ctx
        )

      ctx.scope == :item ->
        add(
          acc,
          [
            err(
              :nested_flow_in_item,
              "Dentro de um subfluxo por item não é possível chamar outro subfluxo.",
              id,
              at
            )
          ],
          ctx
        )

      not is_map_key(ctx.subflows, key) ->
        add(
          acc,
          [
            err(
              :subflow_not_found,
              "Subfluxo não encontrado: #{String.slice(key, 0, 64)}.",
              id,
              at <> ".flow"
            )
          ],
          ctx
        )

      key in ctx.stack ->
        chain = Enum.join(Enum.reverse([key | ctx.stack]), " -> ")

        add(
          acc,
          [err(:recursive_subflow, "Subfluxo recursivo: #{chain}.", id, at <> ".flow")],
          ctx
        )

      depth > ctx.limits.max_depth ->
        add(
          acc,
          [
            err(
              :max_depth_exceeded,
              "Profundidade máxima de subfluxos excedida (#{ctx.limits.max_depth}).",
              id,
              at <> ".flow"
            )
          ],
          ctx
        )

      true ->
        visit(key, new_scope, depth, ctx, acc)
    end
  end

  # Each {sub-flow, scope} is walked again only when reached deeper than before, so a wide
  # tree of calls cannot blow up the work, and depth errors still surface.
  defp visit(key, scope, depth, ctx, acc) do
    memo = {key, scope}

    if Map.get(acc.visited, memo, -1) >= depth do
      acc
    else
      acc = %{acc | visited: Map.put(acc.visited, memo, depth)}

      child = %{
        ctx
        | flow: key,
          kind: :subflow,
          scope: scope,
          stack: [key | ctx.stack],
          depth: depth
      }

      definition(Map.fetch!(ctx.subflows, key), child, acc)
    end
  end
end

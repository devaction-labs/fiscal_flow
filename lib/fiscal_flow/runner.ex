defmodule FiscalFlow.Runner do
  @moduledoc false
  # Executes a validated definition. Everything is a pure transformation of `state`.

  alias FiscalFlow.{Condition, Error, Limits, Path, Result, TaxCatalog, Template, Value}

  @type signal :: :next | :finish | {:fail, String.t(), String.t()}

  @spec run(map(), map(), keyword()) :: {:ok, Result.t()} | {:error, Error.t()}
  def run(definition, payload, opts) do
    limits = Limits.from_opts(opts)

    state = %{
      payload: payload,
      original: payload,
      context: Keyword.get(opts, :context, %{}),
      subflows: Keyword.get(opts, :subflows, %{}),
      catalog: Keyword.get(opts, :tax_catalog),
      output: Keyword.get(opts, :number_output, :float),
      limits: limits,
      deadline: System.monotonic_time(:microsecond) + limits.timeout_ms * 1000,
      executed: 0,
      changes: [],
      trace: [],
      side_effects: [],
      item_index: nil,
      flow: nil
    }

    trigger = get_in(definition, ["trigger", "conditions"])
    matched? = Condition.evaluate(trigger, scope(state))
    state = trace(state, "trigger", :trigger, matched?)

    if matched? do
      with {:ok, state, signal} <- steps(Map.fetch!(definition, "steps"), state) do
        {:ok, finish(state, signal)}
      end
    else
      {:ok, build(:skipped, state)}
    end
  end

  defp finish(state, {:fail, node_id, message}) do
    %{build(:rejected, state) | rejection: %{node_id: node_id, message: message}}
  end

  defp finish(%{changes: []} = state, _signal), do: build(:unchanged, state)
  defp finish(state, _signal), do: build(:changed, state)

  defp build(outcome, state) do
    base = %Result{
      outcome: outcome,
      payload: state.original,
      trace: Enum.reverse(state.trace),
      nodes_executed: state.executed
    }

    case outcome do
      :changed ->
        %{
          base
          | payload: state.payload,
            changes: Enum.reverse(state.changes),
            side_effects: Enum.reverse(state.side_effects)
        }

      :unchanged ->
        %{base | side_effects: Enum.reverse(state.side_effects)}

      _ ->
        base
    end
  end

  defp scope(state),
    do: %{payload: state.payload, context: state.context, item_index: state.item_index}

  # --- stepping --------------------------------------------------------------------------

  defp steps([], state), do: {:ok, state, :finish}

  defp steps([node | rest], state) do
    with {:ok, state} <- tick(state, node),
         {:ok, state, signal} <- execute(node, state) do
      case signal do
        :next -> steps(rest, state)
        other -> {:ok, state, other}
      end
    end
  end

  defp tick(state, node) do
    executed = state.executed + 1

    cond do
      executed > state.limits.max_nodes_executed ->
        {:error,
         Error.new(
           :max_nodes_executed_exceeded,
           "Limite de #{state.limits.max_nodes_executed} nós executados excedido.",
           node_id: node["id"],
           flow: state.flow
         )}

      System.monotonic_time(:microsecond) >= state.deadline ->
        {:error,
         Error.new(
           :timeout,
           "Tempo limite de #{state.limits.timeout_ms} ms excedido na execução do fluxo.",
           node_id: node["id"],
           flow: state.flow
         )}

      true ->
        {:ok, %{state | executed: executed}}
    end
  end

  defp trace(state, node_id, type, result) do
    entry = %{
      node_id: node_id,
      flow: state.flow,
      type: type,
      result: result,
      item_index: state.item_index
    }

    %{state | trace: [entry | state.trace]}
  end

  defp located(%Error{} = error, node, state),
    do: {:error, Error.put_location(error, node_id: node["id"], flow: state.flow)}

  # --- nodes -----------------------------------------------------------------------------

  defp execute(%{"type" => "condition"} = node, state) do
    result = Condition.evaluate(node["when"], scope(state))
    state = trace(state, node["id"], :condition, result)
    steps(if(result, do: node["then"], else: node["else"]), state)
  end

  defp execute(%{"type" => "set"} = node, state) do
    {:ok, segments} = Path.parse(node["path"])

    with {:ok, value} <- resolve(node["value"], node, state),
         {:ok, state} <- write(state, segments, value, node) do
      {:ok, trace(state, node["id"], :set, value), :next}
    end
  end

  defp execute(%{"type" => "unset"} = node, state) do
    {:ok, segments} = Path.parse(node["path"])
    {:payload, concrete} = Path.concrete(segments, scope(state))
    path = Path.to_string(concrete)

    case Path.delete(state.payload, concrete) do
      {:ok, payload, removed?} ->
        before = read_concrete(state.payload, concrete)

        change =
          if removed?,
            do: [%{path: path, before: before, after: nil, node_id: node["id"], flow: state.flow}],
            else: []

        state = %{state | payload: payload, changes: change ++ state.changes}
        {:ok, trace(state, node["id"], :unset, removed?), :next}

      {:error, :unset_list_index} ->
        located(
          Error.new(:unset_list_index, "Não é possível remover um elemento de lista (#{path}).",
            path: path
          ),
          node,
          state
        )
    end
  end

  defp execute(%{"type" => "set_tax"} = node, state) do
    {code_key, code} =
      if is_binary(node["cst"]), do: {"cst", node["cst"]}, else: {"csosn", node["csosn"]}

    specs = get_in(state.catalog || %{}, [node["tax"], code, "fields"]) || %{}

    with {:ok, fields} <- tax_fields(node, specs, state),
         group = Map.put(fields, code_key, code),
         {:ok, state} <- write_group(state, ["item", node["tax"]], group, node) do
      {:ok, trace(state, node["id"], :set_tax, group), :next}
    end
  end

  defp execute(%{"type" => "run_flow"} = node, state) do
    key = node["flow"]
    state = trace(state, node["id"], :run_flow, key)

    with {:ok, state, signal} <- subflow(key, state, state.item_index) do
      {:ok, state, if(signal == :finish, do: :next, else: signal)}
    end
  end

  defp execute(%{"type" => "for_each_item"} = node, state) do
    case state.payload["items"] do
      items when is_list(items) ->
        state = trace(state, node["id"], :for_each_item, length(items))
        loop(Enum.to_list(0..(length(items) - 1)//1), node, state)

      nil ->
        {:ok, trace(state, node["id"], :for_each_item, 0), :next}

      _ ->
        located(
          Error.new(:items_not_list, "O campo items do documento deve ser uma lista.",
            path: "items"
          ),
          node,
          state
        )
    end
  end

  defp execute(%{"type" => "webhook"} = node, state) do
    with {:ok, body} <- resolve_map(node["body"], node, state) do
      effect = %{
        type: :webhook,
        node_id: node["id"],
        webhook_id: node["webhook_id"],
        body: body,
        item_index: state.item_index
      }

      state = %{state | side_effects: [effect | state.side_effects]}
      {:ok, trace(state, node["id"], :webhook, :scheduled), :next}
    end
  end

  defp execute(%{"type" => "email"} = node, state) do
    with {:ok, subject} <- render(node["subject"], node, state),
         {:ok, body} <- render(node["body"], node, state) do
      effect = %{
        type: :email,
        node_id: node["id"],
        to: node["to"],
        subject: subject,
        body: body,
        item_index: state.item_index
      }

      state = %{state | side_effects: [effect | state.side_effects]}
      {:ok, trace(state, node["id"], :email, :scheduled), :next}
    end
  end

  defp execute(%{"type" => "finish"} = node, state),
    do: {:ok, trace(state, node["id"], :finish, nil), :finish}

  defp execute(%{"type" => "fail"} = node, state) do
    message = node["message"]
    {:ok, trace(state, node["id"], :fail, message), {:fail, node["id"], message}}
  end

  # --- sub-flows -------------------------------------------------------------------------

  defp subflow(key, state, item_index) do
    parent = %{flow: state.flow, item_index: state.item_index}
    inner = %{state | flow: key, item_index: item_index}

    with {:ok, inner, signal} <- steps(Map.fetch!(state.subflows, key)["steps"], inner) do
      {:ok, %{inner | flow: parent.flow, item_index: parent.item_index}, signal}
    end
  end

  defp loop([], _node, state), do: {:ok, state, :next}

  defp loop([index | rest], node, state) do
    with {:ok, state, signal} <- subflow(node["flow"], state, index) do
      case signal do
        :finish -> loop(rest, node, state)
        fail -> {:ok, state, fail}
      end
    end
  end

  # --- values ----------------------------------------------------------------------------

  defp resolve(value, node, state) do
    case Value.resolve(value, scope(state), state.output) do
      {:ok, _} = ok -> ok
      {:error, error} -> located(error, node, state)
    end
  end

  defp resolve_map(map, node, state) do
    map
    |> Enum.sort()
    |> Enum.reduce_while({:ok, %{}}, fn {name, value}, {:ok, acc} ->
      case resolve(value, node, state) do
        {:ok, resolved} -> {:cont, {:ok, Map.put(acc, name, resolved)}}
        error -> {:halt, error}
      end
    end)
  end

  defp render(text, node, state) do
    case Template.render(text, scope(state)) do
      {:ok, _} = ok -> ok
      {:error, error} -> located(error, node, state)
    end
  end

  defp tax_fields(node, specs, state) do
    node["fields"]
    |> Enum.sort()
    |> Enum.reduce_while({:ok, %{}}, fn {name, value}, {:ok, acc} ->
      with {:ok, resolved} <- resolve(value, node, state),
           {:ok, coerced} <- coerce_field(specs[name] || %{}, name, resolved, node, state) do
        {:cont, {:ok, Map.put(acc, name, coerced)}}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp coerce_field(spec, name, resolved, node, state) do
    case TaxCatalog.coerce(spec, resolved, state.output) do
      {:ok, _} = ok ->
        ok

      :error ->
        located(
          Error.new(:tax_field_invalid_value, "Valor inválido para o campo #{name} do imposto.",
            path: name
          ),
          node,
          state
        )
    end
  end

  # --- writing ---------------------------------------------------------------------------

  defp write(state, segments, value, node) do
    {:payload, concrete} = Path.concrete(segments, scope(state))
    before = read_concrete(state.payload, concrete)

    case put(state, concrete, value, node) do
      {:ok, state} -> {:ok, record(state, concrete, before, value, node)}
      error -> error
    end
  end

  defp write_group(state, segments, group, node) do
    {:payload, concrete} = Path.concrete(segments, scope(state))
    before = read_concrete(state.payload, concrete)

    with {:ok, state} <- put(state, concrete, group, node) do
      {:ok, record_group(state, concrete, before, group, node)}
    end
  end

  defp put(state, concrete, value, node) do
    case Path.put(state.payload, concrete, value) do
      {:ok, payload} ->
        {:ok, %{state | payload: payload}}

      {:error, code} ->
        path = Path.to_string(concrete)
        located(Error.new(code, put_message(code, path), path: path), node, state)
    end
  end

  defp put_message(:list_index_out_of_range, path),
    do: "Não é possível gravar em #{path}: o índice da lista não existe."

  defp put_message(:path_type_conflict, path),
    do: "Não é possível gravar em #{path}: o caminho passa por um valor que não é um objeto."

  defp record(state, concrete, before, value, node) do
    if before === value,
      do: state,
      else: %{
        state
        | changes: [
            %{
              path: Path.to_string(concrete),
              before: before,
              after: value,
              node_id: node["id"],
              flow: state.flow
            }
            | state.changes
          ]
      }
  end

  # A tax group is replaced as a whole but reported field by field.
  defp record_group(state, concrete, before, group, node) when is_map(before) or is_nil(before) do
    old = before || %{}

    (Map.keys(old) ++ Map.keys(group))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.reduce(state, fn key, state ->
      record(state, concrete ++ [key], Map.get(old, key), Map.get(group, key), node)
    end)
  end

  defp record_group(state, concrete, before, group, node),
    do: record(state, concrete, before, group, node)

  defp read_concrete(payload, concrete) do
    case Path.read(concrete, %{payload: payload, context: %{}, item_index: nil}) do
      [{:ok, value}] -> value
      _ -> nil
    end
  end
end

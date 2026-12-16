defmodule FiscalFlow.TaxCatalog do
  @moduledoc """
  The catalog `set_tax` is validated against (option `:tax_catalog`). Plain maps with string
  keys, so it can be loaded straight from JSON:

      %{
        "icms" => %{
          "20" => %{
            "fields" => %{
              "orig" => %{"required" => true, "type" => "integer", "values" => [0, 1, 2]},
              "modBC" => %{"required" => true, "type" => "integer", "values" => [0, 1, 2, 3]},
              "pRedBC" => %{"required" => true, "type" => "decimal"},
              "vICMS" => %{"required" => true, "type" => "decimal"}
            }
          },
          "101" => %{"fields" => %{...}}
        },
        "pis" => %{"01" => %{"fields" => %{...}}},
        "cofins" => %{...}
      }

  The first level is the tax (`icms`, `pis`, `cofins`), the second is the CST or CSOSN code.
  CST and CSOSN of the same tax share the namespace (they never collide: CST has 2 digits,
  CSOSN has 3). Per field:

    * `"required"` - boolean, default `false`.
    * `"type"` - `"string"` (default), `"integer"` or `"decimal"`. Integers must be whole
      numbers; decimals are written according to `:number_output`.
    * `"values"` - optional list of allowed values (compared like the `eq` operator).

  A `set_tax` node names the tax, the code and the fields:

      {"id": "n7", "type": "set_tax", "tax": "icms", "cst": "20",
       "fields": {"modBC": {"number": 3}, "vICMS": {"formula": "round(item.total * 0.12, 2)"}}}

  Fields that are only valid together (the optional groups of the NF-e layout, such as the FCP
  trio) carry, per field:

    * `"group"` - the name of the group. If any field of a group is given, every field of the
      group must be given (`:tax_group_incomplete`), except the ones with `"group_optional": true`
      (optional inside the group).
    * `"requires"` - the name of another group that must also be present (a nested group only
      makes sense with its parent): `:tax_group_requires`. A group is present when any of its
      fields is given.

  Group fields are normally `"required": false`: the group as a whole is optional. The rule is
  about which keys `fields` names, so it is checked by `validate/2` only.

  `"csosn"` replaces `"cst"` for ICMS under Simples Nacional. The node writes
  `item.<tax>` as `%{"cst" => "20", "modBC" => 3, ...}`, replacing whatever group was there.
  Fields not in the catalog of that code, or required and missing, are validation errors.
  """

  alias FiscalFlow.{Compare, Error, Number, Value}

  @taxes ~w(icms pis cofins)

  @doc false
  @spec taxes() :: [String.t()]
  def taxes, do: @taxes

  @doc false
  @spec validate_node(map(), map(), term(), String.t()) :: [Error.t()]
  def validate_node(node, ctx, catalog, at) do
    node_id = node["id"]
    tax = Map.get(node, "tax")
    {code_key, code} = code(node)

    cond do
      tax not in @taxes ->
        [
          error(
            :unknown_tax,
            "Imposto desconhecido em set_tax (use icms, pis ou cofins).",
            node_id,
            at <> ".tax"
          )
        ]

      code_key == :invalid ->
        [
          error(
            :invalid_tax_code,
            "Informe exatamente um entre cst e csosn (csosn só vale para icms).",
            node_id,
            at
          )
        ] ++
          fields_errors(node, ctx, at)

      tax != "icms" and code_key == "csosn" ->
        [error(:invalid_tax_code, "csosn só vale para icms.", node_id, at <> ".csosn")] ++
          fields_errors(node, ctx, at)

      not is_map(catalog) ->
        [
          error(
            :tax_catalog_missing,
            "Catálogo de impostos não informado; set_tax não pode ser validado.",
            node_id,
            at
          )
        ] ++
          fields_errors(node, ctx, at)

      true ->
        check_against_catalog(node, ctx, catalog, tax, code_key, code, at)
    end
  end

  defp code(%{"cst" => cst} = node) when is_binary(cst) and not is_map_key(node, "csosn"),
    do: {"cst", cst}

  defp code(%{"csosn" => csosn} = node) when is_binary(csosn) and not is_map_key(node, "cst"),
    do: {"csosn", csosn}

  defp code(_), do: {:invalid, nil}

  defp check_against_catalog(node, ctx, catalog, tax, code_key, code, at) do
    node_id = node["id"]

    case get_in(catalog, [tax, code]) do
      %{} = entry ->
        specs = Map.get(entry, "fields", %{})
        given = Map.get(node, "fields")

        if is_map(given) do
          field_errors(given, specs, ctx, node_id, at) ++
            required_errors(given, specs, node_id, at) ++
            group_errors(given, specs, node_id, at)
        else
          [
            error(
              :invalid_tax_fields,
              "fields deve ser um objeto campo => valor.",
              node_id,
              at <> ".fields"
            )
          ]
        end

      _ ->
        [
          error(
            :unknown_tax_code,
            "O #{String.upcase(tax)} não tem o #{String.upcase(code_key)} #{String.slice(code, 0, 10)} no catálogo.",
            node_id,
            at <> "." <> code_key
          )
        ] ++ fields_errors(node, ctx, at)
    end
  end

  defp field_errors(given, specs, ctx, node_id, at) do
    Enum.flat_map(given, fn {name, value} ->
      field_at = at <> ".fields." <> String.slice(to_string(name), 0, 40)

      case Map.fetch(specs, name) do
        {:ok, spec} ->
          Value.validate(value, ctx, node_id, field_at) ++
            static_check(spec, value, name, node_id, field_at)

        :error ->
          [
            error(
              :tax_field_not_allowed,
              "O campo #{name} não é permitido para este CST/CSOSN.",
              node_id,
              field_at
            )
          ]
      end
    end)
  end

  defp required_errors(given, specs, node_id, at) do
    for {name, %{"required" => true}} <- specs, not is_map_key(given, name) do
      error(
        :tax_field_required,
        "O campo #{name} é obrigatório para este CST/CSOSN.",
        node_id,
        at <> ".fields." <> name
      )
    end
  end

  defp group_errors(given, specs, node_id, at) do
    members = specs |> Enum.filter(fn {_name, spec} -> is_binary(spec["group"]) end)
    present = for {name, spec} <- members, is_map_key(given, name), uniq: true, do: spec["group"]

    incomplete =
      for group <- Enum.sort(present),
          missing = missing_in_group(members, group, given),
          missing != [] do
        error(
          :tax_group_incomplete,
          "O grupo #{group} só vale completo: informe também #{Enum.join(missing, ", ")}.",
          node_id,
          at <> ".fields"
        )
      end

    needs =
      for group <- Enum.sort(present),
          parent = parent_group(members, group),
          parent not in present do
        error(
          :tax_group_requires,
          "O grupo #{group} só vale junto com o grupo #{parent}: informe os campos de #{parent}.",
          node_id,
          at <> ".fields"
        )
      end

    incomplete ++ needs
  end

  defp missing_in_group(members, group, given) do
    Enum.sort(
      for {name, spec} <- members,
          spec["group"] == group,
          spec["group_optional"] != true,
          not is_map_key(given, name),
          do: name
    )
  end

  defp parent_group(members, group) do
    Enum.find_value(members, fn {_name, spec} ->
      if spec["group"] == group and is_binary(spec["requires"]), do: spec["requires"]
    end)
  end

  # still validates the values of the fields when the code could not be checked
  defp fields_errors(node, ctx, at) do
    case Map.get(node, "fields") do
      %{} = fields ->
        Enum.flat_map(fields, fn {name, value} ->
          Value.validate(
            value,
            ctx,
            node["id"],
            at <> ".fields." <> String.slice(to_string(name), 0, 40)
          )
        end)

      _ ->
        []
    end
  end

  # Literal values can be checked without running anything.
  defp static_check(spec, %{} = value, name, node_id, at) when map_size(value) == 1 do
    if literal?(value) do
      {:ok, resolved} = Value.resolve(value, %{}, :float)

      case coerce(spec, resolved, :float) do
        {:ok, _} ->
          []

        :error ->
          [error(:tax_field_invalid_value, "Valor inválido para o campo #{name}.", node_id, at)]
      end
    else
      []
    end
  end

  defp static_check(_spec, _value, _name, _node_id, _at), do: []

  defp literal?(value), do: is_map_key(value, "text") or is_map_key(value, "number")

  @doc """
  Coerces a resolved value to the field type and checks `values`. Used when the node runs.
  """
  @spec coerce(map(), term(), :float | :string | :decimal) :: {:ok, term()} | :error
  def coerce(spec, value, output) do
    with {:ok, coerced} <- coerce_type(Map.get(spec, "type", "string"), value, output),
         true <- allowed?(Map.get(spec, "values"), coerced) do
      {:ok, coerced}
    else
      _ -> :error
    end
  end

  defp coerce_type("integer", value, _output) do
    with {:ok, decimal} <- Number.to_decimal(value),
         true <- Number.integral?(decimal) do
      {:ok, Decimal.to_integer(decimal)}
    else
      _ -> :error
    end
  end

  defp coerce_type("decimal", value, output) do
    with {:ok, decimal} <- Number.to_decimal(value), do: {:ok, Number.output(decimal, output)}
  end

  defp coerce_type(_string, value, _output), do: Number.to_text(value)

  defp allowed?(nil, _value), do: true

  defp allowed?(values, value) when is_list(values),
    do: Enum.any?(values, &Compare.eq?(value, &1))

  defp allowed?(_, _), do: true

  defp error(code, message, node_id, path),
    do: Error.new(code, message, node_id: node_id, path: path)
end

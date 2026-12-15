defmodule FiscalFlow.PathCheck do
  @moduledoc false
  # Validation of a path string found in a definition.

  alias FiscalFlow.{Error, Path}

  @spec validate(term(), map(), String.t() | nil, String.t(), :read | :wildcard | :write) :: [
          Error.t()
        ]
  def validate(path, ctx, node_id, at, mode) do
    case Path.parse(path) do
      :error ->
        [error(:invalid_path, "Caminho inválido.", node_id, at, shown(path))]

      {:ok, segments} ->
        check(segments, path, ctx, node_id, at, mode)
    end
  end

  defp check(segments, path, ctx, node_id, at, mode) do
    cond do
      Path.wildcard?(segments) and mode != :wildcard ->
        [
          error(
            :wildcard_not_allowed,
            "O caminho com [] só pode ser usado em condições.",
            node_id,
            at,
            path
          )
        ]

      Path.wildcard?(segments) and Enum.count(segments, &(&1 == :each)) > 2 ->
        [error(:invalid_path, "Caminho com [] demais.", node_id, at, path)]

      true ->
        classify(segments, path, ctx, node_id, at, mode)
    end
  end

  defp classify(segments, path, ctx, node_id, at, mode) do
    case Path.classify(segments, ctx.scope, ctx.readonly) do
      {:ok, :readonly} when mode == :write ->
        [
          error(
            :readonly_path,
            "O caminho #{path} é somente leitura e não pode ser alterado.",
            node_id,
            at,
            path
          )
        ]

      {:ok, _} ->
        []

      {:error, :path_scope} ->
        [
          error(
            :path_scope,
            "item. e document. só existem dentro de um subfluxo por item (for_each_item).",
            node_id,
            at,
            path
          )
        ]

      {:error, :ambiguous_path} ->
        [
          error(
            :ambiguous_path,
            "Dentro de um subfluxo por item, use o prefixo item., document. ou company. (caminho: #{path}).",
            node_id,
            at,
            path
          )
        ]

      {:error, :invalid_path} ->
        [error(:invalid_path, "Caminho inválido: #{path}.", node_id, at, path)]
    end
  end

  defp shown(path) when is_binary(path), do: String.slice(path, 0, 80)
  defp shown(_), do: nil

  defp error(code, message, node_id, at, path) do
    Error.new(code, message, node_id: node_id, path: path || at)
  end
end

defmodule FiscalFlow.Template do
  @moduledoc false
  # `{{path}}` interpolation for e-mail subjects and bodies.

  alias FiscalFlow.{Error, Number, Path, PathCheck}

  @placeholder ~r/\{\{\s*([^{}]*?)\s*\}\}/

  @spec validate(term(), map(), String.t() | nil, String.t()) :: [Error.t()]
  def validate(text, ctx, node_id, at) when is_binary(text) do
    leftover = Regex.replace(@placeholder, text, "")

    stray =
      if String.contains?(leftover, ["{{", "}}"]),
        do: [
          Error.new(:invalid_template, "Variável {{...}} mal formada no texto.",
            node_id: node_id,
            path: at
          )
        ],
        else: []

    paths =
      @placeholder
      |> Regex.scan(text, capture: :all_but_first)
      |> Enum.flat_map(fn [path] -> PathCheck.validate(path, ctx, node_id, at, :read) end)

    stray ++ paths
  end

  def validate(_text, _ctx, node_id, at),
    do: [Error.new(:invalid_template, "O texto deve ser uma string.", node_id: node_id, path: at)]

  @doc "Missing or null paths render as an empty string."
  @spec render(String.t(), map()) :: {:ok, String.t()} | {:error, Error.t()}
  def render(text, scope) do
    paths =
      @placeholder |> Regex.scan(text, capture: :all_but_first) |> Enum.map(&hd/1) |> Enum.uniq()

    with {:ok, values} <- resolve_all(paths, scope) do
      # one pass: text coming from the payload is never interpolated again
      {:ok, Regex.replace(@placeholder, text, fn _whole, path -> Map.fetch!(values, path) end)}
    end
  end

  defp resolve_all(paths, scope) do
    Enum.reduce_while(paths, {:ok, %{}}, fn path, {:ok, acc} ->
      case replacement(path, scope) do
        {:ok, rendered} -> {:cont, {:ok, Map.put(acc, path, rendered)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp replacement(path, scope) do
    {:ok, segments} = Path.parse(path)

    case Path.fetch(segments, scope) do
      {:ok, value} ->
        case Number.to_text(value) do
          {:ok, text} ->
            {:ok, text}

          :error ->
            {:error,
             Error.new(:invalid_template_value, "O caminho #{path} não é um valor simples.",
               path: path
             )}
        end

      :missing ->
        {:ok, ""}
    end
  end
end

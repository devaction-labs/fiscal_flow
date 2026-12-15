defmodule FiscalFlow.Path do
  @moduledoc """
  Dotted paths over a payload (a map with string keys, nested maps and lists).

  `recipient.address.state` walks maps. A numeric segment indexes a list (`items.0.ncm`).
  `[]` after a segment (`items[].ncm`) fans out over every element of a list; it is only
  accepted where a condition asks for it.

  Inside `for_each_item`, `item.x` is `items.<current>.x` and `document.x` is the payload
  itself. Roots listed in the `:context` option (`company` by default) are read-only.
  """

  @type segment :: String.t() | :each
  @type t :: [segment()]

  @segment ~r/\A[A-Za-z0-9_\-]+\z/

  @doc """
  Parses a path string.

      iex> FiscalFlow.Path.parse("items[].ncm")
      {:ok, ["items", :each, "ncm"]}

      iex> FiscalFlow.Path.parse("a..b")
      :error
  """
  @spec parse(term()) :: {:ok, t()} | :error
  def parse(path) when is_binary(path) and byte_size(path) in 1..256 do
    path
    |> String.split(".")
    |> Enum.reduce_while({:ok, []}, fn part, {:ok, acc} ->
      case parse_part(part) do
        {:ok, segments} -> {:cont, {:ok, acc ++ segments}}
        :error -> {:halt, :error}
      end
    end)
  end

  def parse(_), do: :error

  defp parse_part(part) do
    {name, wildcard?} =
      if String.ends_with?(part, "[]"),
        do: {binary_part(part, 0, byte_size(part) - 2), true},
        else: {part, false}

    cond do
      not Regex.match?(@segment, name) -> :error
      wildcard? -> {:ok, [name, :each]}
      true -> {:ok, [name]}
    end
  end

  @doc "Whether the path contains a `[]` wildcard."
  @spec wildcard?(t()) :: boolean()
  def wildcard?(segments), do: :each in segments

  @doc "Renders segments back to a string."
  @spec to_string(t()) :: String.t()
  def to_string(segments) do
    Enum.reduce(segments, "", fn
      :each, acc -> acc <> "[]"
      segment, "" -> segment
      segment, acc -> acc <> "." <> segment
    end)
  end

  @doc """
  Where a path points, given the scope (`:document` or `:item`) and the read-only roots.

  Returns `{:ok, kind}` with kind `:payload`, `:item`, `:document` or `:readonly`,
  or `{:error, code}`.
  """
  @spec classify(t(), :document | :item, [String.t()]) ::
          {:ok, :payload | :item | :document | :readonly} | {:error, atom()}
  def classify([root | rest], scope, readonly) do
    cond do
      root in readonly -> if rest == [], do: {:error, :invalid_path}, else: {:ok, :readonly}
      root in ["item", "document"] -> classify_scoped(root, rest, scope)
      scope == :item -> {:error, :ambiguous_path}
      true -> {:ok, :payload}
    end
  end

  def classify([], _scope, _readonly), do: {:error, :invalid_path}

  defp classify_scoped(_root, _rest, :document), do: {:error, :path_scope}
  defp classify_scoped(_root, [], :item), do: {:error, :invalid_path}
  defp classify_scoped("item", _rest, :item), do: {:ok, :item}
  defp classify_scoped("document", _rest, :item), do: {:ok, :document}

  @doc """
  Reads a path. Returns the list of values found, one per element for `[]` paths.
  Each entry is `{:ok, value}` or `:missing`.
  """
  @spec read(t(), %{payload: map(), context: map(), item_index: non_neg_integer() | nil}) ::
          [{:ok, term()} | :missing]
  def read(segments, scope) do
    case concrete(segments, scope) do
      {:context, [root | rest]} ->
        scope.context |> Map.get(root) |> fetch_all(rest)

      {:payload, segs} ->
        fetch_all(scope.payload, segs)
    end
  end

  @doc "Reads a path that has no `[]`."
  @spec fetch(t(), map()) :: {:ok, term()} | :missing
  def fetch(segments, scope) do
    case read(segments, scope) do
      [result] -> result
      _ -> :missing
    end
  end

  @doc """
  The concrete location of a path: `{:payload, segments}` (with `item.` rewritten to
  `items.<index>.` and `document.` dropped) or `{:context, segments}`.
  """
  @spec concrete(t(), map()) :: {:payload | :context, t()}
  def concrete(["item" | rest], %{item_index: index}) when is_integer(index),
    do: {:payload, ["items", Integer.to_string(index) | rest]}

  def concrete(["document" | rest], %{item_index: index}) when is_integer(index),
    do: {:payload, rest}

  def concrete([root | _] = segments, %{context: context}) do
    if is_map_key(context, root), do: {:context, segments}, else: {:payload, segments}
  end

  def concrete(segments, _scope), do: {:payload, segments}

  defp fetch_all(data, []), do: [{:ok, data}]
  defp fetch_all(nil, _), do: [:missing]

  defp fetch_all(data, [:each | rest]) do
    case data do
      list when is_list(list) -> Enum.flat_map(list, &fetch_all(&1, rest))
      _ -> []
    end
  end

  defp fetch_all(data, [segment | rest]) when is_map(data) do
    case Map.fetch(data, segment) do
      {:ok, child} -> fetch_all(child, rest)
      :error -> [:missing]
    end
  end

  defp fetch_all(data, [segment | rest]) when is_list(data) do
    case index(segment) do
      {:ok, i} when i < length(data) -> fetch_all(Enum.at(data, i), rest)
      _ -> [:missing]
    end
  end

  defp fetch_all(_, _), do: [:missing]

  defp index(segment) do
    case Integer.parse(segment) do
      {i, ""} when i >= 0 -> {:ok, i}
      _ -> :error
    end
  end

  @doc """
  Writes `value` at the path, creating intermediate maps. Never creates list slots.
  """
  @spec put(term(), [String.t()], term()) :: {:ok, term()} | {:error, atom()}
  def put(_data, [], value), do: {:ok, value}

  def put(data, [segment | rest], value) when is_map(data) do
    child = Map.get(data, segment)

    with {:ok, new_child} <- put(child, rest, value, segment_next(rest)) do
      {:ok, Map.put(data, segment, new_child)}
    end
  end

  def put(data, [segment | rest], value) when is_list(data) do
    case index(segment) do
      {:ok, i} when i < length(data) ->
        with {:ok, new_child} <- put(Enum.at(data, i), rest, value, segment_next(rest)) do
          {:ok, List.replace_at(data, i, new_child)}
        end

      {:ok, _} ->
        {:error, :list_index_out_of_range}

      :error ->
        {:error, :path_type_conflict}
    end
  end

  def put(_data, _segments, _value), do: {:error, :path_type_conflict}

  # An absent (or null) intermediate becomes a map, unless the next segment is an index.
  defp put(nil, [], value, _next), do: {:ok, value}

  defp put(nil, rest, value, _next) do
    case index(hd(rest)) do
      {:ok, _} -> {:error, :list_index_out_of_range}
      :error -> put(%{}, rest, value)
    end
  end

  defp put(child, rest, value, _next), do: put(child, rest, value)

  defp segment_next(rest), do: List.first(rest)

  @doc """
  Removes the key at the path. `{:ok, data, removed?}`; a path that does not exist is not an
  error. Removing a list element is refused.
  """
  @spec delete(term(), [String.t()]) :: {:ok, term(), boolean()} | {:error, atom()}
  def delete(data, [segment]) when is_map(data) do
    {:ok, Map.delete(data, segment), Map.has_key?(data, segment)}
  end

  def delete(data, [segment | rest]) when is_map(data) do
    case Map.fetch(data, segment) do
      {:ok, child} when is_map(child) or is_list(child) ->
        with {:ok, new_child, removed?} <- delete(child, rest) do
          {:ok, Map.put(data, segment, new_child), removed?}
        end

      _ ->
        {:ok, data, false}
    end
  end

  def delete(data, [segment | rest]) when is_list(data) do
    case {index(segment), rest} do
      {{:ok, _}, []} -> {:error, :unset_list_index}
      {{:ok, i}, _} when i < length(data) -> delete_in_slot(data, i, rest)
      _ -> {:ok, data, false}
    end
  end

  def delete(data, _), do: {:ok, data, false}

  defp delete_in_slot(data, i, rest) do
    child = Enum.at(data, i)

    if is_map(child) or is_list(child) do
      with {:ok, new_child, removed?} <- delete(child, rest) do
        {:ok, List.replace_at(data, i, new_child), removed?}
      end
    else
      {:ok, data, false}
    end
  end
end

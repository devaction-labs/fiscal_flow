defmodule FiscalFlow.FlowHelpers do
  @moduledoc false

  @doc "A main definition whose trigger always matches (`id present`)."
  def flow(steps, extra \\ %{}) do
    Map.merge(
      %{
        "schema_version" => 1,
        "trigger" => %{
          "event" => "nfe.issue",
          "conditions" => %{"all" => [%{"path" => "id", "op" => "present"}]}
        },
        "steps" => steps
      },
      extra
    )
  end

  def subflow(steps), do: %{"schema_version" => 1, "steps" => steps}

  def finish(id \\ "fin"), do: %{"id" => id, "type" => "finish"}

  def set(id, path, value), do: %{"id" => id, "type" => "set", "path" => path, "value" => value}

  def text(value), do: %{"text" => value}

  def codes({:error, errors}) when is_list(errors), do: Enum.map(errors, & &1.code)
  def codes(:ok), do: []
end

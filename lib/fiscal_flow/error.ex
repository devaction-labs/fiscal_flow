defmodule FiscalFlow.Error do
  @moduledoc """
  An error found while validating or running a flow.

    * `code` - stable atom, safe to match on and to expose in an API.
    * `message` - text for the end user, in Brazilian Portuguese.
    * `node_id` - id of the node the error belongs to, when there is one.
    * `path` - the path the error refers to: a payload path (`"items.0.ncm"`) or a
      location in the definition (`"trigger.conditions"`), when there is one.
    * `flow` - key of the sub-flow the node lives in; `nil` for the main definition.
  """

  @enforce_keys [:code, :message]
  defstruct [:code, :message, :node_id, :path, :flow]

  @type t :: %__MODULE__{
          code: atom(),
          message: String.t(),
          node_id: String.t() | nil,
          path: String.t() | nil,
          flow: String.t() | nil
        }

  @doc false
  @spec new(atom(), String.t(), keyword()) :: t()
  def new(code, message, opts \\ []) do
    %__MODULE__{
      code: code,
      message: message,
      node_id: Keyword.get(opts, :node_id),
      path: Keyword.get(opts, :path),
      flow: Keyword.get(opts, :flow)
    }
  end

  @doc false
  @spec put_location(t(), keyword()) :: t()
  def put_location(%__MODULE__{} = error, opts) do
    %{
      error
      | node_id: error.node_id || Keyword.get(opts, :node_id),
        flow: error.flow || Keyword.get(opts, :flow)
    }
  end
end

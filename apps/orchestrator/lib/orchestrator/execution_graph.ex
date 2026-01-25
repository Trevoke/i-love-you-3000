defmodule Orchestrator.ExecutionGraph do
  @moduledoc """
  Dynamic execution graph that grows during pipeline runs.

  Separates template (starting shape from dag.json) from execution
  (what actually happens). Each node execution creates an ExecutionNode
  with a UUID. Failures can trigger graph expansion with recovery nodes.
  """

  defmodule Node do
    @moduledoc """
    A concrete execution node in the graph.
    """
    defstruct [
      :id,           # UUID: "exec-a1b2c3d4"
      :node_type,    # "write-plan", "create-beads", "image-builder"
      :agent_config, # which agent config to use
      :status,       # :pending | :running | :completed | :failed
      :container_id, # "agent-xyz" when spawned
      :started_at,
      :completed_at,
      :output,       # captured output map
      :error         # error info if failed
    ]

    @type t :: %__MODULE__{
            id: String.t(),
            node_type: String.t(),
            agent_config: String.t() | nil,
            status: :pending | :running | :completed | :failed,
            container_id: String.t() | nil,
            started_at: DateTime.t() | nil,
            completed_at: DateTime.t() | nil,
            output: map() | nil,
            error: term() | nil
          }
  end

  defmodule Edge do
    @moduledoc """
    An edge connecting two execution nodes.
    """
    defstruct [
      :from,       # UUID of source node
      :to,         # UUID of target node
      fan_out: false
    ]

    @type t :: %__MODULE__{
            from: String.t(),
            to: String.t() | nil,
            fan_out: boolean()
          }
  end
end

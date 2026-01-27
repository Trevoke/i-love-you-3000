defmodule OrchestratorWebWeb.Components.ParallelGroupPanelTest do
  use OrchestratorWebWeb.ConnCase, async: true
  import Phoenix.LiveViewTest

  alias Orchestrator.ParallelGroup

  describe "render/1" do
    test "renders group header with stats" do
      group = ParallelGroup.new("bead-processing", "worker", "finish-dev", 3)
      |> ParallelGroup.add_units([
        %{id: "u1", data: %{}},
        %{id: "u2", data: %{}},
        %{id: "u3", data: %{}}
      ])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.start_unit("u2", "c2")

      html = render_component(&OrchestratorWebWeb.Components.ParallelGroupPanel.render/1,
        group: group,
        expanded: true,
        nodes: ["worker", "code-review", "finish-dev"]
      )

      assert html =~ "bead-processing"
      assert html =~ "2/3"  # active/max
      assert html =~ "0/3"  # done/total
    end

    test "renders nodes with active units" do
      group = ParallelGroup.new("pg", "worker", "finish", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")

      html = render_component(&OrchestratorWebWeb.Components.ParallelGroupPanel.render/1,
        group: group,
        expanded: true,
        nodes: ["worker", "finish"]
      )

      assert html =~ "worker"
      assert html =~ "u1"
      assert html =~ "running"
    end

    test "shows queued count for nodes with pending units" do
      group = ParallelGroup.new("pg", "worker", "finish", 1)
      |> ParallelGroup.add_units([
        %{id: "u1", data: %{}},
        %{id: "u2", data: %{}},
        %{id: "u3", data: %{}}
      ])
      |> ParallelGroup.start_unit("u1", "c1")

      html = render_component(&OrchestratorWebWeb.Components.ParallelGroupPanel.render/1,
        group: group,
        expanded: true,
        nodes: ["worker", "finish"]
      )

      assert html =~ "2 queued"
    end

    test "shows failed units with error indicator" do
      group = ParallelGroup.new("pg", "worker", "finish", 2)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")
      |> ParallelGroup.fail_unit("u1", "timeout")

      html = render_component(&OrchestratorWebWeb.Components.ParallelGroupPanel.render/1,
        group: group,
        expanded: true,
        nodes: ["worker", "finish"]
      )

      assert html =~ "failed"
      assert html =~ "u1"
    end

    test "collapsed view shows summary only" do
      group = ParallelGroup.new("pg", "worker", "finish", 3)
      |> ParallelGroup.add_units([%{id: "u1", data: %{}}, %{id: "u2", data: %{}}])
      |> ParallelGroup.start_unit("u1", "c1")

      html = render_component(&OrchestratorWebWeb.Components.ParallelGroupPanel.render/1,
        group: group,
        expanded: false,
        nodes: ["worker", "finish"]
      )

      assert html =~ "1/3"  # concurrency
      refute html =~ "u1"   # no unit details
    end
  end
end

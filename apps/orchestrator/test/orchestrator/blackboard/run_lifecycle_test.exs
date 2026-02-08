defmodule Orchestrator.Blackboard.RunLifecycleTest do
  use ExUnit.Case, async: true

  alias Orchestrator.Blackboard
  alias Orchestrator.Blackboard.Store

  setup do
    dir = Path.join(System.tmp_dir!(), "run_lifecycle_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    {:ok, bb} = Blackboard.start_link(
      project_id: "test-project",
      project_path: dir,
      pubsub: nil
    )

    on_exit(fn -> File.rm_rf!(dir) end)
    %{bb: bb, project_path: dir}
  end

  test "promote_run copies run entries to project scope", %{bb: bb, project_path: dir} do
    run_id = "run-test-promote"

    # Set the active run
    Blackboard.set_run(bb, run_id)

    # Create a run-scoped entry via the store directly (simulating agent writes)
    entry = Orchestrator.Blackboard.Entry.new_fact(%{
      key: "discovered_pattern",
      value: "Use contexts for boundaries",
      category: :architecture,
      source: "agent:worker-1",
      scope: :run,
      run_id: run_id
    })
    Store.save_entry(dir, run_id, entry)

    # Promote
    :ok = Blackboard.promote_run(bb, run_id)

    # Verify entry is now in project scope
    project_entries = Store.list_entries(dir, nil)
    assert Enum.any?(project_entries, fn e -> e.key == "discovered_pattern" end)
  end

  test "promotion upserts facts by key", %{bb: bb, project_path: dir} do
    # Create an existing project fact
    {:ok, _} = Blackboard.post(bb, %{type: :fact, key: "http_client", value: "HTTPoison", category: :dependency, source: "human"})

    run_id = "run-test-upsert"
    Blackboard.set_run(bb, run_id)

    # Run entry with same key but different value
    entry = Orchestrator.Blackboard.Entry.new_fact(%{
      key: "http_client",
      value: "Req",
      category: :dependency,
      source: "agent:worker-1",
      scope: :run,
      run_id: run_id
    })
    Store.save_entry(dir, run_id, entry)

    :ok = Blackboard.promote_run(bb, run_id)

    # Project fact should now have the run's value
    {:ok, fact} = Store.find_fact_by_key(dir, nil, "http_client")
    assert fact.value == "Req"
  end
end

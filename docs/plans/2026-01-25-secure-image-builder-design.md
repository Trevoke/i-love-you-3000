# Secure Image Builder Design

## Implementation Status

**Status:** Implemented
**Branch:** feature/secure-image-builder
**Date:** 2026-01-25

### Key Commits
- Removed docker.sock mount from image builder
- Added manifest.json verification flow
- Expanded context collection with agent configs and package manifests
- Integration tests verifying the full flow

## Overview

Refactor the image-builder flow so sandboxed agents never need Docker socket access. The agent writes files (Dockerfile, manifest), the orchestrator handles all Docker operations and feeds results back.

## Problem

The current implementation mounts `/var/run/docker.sock` into sandbox containers, granting agents root-level host access. This is a significant security risk - an agent with socket access can escape the sandbox entirely.

## Solution

The agent only needs to write files. The orchestrator (running on the host) handles:
- Running `docker build`
- Running verification containers
- Feeding errors back to the agent

This is already partially implemented - `ImageManager.build_project_image` runs `docker build` from the orchestrator. We just need to:
1. Remove the unnecessary socket mount
2. Add a verification step
3. Improve context collection for smarter first-pass analysis

## Architecture

```
┌─────────────────────────────────────────────────────────┐
│                    Image Builder Loop                    │
└─────────────────────────────────────────────────────────┘

  Context Collection
         │
         ▼
  ┌─────────────┐
  │ Agent Pass  │◄──────────────────────────────┐
  │             │                               │
  │ - Analyzes context                          │
  │ - Writes Dockerfile                         │
  │ - Outputs manifest.json                     │
  └──────┬──────┘                               │
         │                                      │
         ▼                                      │
  ┌─────────────┐                               │
  │ Docker Build│ (orchestrator, not agent)     │
  └──────┬──────┘                               │
         │                                      │
    ┌────┴────┐                                 │
    │ Failed? │───yes──► Build error ───────────┤
    └────┬────┘          feedback               │
         │ no                                   │
         ▼                                      │
  ┌─────────────┐                               │
  │ Verify Tools│ (orchestrator runs container) │
  │ from manifest                               │
  └──────┬──────┘                               │
         │                                      │
    ┌────┴────┐                                 │
    │ Failed? │───yes──► Verification ──────────┘
    └────┬────┘          failures feedback
         │ no
         ▼
     Image Ready
```

## Manifest Format

Agent outputs `.i-love-you-3000/manifest.json`:

```json
{
  "tools": [
    {"name": "bd", "verify": "bd --version"},
    {"name": "node", "verify": "node --version"},
    {"name": "cargo", "verify": "cargo --version"}
  ]
}
```

## Context Collection

The agent receives rich context to infer all tools upfront, minimizing rebuild iterations.

**Already collected:**
- `CLAUDE.md` - project description
- `AGENTS.md` - agent instructions
- `requirements.txt` - explicit dependencies
- Hooks config and scripts

**To add:**
- Implementation plan (if pipeline was triggered by a plan)
- Agent configs (all `.i-love-you-3000/agents/*.json` files)
- Package manifests (`package.json`, `mix.exs`, `Cargo.toml`, `pyproject.toml`, `go.mod`, etc.)
- Trigger context (what tool was missing, which task reported it)

## Agent Prompt

```
You are an image builder agent. Analyze this project and create a Dockerfile
that includes ALL tools needed to run the described tasks.

## Project Context
[CLAUDE.md, AGENTS.md]

## Implementation Plan
[The plan if available]

## Package Manifests
[Detected dependency files]

## Agent Configurations
[All agent configs - their skills reveal tool needs]

## Previous Feedback (if any)
[Build errors or verification failures from last attempt]

## Instructions
1. Analyze all inputs to identify ALL required tools
2. Write Dockerfile to .i-love-you-3000/Dockerfile
3. Write manifest.json listing each tool and its verify command
4. Exit when done

DO NOT attempt to build or test the image - the orchestrator handles that.
```

## Verification Implementation

```elixir
def verify_image(image_name, project_path) do
  manifest_path = Path.join([project_path, ".i-love-you-3000", "manifest.json"])

  case read_manifest(manifest_path) do
    {:ok, %{"tools" => tools}} ->
      failures =
        tools
        |> Enum.map(&verify_tool(image_name, &1))
        |> Enum.filter(&match?({:error, _}, &1))

      case failures do
        [] -> :ok
        _ -> {:error, {:verification_failed, failures}}
      end

    {:error, :not_found} ->
      # No manifest = nothing to verify, trust the build
      :ok
  end
end

defp verify_tool(image_name, %{"name" => name, "verify" => command}) do
  case System.cmd("docker", [
    "run", "--rm", image_name,
    "sh", "-c", command
  ], stderr_to_stdout: true) do
    {_output, 0} -> :ok
    {output, _} -> {:error, {name, command, output}}
  end
end
```

## Failure Feedback Format

```
## Verification Failures

The image built successfully but these tools failed verification:

- bd: Command `bd --version` failed:
  sh: bd: not found

- cargo: Command `cargo --version` failed:
  error: rustup not in PATH
```

## Files to Modify

| File | Change |
|------|--------|
| `sandbox_supervisor.ex` | Remove docker.sock mount, update prompt to remove "Build the image" step |
| `project_image_builder.ex` | Expand `gather_context`, add `verify_image/2`, update loop to include verification |

No new files needed.

## Security Improvement

- **Before:** Agent has root-level host access via docker.sock
- **After:** Agent can only write files in its workspace

## Handles Both Cases

- **Cold start:** Rich context lets agent add many tools at once; verification catches mistakes in one batch
- **Incremental:** Worker discovers new tool needed months later; same loop adds it

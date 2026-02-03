# Bugfix: prep-image Not Triggering Docker Build

**Date:** 2026-02-03
**Issue:** prep-image agents write Dockerfiles but the orchestrator never builds them

## Problem

When a pipeline runs with a `prep-image` node:
1. The prep-image agent successfully writes `.ilyk3k/Dockerfile` and `.ilyk3k/manifest.json`
2. The agent exits with success status
3. **Nothing builds the Docker image**
4. Subsequent worker nodes fail with "missing_tool" errors (e.g., "elixir not found")

### Example

In zllmkasten project:
- prep-image wrote a Dockerfile with Elixir 1.17.3
- Image was never built → no `orchestrator-agent-zllmkasten` image created
- Workers tried to use default `orchestrator-agent` (which has no Elixir)
- All workers failed immediately with missing tool errors

## Root Cause

`PipelineExecutor.handle_unit_completion/4` had no logic to detect prep-image completion and trigger image building.

The old async rebuild code (removed in commit 1d0322e) handled image building for **recovery** (when a worker discovered missing tools), but there was no code to handle **proactive** building after prep-image.

## Solution

Added `maybe_build_project_image/2` function that:
1. Detects when a `prep-image` unit completes successfully
2. Calls `ImageManager.build_project_image/3` to build the image
3. Calls `ProjectImageBuilder.verify_image/2` to verify tools from manifest
4. If build or verification fails, marks prep-image as failed with error details

### Code Changes

**File:** `apps/orchestrator/lib/orchestrator/pipeline_executor.ex`

1. Added aliases:
   ```elixir
   alias Orchestrator.Sandbox.ImageManager
   alias Orchestrator.ProjectImageBuilder
   ```

2. Added call in completion handler (line 853):
   ```elixir
   # Build project image after prep-image completes
   new_state = maybe_build_project_image(new_state, unit_id)
   ```

3. Added implementation (lines 1096-1145):
   ```elixir
   defp maybe_build_project_image(state, unit_id) do
     unit = Map.get(state.units, unit_id)

     if unit && unit.id == "prep-image" && unit.status == :completed do
       Logger.info("prep-image completed, building project Docker image")

       project_name = Path.basename(state.project_path)
       image_name = ImageManager.project_image_name(project_name)

       with :ok <- ImageManager.build_project_image(state.project_path, project_name),
            :ok <- ProjectImageBuilder.verify_image(image_name, state.project_path) do
         Logger.info("Project image '#{image_name}' built and verified successfully")
         state
       else
         # Error handling - marks prep-image as failed
       end
     else
       state
     end
   end
   ```

4. Added helper function to mark units failed post-completion:
   ```elixir
   defp mark_unit_failed(state, unit_id, error_msg)
   ```

## Tests Added

**File:** `apps/orchestrator/test/orchestrator/pipeline_executor_test.exs`

Added describe block "prep-image triggers Docker build" with 3 tests:

1. **Success path:** Verifies image build is triggered after prep-image completes
2. **Failure path:** Verifies prep-image is marked failed if Docker build fails
3. **Skip path:** Verifies regular units don't trigger image building

All tests pass. Full test suite: 71 tests, 0 failures.

## Verification Steps

To verify the fix works in zllmkasten:

1. Run a pipeline with prep-image node
2. After prep-image completes, check logs for:
   ```
   prep-image completed, building project Docker image
   Project image 'orchestrator-agent-zllmkasten' built and verified successfully
   ```
3. Verify image exists:
   ```bash
   docker images | grep zllmkasten
   ```
4. Subsequent workers should successfully use the project image

## Related Issues

- The image building happens **synchronously** during unit completion
- Build failures are treated as prep-image failures (not separate recovery flow)
- No retry logic in the executor - if build fails, user must fix Dockerfile and re-run
- Full retry loop exists in `ProjectImageBuilder.build_with_retry/4` but is not used here (that's for the dynamic image-builder spawned on missing_tool recovery)

## Future Improvements

Consider:
- Adding retry logic if build fails (currently fails immediately)
- Making image build async (currently blocks completion handler)
- Better error messages distinguishing Dockerfile syntax errors vs build system errors

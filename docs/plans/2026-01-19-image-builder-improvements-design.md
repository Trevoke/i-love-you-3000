# Image Builder Improvements Design

## Overview

Improve the project image builder to automatically discover and install required tools and runtimes, including dependencies needed by Claude hooks (Python, Emacs, etc.).

## Problem

The current image builder reads the implementation plan and guesses dependencies. It doesn't know about:
- Claude hooks configuration (e.g., `python3 .claude/hooks/validate_elisp_syntax.py`)
- What those hooks call internally (e.g., `emacs`)
- Project-specific runtimes (Emacs packages need `emacs`)

This leads to agents failing because required tools aren't in the container.

## Solution

### Data Flow

```
┌─────────────────────────────────────────────────────────────┐
│                    Image Builder Agent                       │
│                                                             │
│  Inputs:                                                    │
│  ├── .i-love-you-3000/requirements.txt (explicit deps)     │
│  ├── CLAUDE.md / AGENTS.md (project context)               │
│  ├── .claude/settings.json (hooks config)                  │
│  ├── .claude/hooks/* (hook script contents)                │
│  └── Previous error (missing_tool or build failure)        │
│                                                             │
│  Outputs:                                                   │
│  ├── .i-love-you-3000/Dockerfile                           │
│  └── Updated requirements.txt (if tools discovered)        │
└─────────────────────────────────────────────────────────────┘
```

### Failure & Retry Loop

```
                    ┌──────────────────┐
                    │ Build Image      │
                    └────────┬─────────┘
                             │
              ┌──────────────┴──────────────┐
              ▼                             ▼
         Build OK                    Build Failed
              │                             │
              ▼                             │
       ┌─────────────┐                      │
       │ Run Agent   │                      │
       └──────┬──────┘                      │
              │                             │
    ┌─────────┴─────────┐                   │
    ▼                   ▼                   │
 Success          missing_tool              │
    │              error                    │
    │                   │                   │
    ▼                   └───────┬───────────┘
  Done                          ▼
                    ┌───────────────────────┐
                    │ Image Builder Agent   │
                    │ - Update requirements │
                    │ - Fix Dockerfile      │
                    └───────────┬───────────┘
                                │
                                └────► (retry build)
```

Both build failures and runtime `missing_tool` errors feed back to the image builder agent, which fixes things and retries. Max retries prevents infinite loops.

### requirements.txt Format

Plain text, human-readable, LLM-interpretable:

```
# .i-love-you-3000/requirements.txt

# Explicit project requirements
emacs (for elisp syntax validation in hooks)
python3

# Auto-discovered (added by image builder after failures)
# prettier - needed by code formatting hook
```

No rigid schema. The image builder agent reads this as context, not as a strict spec. Comments help track why things were added. The agent is free to reorganize, deduplicate, or add notes when updating.

### Agent Fail-Fast Behavior

All worker agents get this added to their system prompt:

```
If a tool or command you need is not available (command not found,
module not installed, etc.), immediately stop and report the failure:

Write to your output file:
{
  "status": "failed",
  "error": "missing_tool",
  "tool": "<the missing tool/command>",
  "context": "<what you were trying to do>"
}

Then exit. The orchestrator will install the missing dependency and retry.
Do not attempt workarounds - fail fast so the environment can be fixed.
```

This gets injected by the orchestrator when spawning agents.

### Image Builder Agent Prompt

When invoked, the agent receives a context prompt:

```
You are a Docker image builder. Create a Dockerfile for this project.

## Project Context
<contents of CLAUDE.md>
<contents of AGENTS.md>

## Explicit Requirements
<contents of .i-love-you-3000/requirements.txt>

## Claude Hooks Config
<contents of .claude/settings.json, hooks section>

## Hook Scripts
<contents of each file in .claude/hooks/>

## Previous Error (if any)
<the build error or missing_tool report>

## Instructions
1. Analyze all inputs to identify required tools and runtimes
2. Write Dockerfile to .i-love-you-3000/Dockerfile (FROM orchestrator-agent)
3. If you discovered new dependencies from the error, update requirements.txt
4. Keep the image minimal - only what's needed
5. Exit when done
```

The orchestrator assembles this context from the various files before spawning the agent.

## Implementation Changes

### 1. Context Assembly (Orchestrator)

Modify `ProjectImageBuilder` to gather all context files:
- Read `CLAUDE.md` and `AGENTS.md` if they exist
- Read `.i-love-you-3000/requirements.txt` if it exists
- Read `.claude/settings.json` hooks section
- Read all files in `.claude/hooks/`
- Include previous error context

### 2. Agent System Prompt Injection

Modify `SandboxSupervisor.build_worker_prompt/2` to append the fail-fast instruction about reporting missing tools.

### 3. Missing Tool Detection (PipelineExecutor)

When an agent completes, check the output for `"error": "missing_tool"`. If found:
1. Pass the error to the image builder agent
2. Image builder updates requirements.txt and Dockerfile
3. Rebuild image
4. Retry the failed node

### 4. Seed requirements.txt

When seeding a new project, create an empty `.i-love-you-3000/requirements.txt` with a comment header explaining the format.

## Success Criteria

1. An Emacs package project with elisp validation hooks gets `emacs` and `python3` installed automatically
2. Missing tools discovered at runtime get added to requirements.txt and the image is rebuilt
3. The retry loop converges (doesn't loop forever)
4. requirements.txt serves as documentation of project dependencies

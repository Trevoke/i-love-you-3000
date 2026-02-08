#!/usr/bin/env python3
"""
Analyze redundant reads — cases where Claude reads the same file multiple
times within a session, or where the same file is read across sessions.

Also analyze subagent patterns: when the controller reads a file, then
dispatches a subagent that reads the same file.

This is the exact waste the blackboard can eliminate.
"""

import json
import re
from collections import Counter, defaultdict
from pathlib import Path

PROJECT_DIR = Path.home() / ".claude/projects/-home-stag-src-projects-i-love-you-3000"

def normalize_path(p):
    return p.replace("/home/stag/src/projects/i-love-you-3000/", "")

def extract_subagent_reads(task_prompt):
    """Extract file paths mentioned in subagent prompts (the controller already read these)."""
    paths = set()
    # Look for file paths in the prompt
    for match in re.findall(r'`([^`]*\.(?:ex|exs|json|md|yml))`', task_prompt):
        paths.add(normalize_path(match))
    return paths

def main():
    # Track reads per session
    session_reads = defaultdict(list)  # session -> [(timestamp_order, path)]
    # Track subagent dispatches where controller already had context
    subagent_context_passing = []
    # Track cross-session reads
    cross_session_reads = defaultdict(list)  # path -> [session_ids]

    for jsonl in sorted(PROJECT_DIR.glob("*.jsonl")):
        session = jsonl.stem
        order = 0
        controller_reads = set()  # files the controller has read this session

        records = []
        with open(jsonl) as f:
            for line in f:
                try:
                    records.append(json.loads(line.strip()))
                except json.JSONDecodeError:
                    continue

        for rec in records:
            if rec.get("type") != "assistant" or "message" not in rec:
                continue
            content = rec["message"].get("content", [])
            if not isinstance(content, list):
                continue

            for block in content:
                if block.get("type") != "tool_use":
                    continue

                if block["name"] == "Read":
                    path = normalize_path(block.get("input", {}).get("file_path", ""))
                    if path:
                        session_reads[session].append((order, path))
                        controller_reads.add(path)
                        cross_session_reads[path].append(session)
                        order += 1

                elif block["name"] == "Task":
                    prompt = block.get("input", {}).get("prompt", "")
                    subagent_type = block.get("input", {}).get("subagent_type", "")

                    # Find files mentioned in subagent prompt that controller already read
                    mentioned_paths = extract_subagent_reads(prompt)
                    overlap = mentioned_paths & controller_reads

                    if overlap:
                        subagent_context_passing.append({
                            "session": session,
                            "subagent_type": subagent_type,
                            "description": block.get("input", {}).get("description", ""),
                            "overlap_files": overlap,
                            "prompt_length": len(prompt),
                        })

    # Analysis 1: Duplicate reads within sessions
    print("# Redundant Context Analysis")
    print()
    print("## Within-Session Duplicate Reads")
    print()

    total_reads = 0
    duplicate_reads = 0
    dup_files = Counter()

    for session, reads in session_reads.items():
        seen = set()
        for _, path in reads:
            total_reads += 1
            if path in seen:
                duplicate_reads += 1
                dup_files[path] += 1
            seen.add(path)

    print(f"  Total file reads: {total_reads}")
    print(f"  Duplicate reads (same file in same session): {duplicate_reads} ({duplicate_reads/total_reads*100:.1f}%)")
    print()
    print(f"  Most re-read files within sessions:")
    for path, count in dup_files.most_common(15):
        print(f"    {count:3d}x re-read  {path}")
    print()

    # Analysis 2: Cross-session reads
    print("## Cross-Session File Access")
    print()
    print("  Files read in the most different sessions (knowledge everyone needs):")
    print()

    cross_counts = {path: len(set(sessions)) for path, sessions in cross_session_reads.items()}
    for path, count in sorted(cross_counts.items(), key=lambda x: -x[1])[:15]:
        print(f"    {count:2d} sessions  {path}")
    print()

    # Analysis 3: Subagent context passing
    print("## Controller-to-Subagent Context Duplication")
    print()
    print(f"  Total subagent dispatches with overlapping reads: {len(subagent_context_passing)}")
    print()

    if subagent_context_passing:
        # What files are most commonly passed in context?
        overlap_counter = Counter()
        for item in subagent_context_passing:
            for f in item["overlap_files"]:
                overlap_counter[f] += 1

        print(f"  Files most often shared between controller and subagent:")
        for path, count in overlap_counter.most_common(10):
            print(f"    {count:3d}x  {path}")
        print()

        # Prompt sizes — how much context is being passed?
        prompt_sizes = [item["prompt_length"] for item in subagent_context_passing]
        avg_size = sum(prompt_sizes) / len(prompt_sizes)
        print(f"  Average subagent prompt size: {avg_size:.0f} chars ({avg_size/4:.0f} tokens approx)")
        print(f"  Max: {max(prompt_sizes)} chars")
        print()

    # Analysis 4: "Knowledge hotspots" — files that are read for understanding, not editing
    print("## Knowledge Hotspots")
    print()
    print("  Files that are read disproportionately more than they're edited.")
    print("  These represent 'reference knowledge' that agents keep looking up.")
    print()

    # Count edits per file across all sessions
    edit_counts = Counter()
    for jsonl in sorted(PROJECT_DIR.glob("*.jsonl")):
        with open(jsonl) as f:
            for line in f:
                try:
                    rec = json.loads(line.strip())
                except json.JSONDecodeError:
                    continue
                if rec.get("type") != "assistant" or "message" not in rec:
                    continue
                content = rec["message"].get("content", [])
                if not isinstance(content, list):
                    continue
                for block in content:
                    if block.get("type") == "tool_use" and block["name"] in ("Edit", "Write"):
                        path = normalize_path(block.get("input", {}).get("file_path", ""))
                        if path:
                            edit_counts[path] += 1

    read_counts = Counter()
    for path, sessions in cross_session_reads.items():
        read_counts[path] = len(sessions)

    # Read/edit ratio
    hotspots = []
    for path, read_count in read_counts.items():
        edit_count = edit_counts.get(path, 0)
        if read_count >= 3:  # minimum read threshold
            ratio = read_count / max(edit_count, 1)
            hotspots.append((path, read_count, edit_count, ratio))

    hotspots.sort(key=lambda x: -x[3])  # sort by ratio

    print(f"  {'File':<70s} Reads  Edits  Ratio")
    print(f"  {'─'*70} {'─'*5}  {'─'*5}  {'─'*5}")
    for path, reads, edits, ratio in hotspots[:20]:
        marker = " <<< pure reference" if edits == 0 else ""
        print(f"  {path:<70s} {reads:5d}  {edits:5d}  {ratio:5.1f}{marker}")
    print()

    # Summary
    print("## Summary for Blackboard Design")
    print()
    print(f"  1. {duplicate_reads/total_reads*100:.0f}% of file reads are duplicates within the same session")
    print(f"     -> These represent 'I forgot' or 'I need to re-check' moments")
    print(f"  2. Top files are read across {max(cross_counts.values())} different sessions")
    print(f"     -> These are 'everyone needs to know this' files")
    print(f"  3. {len(subagent_context_passing)} subagent dispatches duplicate controller reads")
    print(f"     -> Blackboard could serve as shared context store")
    print(f"  4. Several files are read many times but rarely edited")
    print(f"     -> These are pure 'reference knowledge' — perfect for blackboard facts/notes")

if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""
Analyze Claude Code conversation transcripts to find patterns where Claude
reaches for codebase context — reading files, grepping, globbing — and
categorize WHY it does so.

We're looking for the "I need to understand something" moments that could
be served by a shared knowledge base (blackboard).
"""

import json
import sys
import os
import re
from collections import Counter, defaultdict
from pathlib import Path

PROJECT_DIR = Path.home() / ".claude/projects/-home-stag-src-projects-i-love-you-3000"

# Tools that represent "reaching for context"
CONTEXT_TOOLS = {"Read", "Grep", "Glob", "Task"}
# Tools that represent "modifying"
MODIFY_TOOLS = {"Edit", "Write", "Bash", "NotebookEdit"}

def extract_text_before_tool(content_blocks, tool_idx):
    """Get the text block(s) immediately preceding a tool_use block."""
    texts = []
    for i in range(tool_idx - 1, -1, -1):
        block = content_blocks[i]
        if block.get("type") == "text":
            texts.insert(0, block["text"])
        else:
            break
    return "\n".join(texts).strip()

def classify_context_reach(tool_name, tool_input, preceding_text, conversation_context):
    """
    Classify WHY Claude is reaching for context.
    Returns a category string.
    """
    text = preceding_text.lower()
    input_str = json.dumps(tool_input).lower()

    # Task subagent with explore type = broad codebase exploration
    if tool_name == "Task":
        subagent_type = tool_input.get("subagent_type", "")
        if subagent_type in ("Explore", "general-purpose"):
            prompt = tool_input.get("prompt", "").lower()
            if any(w in prompt for w in ["understand", "how does", "what is", "find", "search", "explore", "investigate"]):
                return "exploration:understand_codebase"
            elif any(w in prompt for w in ["implement", "write", "create", "add"]):
                return "delegation:implementation"
            elif any(w in prompt for w in ["review", "check", "verify", "validate"]):
                return "delegation:review"
            return "delegation:other"
        return "delegation:other"

    # Patterns in preceding text
    if any(p in text for p in ["let me read", "let me check", "let me look", "let me see", "i'll read", "i need to read", "let me understand"]):
        # Explicit "I need to check this"
        if any(p in text for p in ["before", "first", "understand"]):
            return "prereq:understand_before_acting"
        return "prereq:check_current_state"

    if any(p in text for p in ["what does", "how does", "how is", "where is", "where does"]):
        return "exploration:understand_codebase"

    if any(p in text for p in ["exist", "already", "current"]):
        return "prereq:check_current_state"

    if any(p in text for p in ["test", "spec", "verify"]):
        return "verification:check_tests"

    if any(p in text for p in ["pattern", "convention", "style", "how .* use", "approach"]):
        return "exploration:learn_patterns"

    if any(p in text for p in ["config", "setting", "environment"]):
        return "exploration:check_config"

    if any(p in text for p in ["depend", "import", "require", "module"]):
        return "exploration:check_dependencies"

    # By tool type
    if tool_name == "Grep":
        pattern = tool_input.get("pattern", "")
        if any(w in pattern.lower() for w in ["def ", "defmodule", "class ", "function"]):
            return "exploration:find_definition"
        return "exploration:search_codebase"

    if tool_name == "Glob":
        return "exploration:find_files"

    if tool_name == "Read":
        path = tool_input.get("file_path", "")
        if "test" in path:
            return "prereq:read_tests"
        if "config" in path:
            return "exploration:check_config"
        if any(ext in path for ext in [".md", ".txt", ".rst"]):
            return "prereq:read_docs"
        return "prereq:read_source"

    return "other"

def analyze_conversation(filepath):
    """Analyze a single conversation file."""
    records = []
    with open(filepath) as f:
        for line in f:
            try:
                records.append(json.loads(line.strip()))
            except json.JSONDecodeError:
                continue

    reaches = []
    context_window = []  # recent messages for context

    for rec in records:
        if rec.get("type") == "assistant" and "message" in rec:
            msg = rec["message"]
            content = msg.get("content", [])
            if not isinstance(content, list):
                continue

            for idx, block in enumerate(content):
                if block.get("type") == "tool_use" and block.get("name") in CONTEXT_TOOLS:
                    tool_name = block["name"]
                    tool_input = block.get("input", {})
                    preceding_text = extract_text_before_tool(content, idx)

                    category = classify_context_reach(
                        tool_name, tool_input, preceding_text, context_window
                    )

                    reaches.append({
                        "tool": tool_name,
                        "category": category,
                        "preceding_text": preceding_text[:200] if preceding_text else "",
                        "input_summary": summarize_input(tool_name, tool_input),
                        "session": filepath.stem,
                    })

            # Keep last few messages as context
            context_window.append(rec)
            if len(context_window) > 10:
                context_window.pop(0)

        elif rec.get("type") == "user":
            context_window.append(rec)
            if len(context_window) > 10:
                context_window.pop(0)

    return reaches

def summarize_input(tool_name, tool_input):
    if tool_name == "Read":
        return tool_input.get("file_path", "?")
    elif tool_name == "Grep":
        return f"pattern='{tool_input.get('pattern', '?')}' path={tool_input.get('path', '.')}"
    elif tool_name == "Glob":
        return f"pattern='{tool_input.get('pattern', '?')}'"
    elif tool_name == "Task":
        return f"type={tool_input.get('subagent_type', '?')} desc='{tool_input.get('description', '?')[:60]}'"
    return str(tool_input)[:100]

def analyze_sequences(all_reaches):
    """Find common sequences of context-reaching behavior."""
    # Group by session
    by_session = defaultdict(list)
    for r in all_reaches:
        by_session[r["session"]].append(r)

    # Find common 2-grams and 3-grams of categories
    bigrams = Counter()
    trigrams = Counter()

    for session, reaches in by_session.items():
        cats = [r["category"] for r in reaches]
        for i in range(len(cats) - 1):
            bigrams[(cats[i], cats[i+1])] += 1
        for i in range(len(cats) - 2):
            trigrams[(cats[i], cats[i+1], cats[i+2])] += 1

    return bigrams, trigrams

def main():
    all_reaches = []
    session_count = 0

    for jsonl in sorted(PROJECT_DIR.glob("*.jsonl")):
        reaches = analyze_conversation(jsonl)
        all_reaches.extend(reaches)
        session_count += 1

    print(f"# Context-Reaching Analysis")
    print(f"")
    print(f"Analyzed {session_count} conversations, found {len(all_reaches)} context-reaching moments")
    print()

    # Category breakdown
    cat_counts = Counter(r["category"] for r in all_reaches)
    print(f"## Category Breakdown")
    print()
    total = len(all_reaches)
    for cat, count in cat_counts.most_common():
        pct = count / total * 100
        print(f"  {cat:45s} {count:5d} ({pct:5.1f}%)")
    print()

    # Top-level category grouping
    top_level = Counter()
    for cat, count in cat_counts.items():
        top = cat.split(":")[0]
        top_level[top] += count

    print(f"## Top-Level Categories")
    print()
    for cat, count in top_level.most_common():
        pct = count / total * 100
        print(f"  {cat:25s} {count:5d} ({pct:5.1f}%)")
    print()

    # Tool breakdown
    tool_counts = Counter(r["tool"] for r in all_reaches)
    print(f"## Tool Usage")
    print()
    for tool, count in tool_counts.most_common():
        pct = count / total * 100
        print(f"  {tool:15s} {count:5d} ({pct:5.1f}%)")
    print()

    # Common sequences
    bigrams, trigrams = analyze_sequences(all_reaches)
    print(f"## Common Sequences (bigrams)")
    print()
    for (a, b), count in bigrams.most_common(15):
        print(f"  {a} -> {b}  ({count}x)")
    print()

    # Interesting: reads that preceded modifications
    # (these are the "check before act" patterns)
    print(f"## Sample 'Reaching for Context' Moments")
    print()

    # Show examples from each major category
    shown_cats = set()
    for r in all_reaches:
        cat = r["category"]
        if cat in shown_cats:
            continue
        if r["preceding_text"]:
            shown_cats.add(cat)
            print(f"### {cat}")
            print(f"  Tool: {r['tool']}")
            print(f"  Target: {r['input_summary'][:120]}")
            print(f"  Context: \"{r['preceding_text'][:150]}\"")
            print()
        if len(shown_cats) >= 12:
            break

    # Blackboard-relevant analysis
    print(f"## Blackboard Relevance")
    print()

    # These categories represent knowledge that could be cached in a blackboard
    cacheable = {
        "exploration:learn_patterns",
        "exploration:understand_codebase",
        "exploration:check_config",
        "exploration:check_dependencies",
        "exploration:find_definition",
        "prereq:understand_before_acting",
    }

    cacheable_count = sum(cat_counts.get(c, 0) for c in cacheable)
    print(f"  Potentially blackboard-servable: {cacheable_count}/{total} ({cacheable_count/total*100:.1f}%)")
    print(f"  These are moments where Claude needed to learn something about the")
    print(f"  codebase that another agent may have already discovered.")
    print()

    # What files are read most often?
    read_targets = Counter()
    for r in all_reaches:
        if r["tool"] == "Read":
            path = r["input_summary"]
            # Normalize to relative path
            path = path.replace("/home/stag/src/projects/i-love-you-3000/", "")
            read_targets[path] += 1

    print(f"## Most-Read Files (top 20)")
    print()
    for path, count in read_targets.most_common(20):
        print(f"  {count:3d}x  {path}")
    print()

    # What grep patterns are most common?
    grep_patterns = Counter()
    for r in all_reaches:
        if r["tool"] == "Grep":
            grep_patterns[r["input_summary"]] += 1

    print(f"## Most Common Grep Searches (top 15)")
    print()
    for pattern, count in grep_patterns.most_common(15):
        print(f"  {count:3d}x  {pattern[:100]}")

if __name__ == "__main__":
    main()

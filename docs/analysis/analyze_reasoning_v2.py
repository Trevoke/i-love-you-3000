#!/usr/bin/env python3
"""
Analyze Claude Code conversation transcripts to find WHY Claude reaches
for codebase context. The key insight: text reasoning and tool calls
are in separate JSONL records. The reasoning text appears in the
assistant record BEFORE the tool_use record.

We want to find the natural-language signal of WHY Claude reads files,
searches, etc. These are the moments a blackboard could serve.
"""

import json
import re
from collections import Counter, defaultdict
from pathlib import Path

PROJECT_DIR = Path.home() / ".claude/projects/-home-stag-src-projects-i-love-you-3000"

CONTEXT_TOOLS = {"Read", "Grep", "Glob"}

def extract_text(content):
    """Extract text from a content list."""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        texts = []
        for b in content:
            if isinstance(b, dict) and b.get("type") == "text":
                texts.append(b["text"])
        return "\n".join(texts)
    return ""

def get_tool_uses(content):
    """Extract tool uses from a content list."""
    if not isinstance(content, list):
        return []
    tools = []
    for b in content:
        if isinstance(b, dict) and b.get("type") == "tool_use":
            tools.append({"name": b["name"], "input": b.get("input", {})})
    return tools

def categorize_reasoning(text):
    """Categorize the reasoning text into intent types."""
    t = text.lower()
    cats = []

    if any(p in t for p in ["how does", "how is", "how the", "understand how", "see how",
                             "what does", "what is the", "understand the", "look at the"]):
        cats.append("understand_existing_code")

    if any(p in t for p in ["current state", "what's there", "what exists", "already",
                             "current implementation", "right now", "check the current",
                             "see what", "state of"]):
        cats.append("check_current_state")

    if any(p in t for p in ["pattern", "convention", "style", "approach", "same pattern",
                             "follow the", "consistent with", "how .* use", "what pattern"]):
        cats.append("learn_patterns")

    if any(p in t for p in ["before i", "before modif", "before edit", "before chang",
                             "before implement", "before we", "before making", "first,"]):
        cats.append("pre_modification_check")

    if any(p in t for p in ["where is", "where does", "find the", "locate", "look up",
                             "definition", "find where"]):
        cats.append("find_definitions")

    if any(p in t for p in ["depend", "import", "uses", "calls", "relation", "connect",
                             "linked", "reference", "require"]):
        cats.append("understand_dependencies")

    if any(p in t for p in ["verify", "confirm", "make sure", "check if", "check that",
                             "ensure", "correct"]):
        cats.append("verification")

    if any(p in t for p in ["structure", "architect", "organized", "layout", "supervision",
                             "module hierarch", "overview", "how .* organized"]):
        cats.append("understand_architecture")

    if any(p in t for p in ["config", "setting", "environment", "option", "port"]):
        cats.append("check_config")

    if any(p in t for p in ["test", "spec", "assert", "expect", "coverage"]):
        cats.append("test_related")

    if any(p in t for p in ["need to read", "let me read", "let me check", "need to check",
                             "let me look", "i'll read", "let me see", "need to see",
                             "need to understand", "let me understand"]):
        cats.append("explicit_context_need")

    if any(p in t for p in ["context", "background", "what we're working", "where we left",
                             "pick up", "continue from", "previous"]):
        cats.append("resuming_context")

    if not cats:
        cats.append("uncategorized")

    return cats

def summarize_input(tool_name, tool_input):
    if tool_name == "Read":
        path = tool_input.get("file_path", "?")
        return path.replace("/home/stag/src/projects/i-love-you-3000/", "")
    elif tool_name == "Grep":
        return f"grep '{tool_input.get('pattern', '?')}' in {tool_input.get('path', '.').replace('/home/stag/src/projects/i-love-you-3000/', '')}"
    elif tool_name == "Glob":
        return f"glob '{tool_input.get('pattern', '?')}'"
    return str(tool_input)[:100]

def main():
    all_moments = []

    for jsonl in sorted(PROJECT_DIR.glob("*.jsonl")):
        records = []
        with open(jsonl) as f:
            for line in f:
                try:
                    records.append(json.loads(line.strip()))
                except json.JSONDecodeError:
                    continue

        # Walk through records looking for text -> tool_use sequences
        prev_text = None
        prev_rec = None

        for rec in records:
            if rec.get("type") != "assistant" or "message" not in rec:
                # User messages or progress — reset
                if rec.get("type") == "user":
                    prev_text = None
                continue

            content = rec["message"].get("content", [])
            text = extract_text(content).strip()
            tools = get_tool_uses(content)

            # Case 1: This message has BOTH text and tool uses
            if text and tools:
                for tool in tools:
                    if tool["name"] in CONTEXT_TOOLS:
                        all_moments.append({
                            "reasoning": text,
                            "tool": tool["name"],
                            "input": tool["input"],
                            "session": jsonl.stem,
                            "intents": categorize_reasoning(text),
                        })
                prev_text = text
                continue

            # Case 2: This message has only text — save for next
            if text and not tools:
                prev_text = text
                continue

            # Case 3: This message has only tool uses — use prev text
            if tools and not text:
                for tool in tools:
                    if tool["name"] in CONTEXT_TOOLS and prev_text:
                        all_moments.append({
                            "reasoning": prev_text,
                            "tool": tool["name"],
                            "input": tool["input"],
                            "session": jsonl.stem,
                            "intents": categorize_reasoning(prev_text),
                        })
                # Don't clear prev_text — multiple tool calls can follow same reasoning
                continue

    print(f"# Context-Reaching Reasoning Analysis")
    print(f"")
    print(f"Analyzed {len(list(PROJECT_DIR.glob('*.jsonl')))} conversations")
    print(f"Found {len(all_moments)} context-reaching moments with reasoning text")
    print()

    # Intent distribution
    intent_counts = Counter()
    for m in all_moments:
        for intent in m["intents"]:
            intent_counts[intent] += 1

    print(f"## Why Does Claude Reach for Context?")
    print()
    print(f"Intent categories (a moment can have multiple):")
    print()
    for intent, count in intent_counts.most_common():
        pct = count / len(all_moments) * 100
        bar = "#" * int(pct / 2)
        print(f"  {intent:35s} {count:5d} ({pct:5.1f}%)  {bar}")
    print()

    # Representative examples for each category
    print(f"## Representative Reasoning by Category")
    print()

    by_intent = defaultdict(list)
    for m in all_moments:
        for intent in m["intents"]:
            by_intent[intent].append(m)

    important_intents = [
        "explicit_context_need",
        "understand_existing_code",
        "check_current_state",
        "learn_patterns",
        "pre_modification_check",
        "find_definitions",
        "understand_dependencies",
        "understand_architecture",
        "verification",
        "resuming_context",
        "check_config",
    ]

    for intent in important_intents:
        examples = by_intent.get(intent, [])
        if not examples:
            continue
        print(f"### {intent} ({len(examples)} moments)")
        print()
        seen = set()
        shown = 0
        for m in examples:
            key = m["reasoning"][:80]
            if key in seen:
                continue
            seen.add(key)
            text = m["reasoning"][:250].replace('\n', ' ').strip()
            target = summarize_input(m["tool"], m["input"])
            print(f'  > "{text}"')
            print(f'    -> [{m["tool"]}] {target}')
            print()
            shown += 1
            if shown >= 4:
                break
        print()

    # What knowledge types would help?
    print(f"## Blackboard-Servable Analysis")
    print()

    # Moments that could potentially be served by cached knowledge
    blackboard_intents = {
        "understand_existing_code",
        "learn_patterns",
        "understand_architecture",
        "understand_dependencies",
        "check_config",
        "resuming_context",
    }

    bb_count = sum(1 for m in all_moments if any(i in blackboard_intents for i in m["intents"]))
    total = len(all_moments)
    print(f"  Potentially blackboard-servable: {bb_count}/{total} ({bb_count/total*100:.1f}%)")
    print()
    print(f"  These moments represent Claude asking questions like:")
    print(f"  - 'How does X work?' -> A fact entry could answer this")
    print(f"  - 'What pattern does the codebase use for Y?' -> A convention entry")
    print(f"  - 'What's the architecture of Z?' -> A note entry")
    print()

    # Most frequently targeted files by blackboard-servable moments
    print(f"## Files Most Targeted During 'Knowledge-Seeking' Moments")
    print()
    bb_files = Counter()
    for m in all_moments:
        if any(i in blackboard_intents for i in m["intents"]) and m["tool"] == "Read":
            path = summarize_input("Read", m["input"])
            bb_files[path] += 1

    for path, count in bb_files.most_common(15):
        print(f"  {count:3d}x  {path}")
    print()

    # What KIND of knowledge was being sought?
    print(f"## Knowledge Sought (from reasoning text)")
    print()

    # Extract noun phrases after "understand/check/see/find" keywords
    knowledge_phrases = Counter()
    for m in all_moments:
        if any(i in blackboard_intents for i in m["intents"]):
            text = m["reasoning"].lower()
            # Extract "how X works", "what X does", "the X pattern"
            patterns = [
                r"how (\w+(?:\s+\w+){0,3}) (?:work|is|are|does|did|handle|manage|implement)",
                r"what (?:the )?(\w+(?:\s+\w+){0,3}) (?:is|are|does|look|mean)",
                r"the (\w+(?:\s+\w+){0,2}) (?:pattern|convention|approach|style|structure|architecture|layout)",
                r"understand (?:the )?(\w+(?:\s+\w+){0,3})",
            ]
            for pat in patterns:
                for match in re.findall(pat, text):
                    if len(match) > 3 and match not in ("the", "this", "that", "what", "how"):
                        knowledge_phrases[match.strip()] += 1

    for phrase, count in knowledge_phrases.most_common(20):
        print(f"  {count:3d}x  \"{phrase}\"")

if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Record and compare aggregate Claude Code efficiency metrics."""

import argparse
import importlib.util
import json
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

REPORT_SCRIPT = Path(__file__).with_name("efficiency-report.py")
STATE_DIR = Path.home() / ".local/share/librarianmp-efficiency"


def load_analyzer():
    spec = importlib.util.spec_from_file_location("efficiency_report", REPORT_SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def flatten(report):
    tokens = report["tokens"]
    return {
        **{key: int(tokens.get(key, 0)) for key in (
            "input_tokens", "output_tokens",
            "cache_creation_input_tokens", "cache_read_input_tokens",
        )},
        "assistant_messages": report["messages"],
        "tool_calls": sum(report["tools"].values()),
        "tool_result_characters": sum(report["result_chars"].values()),
        "tool_errors": sum(report["errors"].values()),
        "repeated_operations": report["repeated"],
        "unmatched_tool_results": report["unmatched"],
    }


def delta(current, previous):
    # A transcript should grow monotonically. If it was replaced or reset,
    # treat its current contents as a new baseline.
    if any(current[k] < previous.get(k, 0) for k in current):
        return current.copy(), True
    return {k: current[k] - previous.get(k, 0) for k in current}, False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--record", action="store_true",
                       help="Record new activity since the previous snapshot")
    group.add_argument("--history", action="store_true",
                       help="Show previously recorded snapshots")
    parser.add_argument("--project-dir", type=Path,
                        help="Claude Code project transcript directory")
    args = parser.parse_args()

    analyzer = load_analyzer()
    folder = args.project_dir or analyzer.default_project()
    if folder is None:
        raise SystemExit("No Claude Code transcripts for this repo here; pass --project-dir.")
    folder = folder.expanduser().resolve()
    if not folder.is_dir():
        raise SystemExit(f"Transcript directory not found: {folder}")

    # Keep separate histories for different Claude project directories.
    import hashlib
    key = hashlib.sha256(str(folder).encode()).hexdigest()[:16]
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    state_path = STATE_DIR / f"{key}.json"

    if state_path.exists():
        state = json.loads(state_path.read_text(encoding="utf-8"))
    else:
        state = {"sessions": {}, "history": []}

    if args.history:
        print("=== EFFICIENCY HISTORY ===")
        entries = state["history"][-20:]
        if not entries:
            print("No snapshots recorded yet. Run with --record.")
            return
        for entry in entries:
            print(
                f"{entry['time']} | {entry['sessions']} sessions | "
                f"{entry['input_processed']:,} input tokens | "
                f"{entry['output_tokens']:,} output tokens | "
                f"{entry['tool_calls']} tool calls"
                + (" | initial baseline" if entry.get("baseline") else "")
            )
        return

    files = sorted(folder.glob("*.jsonl"))
    if not files:
        raise SystemExit(f"No transcripts found in {folder}")

    current_sessions = {}
    total_delta = Counter()
    new_sessions = 0
    resets = 0

    print("=== EFFICIENCY ACTIVITY SINCE LAST SNAPSHOT ===")
    print(f"Project: {folder.name}")

    for path in files:
        report = analyzer.analyze(path)
        current = flatten(report)
        session_key = str(path.resolve())
        previous = state["sessions"].get(session_key)

        if previous is None:
            change = current.copy()
            new_sessions += 1
            baseline = True
        else:
            change, reset = delta(current, previous)
            resets += int(reset)
            baseline = False

        current_sessions[session_key] = current
        total_delta.update(change)

        print(f"\nSession {path.name[:8]}:")
        print("  " + ("Initial baseline" if baseline else "New activity"))
        processed = sum(change[k] for k in (
            "input_tokens", "cache_creation_input_tokens",
            "cache_read_input_tokens"))
        print(f"  Input processed: {processed:,}")
        print(f"  Output tokens: {change['output_tokens']:,}")
        print(f"  New assistant messages: {change['assistant_messages']:,}")
        print(f"  Tool calls: {change['tool_calls']:,}")
        print(f"  Tool-result characters: {change['tool_result_characters']:,}")
        print(f"  Tool errors: {change['tool_errors']:,}")
        print(f"  Repeated operations: {change['repeated_operations']:,}")
        if not baseline and reset:
            print("  NOTE: Transcript appeared to reset; current totals used as baseline.")

    state["sessions"].update(current_sessions)

    input_processed = sum(total_delta[k] for k in (
        "input_tokens", "cache_creation_input_tokens",
        "cache_read_input_tokens",
    ))

    entry = {
        "time": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "sessions": len(files),
        "input_processed": input_processed,
        "output_tokens": total_delta["output_tokens"],
        "tool_calls": total_delta["tool_calls"],
        "baseline": len(state["history"]) == 0,
    }
    state["history"].append(entry)
    state["history"] = state["history"][-100:]

    temp_path = state_path.with_suffix(".tmp")
    temp_path.write_text(json.dumps(state, indent=2), encoding="utf-8")
    temp_path.replace(state_path)

    print("\n=== SNAPSHOT TOTAL ===")
    print(f"Input processed: {input_processed:,}")
    print(f"Output tokens: {total_delta['output_tokens']:,}")
    print(f"Tool calls: {total_delta['tool_calls']:,}")
    print(f"New sessions: {new_sessions}")
    if resets:
        print(f"Transcript resets detected: {resets}")
    print(f"History saved locally: {state_path}")


if __name__ == "__main__":
    main()

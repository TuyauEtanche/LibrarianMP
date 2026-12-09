#!/usr/bin/env python3
"""Read-only Claude Code token and tool-efficiency report."""

import argparse
import hashlib
import json
import os
import re
import subprocess
from collections import Counter
from datetime import datetime
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent


def project_dir_names(root):
    """Claude Code names a project's transcript folder after its path, every
    character other than a letter or digit replaced by '-'. Under WSL the repo
    sits at /mnt/<drive>/..., while Windows Claude Code saw <DRIVE>:/..."""
    paths = [str(root)]
    wsl = re.match(r"^/mnt/([a-zA-Z])(/.*)?$", str(root))
    if wsl:
        paths.append(f"{wsl.group(1).upper()}:{wsl.group(2) or '/'}")
    return [re.sub(r"[^A-Za-z0-9]", "-", p) for p in paths]


def windows_profile_from_wsl():
    """The current Windows user's profile folder as a WSL path, or None.
    Asks Windows itself (cmd.exe through WSL interop) rather than guessing from
    /mnt/c/Users, which would also list other accounts on the PC."""
    if not os.environ.get("WSL_DISTRO_NAME"):
        return None
    try:
        win = subprocess.run(
            ["cmd.exe", "/d", "/c", "echo %USERPROFILE%"], capture_output=True,
            text=True, timeout=10, cwd="/mnt/c").stdout.strip()
        if not re.fullmatch(r"[A-Za-z]:\\[^%\r\n]+", win):
            return None
        path = subprocess.run(
            ["wslpath", "-u", win], capture_output=True, text=True,
            timeout=10).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return None
    return Path(path) if path else None


def config_dirs():
    """Only the current user's Claude Code folders: an explicit
    CLAUDE_CONFIG_DIR, this account's home, and under WSL the Windows account
    running it. Never another user's folder: with none of these, no analysis."""
    if os.environ.get("CLAUDE_CONFIG_DIR"):
        yield Path(os.environ["CLAUDE_CONFIG_DIR"])
        return
    yield Path.home() / ".claude"
    profile = windows_profile_from_wsl()
    if profile:
        yield profile / ".claude"


def default_project():
    """The transcript folder for this repo, or None if there is none here."""
    names = project_dir_names(REPO_ROOT)
    for config in config_dirs():
        for name in names:
            candidate = config / "projects" / name
            if candidate.is_dir():
                return candidate
    return None

TOKEN_FIELDS = (
    "input_tokens",
    "output_tokens",
    "cache_creation_input_tokens",
    "cache_read_input_tokens",
)


def parse_time(value):
    if not value:
        return None
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00"))
    except (ValueError, TypeError):
        return None


def digest(value):
    raw = json.dumps(value, sort_keys=True, ensure_ascii=False, default=str)
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()


def result_size(content):
    if isinstance(content, str):
        return len(content)
    if isinstance(content, list):
        return sum(
            result_size(item.get("text", item))
            if isinstance(item, dict) else result_size(item)
            for item in content
        )
    if content is None:
        return 0
    return len(json.dumps(content, ensure_ascii=False, default=str))


def analyze(path):
    usage_by_id = {}
    tool_calls = {}
    tool_results = {}
    repeated = Counter()
    models = Counter()
    timestamps = []
    malformed = 0

    with path.open(encoding="utf-8") as stream:
        for line in stream:
            try:
                record = json.loads(line)
            except json.JSONDecodeError:
                malformed += 1
                continue

            kind = record.get("type")
            message = record.get("message", {})
            if not isinstance(message, dict):
                message = {}

            content = message.get("content", [])
            if not isinstance(content, list):
                continue

            dt = parse_time(record.get("timestamp"))
            if dt:
                timestamps.append(dt)

            if kind == "assistant":
                msg_id = message.get("id")
                usage = message.get("usage")

                if isinstance(usage, dict):
                    identity = msg_id or digest([record.get("timestamp"), usage])
                    usage_by_id[identity] = {
                        key: int(usage.get(key, 0) or 0)
                        for key in TOKEN_FIELDS
                    }

                model = message.get("model")
                if model:
                    models[model] += 1

                for item in content:
                    if not isinstance(item, dict) or item.get("type") != "tool_use":
                        continue

                    tool_id = item.get("id")
                    if not tool_id:
                        continue

                    name = item.get("name", "unknown")
                    tool_input = item.get("input", {})
                    signature = digest([name, tool_input])

                    tool_calls[tool_id] = {
                        "name": name,
                        "signature": signature,
                        "input": tool_input,
                    }

            elif kind == "user":
                for item in content:
                    if not isinstance(item, dict) or item.get("type") != "tool_result":
                        continue

                    tool_id = item.get("tool_use_id")
                    if not tool_id:
                        continue

                    tool_results[tool_id] = {
                        "characters": result_size(item.get("content")),
                        "is_error": bool(item.get("is_error", False)),
                    }

    totals = Counter()
    for usage in usage_by_id.values():
        totals.update(usage)

    tool_counts = Counter()
    result_chars = Counter()
    result_errors = Counter()
    signatures = Counter()
    unmatched = 0

    for tool_id, call in tool_calls.items():
        name = call["name"]
        tool_counts[name] += 1
        signatures[(name, call["signature"])] += 1

        result = tool_results.get(tool_id)
        if result is None:
            unmatched += 1
            continue

        result_chars[name] += result["characters"]
        if result["is_error"]:
            result_errors[name] += 1

    repeated_count = sum(
        count - 1 for count in signatures.values() if count > 1
    )

    return {
        "file": path.name,
        "messages": len(usage_by_id),
        "tokens": totals,
        "models": models,
        "tools": tool_counts,
        "result_chars": result_chars,
        "errors": result_errors,
        "repeated": repeated_count,
        "unmatched": unmatched,
        "malformed": malformed,
        "first": min(timestamps) if timestamps else None,
        "last": max(timestamps) if timestamps else None,
    }


def fmt(number):
    return f"{number:,}"



def main():
    parser = argparse.ArgumentParser(
        description="Analyze local Claude Code session efficiency."
    )
    parser.add_argument("--project-dir", type=Path)
    parser.add_argument(
        "--guidance", action="store_true",
        help="Print concise efficiency findings for Claude Code."
    )
    args = parser.parse_args()

    folder = args.project_dir or default_project()
    if folder is None:
        # No local transcripts (a cloud session, another machine): nothing to
        # learn from, and not an error.
        print("No Claude Code transcripts for this repo here; no efficiency guidance.")
        return
    folder = folder.expanduser()
    if not folder.is_dir():
        raise SystemExit(f"Transcript directory not found: {folder}")

    files = sorted(folder.glob("*.jsonl"))
    if not files:
        raise SystemExit(f"No transcripts found in: {folder}")

    reports = [analyze(path) for path in files]
    totals = Counter()
    total_messages = 0
    total_calls = 0
    total_chars = 0
    total_errors = 0
    total_repeated = 0
    tool_calls_by_name = Counter()
    tool_chars_by_name = Counter()
    findings = []

    for report in reports:
        totals.update(report["tokens"])
        total_messages += report["messages"]
        total_calls += sum(report["tools"].values())
        total_chars += sum(report["result_chars"].values())
        total_errors += sum(report["errors"].values())
        total_repeated += report["repeated"]
        tool_calls_by_name.update(report["tools"])
        tool_chars_by_name.update(report["result_chars"])

    input_processed = sum(
        totals[k] for k in (
            "input_tokens", "cache_creation_input_tokens",
            "cache_read_input_tokens"
        )
    )
    avg_input = input_processed / total_messages if total_messages else 0
    avg_result = total_chars / total_calls if total_calls else 0
    error_rate = total_errors / total_calls if total_calls else 0

    if total_repeated:
        findings.append(
            f"{total_repeated} repeated identical tool operation(s) detected. "
            "Review whether they were necessary; identical calls are not "
            "automatically waste."
        )
    for name, count in tool_calls_by_name.items():
        average = tool_chars_by_name[name] / count if count else 0
        if average > 4000:
            findings.append(
                f"{name} averages {average:,.0f} result characters per call. "
                "Prefer targeted reads, line ranges, or filtered output."
            )
    if total_calls and error_rate > 0.10:
        findings.append(
            f"Tool error rate is {error_rate:.0%}. Check whether commands "
            "can be validated before execution."
        )
    if total_messages and avg_input > 50000:
        findings.append(
            f"Average processed input is {avg_input:,.0f} tokens per assistant "
            "message. Reuse relevant context and avoid rereading large files."
        )
    if not findings:
        findings.append(
            "No strong efficiency warning detected by the current heuristics. "
            "Continue using targeted reads and concise command output."
        )

    if args.guidance:
        print("=== CLAUDE EFFICIENCY GUIDANCE ===")
        print(f"Project: {folder.name}")
        print(
            f"Observed: {total_messages} assistant messages, {total_calls} "
            f"tool calls, {input_processed:,} input tokens processed."
        )
        for finding in findings:
            print(f"- {finding}")
        print("- Preserve correctness; do not skip necessary investigation or tests.")
        print("- Before repeating a command, check whether its previous result is sufficient.")
        print("- Read targeted excerpts instead of dumping whole files.")
        print("- Keep successful command output concise; inspect full logs only on failure.")
        print("- Do not infer waste from cache reads or token totals alone.")
        return

    print("=== CLAUDE CODE EFFICIENCY REPORT ===")
    print(f"Project: {folder.name}")
    print(f"Transcripts: {len(reports)}")

    for report in reports:
        tokens = report["tokens"]
        calls = sum(report["tools"].values())
        chars = sum(report["result_chars"].values())
        messages = report["messages"]

        print(f"\n--- Session {report['file'][:8]} ---")
        print(f"Unique assistant messages: {messages}")
        print(f"Models: {', '.join(report['models']) or 'Unknown'}")

        if report["first"] and report["last"]:
            print(f"Time range: {report['first']} to {report['last']}")

        session_input = sum(tokens[k] for k in TOKEN_FIELDS[:1] + TOKEN_FIELDS[2:])
        print("Tokens:")
        print(f"  Uncached input:       {fmt(tokens['input_tokens'])}")
        print(f"  Cache creation:       {fmt(tokens['cache_creation_input_tokens'])}")
        print(f"  Cache reads:          {fmt(tokens['cache_read_input_tokens'])}")
        print(f"  Output:               {fmt(tokens['output_tokens'])}")
        print(f"  Total input processed: {fmt(session_input)}")
        print(
            f"  Input per assistant message: "
            f"{session_input / messages:,.0f}" if messages else
            "  Input per assistant message: n/a"
        )

        print("Tool activity:")
        if not report["tools"]:
            print("  No tool calls recorded.")
        for name, count in report["tools"].most_common():
            result_size_avg = report["result_chars"][name] / count if count else 0
            print(
                f"  {name}: {count} calls, "
                f"{fmt(report['result_chars'][name])} result characters "
                f"(avg {result_size_avg:,.0f}/call), "
                f"{report['errors'][name]} errors"
            )

        print(f"Repeated identical operations: {report['repeated']}")
        print(f"Tool calls without matched results: {report['unmatched']}")
        if report["malformed"]:
            print(f"Malformed records skipped: {report['malformed']}")

    print("\n=== PROJECT TOTALS ===")
    print(f"Uncached input:        {fmt(totals['input_tokens'])}")
    print(f"Cache creation:        {fmt(totals['cache_creation_input_tokens'])}")
    print(f"Cache reads:           {fmt(totals['cache_read_input_tokens'])}")
    print(f"Output:                {fmt(totals['output_tokens'])}")
    print(f"Total input processed: {fmt(input_processed)}")
    print(f"Assistant messages:    {total_messages}")
    print(f"Tool calls:            {total_calls}")
    print(f"Tool-result characters: {total_chars:,}")
    print(f"Average result/call:   {avg_result:,.0f}")
    print(f"Tool errors:           {total_errors}")
    print(f"Repeated operations:   {total_repeated}")

    print("\n=== DIAGNOSTIC FINDINGS ===")
    for finding in findings:
        print(f"- {finding}")

    print("\n=== INTERPRETATION ===")
    print("- Repeated operations are candidates for review, not proven waste.")
    print("- Cache reads are reused context, not equivalent to fresh input.")
    print("- Tool-result characters measure output volume, not token counts.")
    print("- Token totals are not a dollar-cost estimate.")
    print("- Original Claude transcripts were not modified.")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
import json
import subprocess
import sys
from pathlib import Path

TRACKED_PREFIXES = (
    "Rillport/",
    "RillportTests/",
    "RillportUITests/",
    "BrowserExtensions/",
    "scripts/",
    "Rillport.xcodeproj/",
)


def main() -> None:
    try:
        payload = json.load(sys.stdin)
    except Exception:
        print(json.dumps({"decision": "allow"}))
        return

    # Only enforce on normal turn completion, and never loop if already continuing.
    if payload.get("terminationReason") != "NO_TOOL_CALL" or payload.get("continuationActive"):
        print(json.dumps({"decision": "allow"}))
        return

    cwd = Path(payload.get("cwd") or Path.cwd().parent)
    try:
        result = subprocess.run(
            ["git", "status", "--porcelain"],
            cwd=cwd,
            capture_output=True,
            text=True,
            timeout=3,
            check=False,
        )
    except Exception:
        print(json.dumps({"decision": "allow"}))
        return

    if result.returncode != 0:
        print(json.dumps({"decision": "allow"}))
        return

    changed_paths: list[str] = []
    for raw_line in result.stdout.splitlines():
        if len(raw_line) < 4:
            continue
        path = raw_line[3:].strip()
        if " -> " in path:
            path = path.split(" -> ", 1)[1].strip()
        changed_paths.append(path)

    code_changed = any(p.startswith(TRACKED_PREFIXES) for p in changed_paths)
    progress_updated = any(p == "progress.md" for p in changed_paths)

    if code_changed and not progress_updated:
        print(
            json.dumps(
                {
                    "decision": "continue",
                    "reason": (
                        "[Rillport Harness] Code, extension, or script files were modified without "
                        "updating `progress.md` (and `feature_list.json` if a new feature was added/completed). "
                        "Append a concise entry to `progress.md` before finishing."
                    ),
                }
            )
        )
        return

    print(json.dumps({"decision": "allow"}))


if __name__ == "__main__":
    main()

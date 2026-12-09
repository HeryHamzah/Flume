#!/usr/bin/env python3
import json
import re
import sys

BLOCKED_PATTERNS = [
    (r"\brm\s+-[a-zA-Z]*r[a-zA-Z]*f?\s+(/|~/|\$HOME\b)", "Blocked destructive recursive delete targeting root or home."),
    (r"\bgit\s+push\b.*(--force|-f)\b", "Force-pushing is blocked by Rillport harness guardrails."),
    (r"\bgit\s+reset\s+--hard\b", "Hard git reset requires explicit confirmation."),
]

ASK_PATTERNS = [
    (r"\bgit\s+clean\s+-[a-zA-Z]*f", "git clean -f removes untracked files permanently."),
    (r"\brm\s+-[a-zA-Z]*r[a-zA-Z]*f\b", "Recursive force delete requires confirmation."),
]


def main() -> None:
    try:
        payload = json.load(sys.stdin)
    except Exception:
        print(json.dumps({"decision": "allow"}))
        return

    cmd = str((payload.get("toolCall") or {}).get("args", {}).get("CommandLine", ""))

    for pattern, reason in BLOCKED_PATTERNS:
        if re.search(pattern, cmd):
            print(json.dumps({"decision": "deny", "reason": reason}))
            return

    for pattern, reason in ASK_PATTERNS:
        if re.search(pattern, cmd):
            print(json.dumps({"decision": "ask", "reason": reason}))
            return

    print(json.dumps({"decision": "allow"}))


if __name__ == "__main__":
    main()

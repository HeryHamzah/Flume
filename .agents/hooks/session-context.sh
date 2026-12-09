#!/usr/bin/env python3
import json
import sys
from pathlib import Path


def main() -> None:
    try:
        payload = json.load(sys.stdin)
    except Exception:
        payload = {}

    cwd = Path(payload.get("cwd") or Path.cwd().parent)
    graph_exists = (cwd / "graphify-out" / "graph.json").exists()

    feature_summary = "feature_list.json missing"
    fl_path = cwd / "feature_list.json"
    if fl_path.exists():
        try:
            data = json.loads(fl_path.read_text(encoding="utf-8"))
            feats = data.get("features", [])
            passed = sum(1 for f in feats if f.get("passes"))
            next_f = next((f for f in feats if not f.get("passes")), None)
            next_str = f" | Next: {next_f['id']} ({next_f['title']})" if next_f else " | All complete"
            feature_summary = f"{passed}/{len(feats)} features passing{next_str}"
        except Exception:
            feature_summary = "feature_list.json unreadable"

    graph_msg = (
        "graphify-out/graph.json present — use `graphify query` before broad grep/file reads."
        if graph_exists
        else "graphify-out/graph.json missing — run `graphify update .` to build the AST graph."
    )

    msg = (
        f"[Rillport Harness] {feature_summary}. {graph_msg} "
        "Follow AGENTS.md startup rules and verify changes with Xcode MCP or `bash scripts/init.sh`."
    )
    print(json.dumps({"injectSteps": [{"systemMessage": {"systemMessage": msg}}]}))


if __name__ == "__main__":
    main()

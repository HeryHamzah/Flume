#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "=== Rillport Harness Init & Verification ==="

# 1. Toolchain checks
for cmd in xcodebuild swift git; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: Required tool '$cmd' not found on PATH." >&2
    exit 1
  fi
done

# 2. Graphify status check (auto-bootstrap if missing)
if command -v graphify >/dev/null 2>&1; then
  if [ ! -f "graphify-out/graph.json" ]; then
    echo "Graphify graph missing; building initial AST graph..."
    graphify update . >/dev/null 2>&1 || true
  fi
  if [ -f "graphify-out/graph.json" ]; then
    echo "Graphify: ready (graphify-out/graph.json)"
  fi
else
  echo "WARN: graphify CLI not found on PATH."
fi

# 3. Feature checklist summary
if [ -f "feature_list.json" ] && command -v python3 >/dev/null 2>&1; then
  python3 -c '
import json
d = json.load(open("feature_list.json"))
feats = d.get("features", [])
passed = sum(1 for f in feats if f.get("passes"))
print(f"Features: {passed}/{len(feats)} passing")
next_f = next((f for f in feats if not f.get("passes")), None)
if next_f:
    fid = next_f.get("id", "")
    ftitle = next_f.get("title", "")
    print(f"Next up: {fid} — {ftitle}")
'
fi

# 4. Xcode Build & Unit Tests (macOS)
echo "Building Rillport (Debug)..."
xcodebuild -project Rillport.xcodeproj -scheme Rillport -configuration Debug -destination 'platform=macOS' build -quiet

echo "Running RillportTests..."
xcodebuild test -project Rillport.xcodeproj -scheme Rillport -destination 'platform=macOS' -only-testing:RillportTests -quiet

echo "=== Init OK ==="

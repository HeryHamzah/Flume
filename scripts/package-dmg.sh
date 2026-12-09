#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

usage() {
  cat <<'EOF'
Usage: scripts/package-dmg.sh [options]

Builds a Universal (arm64 + x86_64) Release build of Rillport.app, applies ad-hoc
code signing, packages it into a compressed .dmg with an Applications symlink,
and writes a .sha256 checksum file.

Options:
  --version <ver>   Release version without leading 'v' (default: MARKETING_VERSION from Xcode)
  --output <dir>    Output directory for .dmg and .sha256 (default: dist)
  --skip-tests      Skip running RillportTests before packaging
  --release         Upload .dmg and .sha256 to GitHub Releases via 'gh release create'
  --draft           Create the GitHub Release as a draft (use with --release)
  -h, --help        Show this help message
EOF
}

VERSION=""
OUTPUT_DIR="dist"
SKIP_TESTS=false
PUBLISH_RELEASE=false
DRAFT_RELEASE=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="${2:-}"
      shift 2
      ;;
    --output)
      OUTPUT_DIR="${2:-}"
      shift 2
      ;;
    --skip-tests)
      SKIP_TESTS=true
      shift
      ;;
    --release)
      PUBLISH_RELEASE=true
      shift
      ;;
    --draft)
      DRAFT_RELEASE=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option '$1'" >&2
      usage >&2
      exit 1
      ;;
  esac
done

# Strip optional leading 'v' so filenames stay consistent (Rillport-1.0.0.dmg) and tags use v1.0.0.
if [[ -z "$VERSION" ]]; then
  VERSION="$(grep -m1 'MARKETING_VERSION' Rillport.xcodeproj/project.pbxproj | sed -E 's/.*= *([^;]+);/\1/' | tr -d '[:space:]')"
fi
VERSION="${VERSION#v}"
if [[ -z "$VERSION" ]]; then
  echo "ERROR: Could not determine version. Pass --version <ver>." >&2
  exit 1
fi

for cmd in xcodebuild codesign hdiutil shasum lipo; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: Required tool '$cmd' not found on PATH." >&2
    exit 1
  fi
done

if [[ "$PUBLISH_RELEASE" == true ]]; then
  if ! command -v gh >/dev/null 2>&1; then
    echo "ERROR: 'gh' CLI is required for --release (install via: brew install gh)." >&2
    exit 1
  fi
  if ! gh auth status >/dev/null 2>&1; then
    echo "ERROR: 'gh' is not authenticated. Run 'gh auth login' first." >&2
    exit 1
  fi
fi

echo "=== Rillport DMG Packager (v${VERSION}, Universal arm64 + x86_64, Ad-Hoc) ==="

if [[ "$SKIP_TESTS" == false ]]; then
  echo "1/5 Running RillportTests..."
  xcodebuild test \
    -project Rillport.xcodeproj \
    -scheme Rillport \
    -destination 'platform=macOS' \
    -only-testing:RillportTests \
    -quiet
else
  echo "1/5 Skipping RillportTests (--skip-tests)"
fi

DERIVED_DATA_DIR="build/dmg-derived-data"
STAGING_DIR="build/dmg-staging"
cleanup() {
  rm -rf "$DERIVED_DATA_DIR" "$STAGING_DIR"
}
trap cleanup EXIT
rm -rf "$DERIVED_DATA_DIR" "$STAGING_DIR"
mkdir -p "$STAGING_DIR" "$OUTPUT_DIR"

echo "2/5 Building Rillport.app (Release, arm64 + x86_64)..."
xcodebuild \
  -project Rillport.xcodeproj \
  -scheme Rillport \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$DERIVED_DATA_DIR" \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  build -quiet

APP_PATH="${DERIVED_DATA_DIR}/Build/Products/Release/Rillport.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "ERROR: Built app not found at '$APP_PATH'." >&2
  exit 1
fi

echo "3/5 Verifying architectures & applying ad-hoc signature..."
lipo -info "${APP_PATH}/Contents/MacOS/Rillport"
codesign --force --deep --sign - "$APP_PATH"
codesign --verify --deep --strict "$APP_PATH"

echo "4/5 Creating compressed DMG..."
DMG_NAME="Rillport-${VERSION}.dmg"
DMG_PATH="${OUTPUT_DIR}/${DMG_NAME}"
SHA_PATH="${DMG_PATH}.sha256"

cp -R "$APP_PATH" "${STAGING_DIR}/Rillport.app"
ln -s /Applications "${STAGING_DIR}/Applications"

rm -f "$DMG_PATH" "$SHA_PATH"
hdiutil create \
  -volname "Rillport ${VERSION}" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null

(cd "$OUTPUT_DIR" && shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256")

echo "5/5 Packaging complete:"
echo "  DMG:    ${DMG_PATH}"
echo "  SHA256: ${SHA_PATH}"
cat "$SHA_PATH"

if [[ "$PUBLISH_RELEASE" == true ]]; then
  TAG="v${VERSION}"
  echo "Publishing GitHub Release ${TAG}..."
  read -r -d '' RELEASE_NOTES <<EOF || true
<div align="center">
  <img src="https://github.com/HeryHamzah/Rillport/blob/main/BrowserExtensions/chrome-mv3/icons/icon-128.png?raw=true" width="96" height="96" alt="Rillport" />
  <h1>Rillport</h1>
  <p>
    <em>A native macOS download manager and media grabber inspired by IDM.</em><br />
    <sub>Requires macOS 26.5+ (Universal: Apple Silicon &amp; Intel) · <a href="https://github.com/HeryHamzah/Rillport#installation">Installation &amp; Browser Extension Guide</a></sub>
  </p>
</div>

### Changelog

1. **Faster multi-connection downloads**: Splits supported files into multiple parallel connections so large downloads finish noticeably faster, and automatically falls back to a single stream when a server doesn't support splitting.
2. **Pause and resume anytime**: Saves your download progress safely so you can pause, quit the app, or recover from a dropped connection and pick up right where you left off without losing data.
3. **Smart queue and speed control**: Manages how many files download at once, automatically retries temporary network hiccups, and lets you cap download speed so your browsing and calls stay smooth.
4. **One-click browser extension & social video grabber**: Includes a Chrome/Chromium extension that catches browser downloads automatically and adds a floating **Download with Rillport** button on YouTube, Instagram, TikTok, and Threads videos.
5. **Native macOS experience**: Clean 3-column window with status/category filters, a live progress & segment inspector, drag-and-drop URL support, a menu bar quick-controls popover, completion notifications, and one-click Finder reveal & checksum verification.

> **Install:** Open \`Rillport-${VERSION}.dmg\`, drag **Rillport.app** to **Applications**, and if macOS blocks first launch, click **Done** → **System Settings → Privacy & Security → Open Anyway**.
>
> Alternatively, remove the quarantine attribute once in Terminal:
> \`\`\`sh
> xattr -dr com.apple.quarantine /Applications/Rillport.app
> \`\`\`
EOF
  RELEASE_ARGS=(
    "$TAG"
    "$DMG_PATH"
    "$SHA_PATH"
    --title "Rillport ${TAG}"
    --notes "$RELEASE_NOTES"
  )
  if [[ "$DRAFT_RELEASE" == true ]]; then
    RELEASE_ARGS+=(--draft)
  fi
  gh release create "${RELEASE_ARGS[@]}"
  echo "GitHub Release ${TAG} published."
fi

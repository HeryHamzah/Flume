#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

usage() {
  cat <<'EOF'
Usage: scripts/package-dmg.sh [options]

Builds a Universal (arm64 + x86_64) Release build of Flume.app, applies ad-hoc
code signing, packages it into a compressed .dmg with an Applications symlink,
and writes a .sha256 checksum file.

Options:
  --version <ver>   Release version without leading 'v' (default: MARKETING_VERSION from Xcode)
  --output <dir>    Output directory for .dmg and .sha256 (default: dist)
  --skip-tests      Skip running FlumeTests before packaging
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

# Strip optional leading 'v' so filenames stay consistent (Flume-1.0.0.dmg) and tags use v1.0.0.
if [[ -z "$VERSION" ]]; then
  VERSION="$(grep -m1 'MARKETING_VERSION' Flume.xcodeproj/project.pbxproj | sed -E 's/.*= *([^;]+);/\1/' | tr -d '[:space:]')"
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

echo "=== Flume DMG Packager (v${VERSION}, Universal arm64 + x86_64, Ad-Hoc) ==="

if [[ "$SKIP_TESTS" == false ]]; then
  echo "1/5 Running FlumeTests..."
  xcodebuild test \
    -project Flume.xcodeproj \
    -scheme Flume \
    -destination 'platform=macOS' \
    -only-testing:FlumeTests \
    -quiet
else
  echo "1/5 Skipping FlumeTests (--skip-tests)"
fi

DERIVED_DATA_DIR="build/dmg-derived-data"
STAGING_DIR="build/dmg-staging"
cleanup() {
  rm -rf "$DERIVED_DATA_DIR" "$STAGING_DIR"
}
trap cleanup EXIT
rm -rf "$DERIVED_DATA_DIR" "$STAGING_DIR"
mkdir -p "$STAGING_DIR" "$OUTPUT_DIR"

echo "2/5 Building Flume.app (Release, arm64 + x86_64)..."
xcodebuild \
  -project Flume.xcodeproj \
  -scheme Flume \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$DERIVED_DATA_DIR" \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  build -quiet

APP_PATH="${DERIVED_DATA_DIR}/Build/Products/Release/Flume.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "ERROR: Built app not found at '$APP_PATH'." >&2
  exit 1
fi

echo "3/5 Verifying architectures & applying ad-hoc signature..."
lipo -info "${APP_PATH}/Contents/MacOS/Flume"
codesign --force --deep --sign - "$APP_PATH"
codesign --verify --deep --strict "$APP_PATH"

echo "4/5 Creating compressed DMG..."
DMG_NAME="Flume-${VERSION}.dmg"
DMG_PATH="${OUTPUT_DIR}/${DMG_NAME}"
SHA_PATH="${DMG_PATH}.sha256"

cp -R "$APP_PATH" "${STAGING_DIR}/Flume.app"
ln -s /Applications "${STAGING_DIR}/Applications"

rm -f "$DMG_PATH" "$SHA_PATH"
hdiutil create \
  -volname "Flume ${VERSION}" \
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
  read -r -d '' RELEASE_NOTES <<'EOF' || true
### Install Flume
1. Open the `.dmg` and drag **Flume.app** to **Applications**.
2. Because this release is ad-hoc signed, if macOS blocks opening the app, run:
   ```sh
   xattr -cr /Applications/Flume.app
   ```

### Browser Extension (Chrome / Brave / Arc / Edge)
The extension is bundled inside **Flume.app** — no repository clone needed:
1. Open **Flume** → **Settings** (gear icon or `⌘,`) → **Browser**.
2. Click **Copy Link & Open**, paste (`⌘V`) in the address bar, turn on **Developer mode**, and refresh (`⌘R`).
3. Click **Open Extension Folder** and drag **Flume Extension** into that browser tab.
EOF
  RELEASE_ARGS=(
    "$TAG"
    "$DMG_PATH"
    "$SHA_PATH"
    --title "Flume ${TAG}"
    --notes "$RELEASE_NOTES"
    --generate-notes
  )
  if [[ "$DRAFT_RELEASE" == true ]]; then
    RELEASE_ARGS+=(--draft)
  fi
  gh release create "${RELEASE_ARGS[@]}"
  echo "GitHub Release ${TAG} published."
fi

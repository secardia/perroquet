#!/usr/bin/env bash
# Usage: tools/check_build.sh [Debug|Release] — checks that the app compiles, without signing or launching it.
# Builds into build/check, never into build/ itself: build/Build/Products holds the signed Perroquet Dev.app that
# debug.sh launches, and an unsigned build there replaces it, so macOS asks again for the microphone and
# accessibility. Reuses the packages debug.sh already downloaded into build/SourcePackages.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tools/common.sh"

require_xcode
config="${1:-Debug}"

echo "→ Checking the $config build in build/check…" >&2
xcodebuild \
  -project "$ROOT/Perroquet.xcodeproj" \
  -scheme Perroquet \
  -configuration "$config" \
  -derivedDataPath "$ROOT/build/check" \
  -clonedSourcePackagesDirPath "$ROOT/build/SourcePackages" \
  build \
  CODE_SIGNING_ALLOWED=NO \
  2>&1 | { grep -E 'error:|warning:|BUILD (SUCCEEDED|FAILED)' | grep -v -E 'DVTCoreDeviceCore|CoreSimulator|CoreDevice|DVTPlugIn' || true; }
exit "${PIPESTATUS[0]}"

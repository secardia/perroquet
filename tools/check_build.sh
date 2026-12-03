#!/usr/bin/env bash
# Usage: tools/check_build.sh [Debug|Release] — checks that the app compiles, without launching it.
# Builds into build/ like debug.sh and install.sh (the only build folder), signed with the same identity, so the
# Perroquet Dev.app it replaces keeps its microphone and accessibility permissions.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tools/common.sh"

require_xcode
config="${1:-Debug}"
identity="$(pick_identity)"

echo "→ Checking the $config build in build/ (signed with \"$identity\")…" >&2
xcodebuild_app "$config" "$identity" \
  | { grep -E 'error:|warning:|BUILD (SUCCEEDED|FAILED)' | grep -v -E 'DVTCoreDeviceCore|CoreSimulator|CoreDevice|DVTPlugIn' || true; }
exit "${PIPESTATUS[0]}"

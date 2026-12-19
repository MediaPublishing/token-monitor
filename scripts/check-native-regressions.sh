#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
unset TOKEN_MONITOR_NOTARIZE TOKEN_MONITOR_NOTARY_PROFILE TOKEN_MONITOR_CODESIGN_IDENTITY
unset TOKEN_MONITOR_DIST_DIR TOKEN_MONITOR_REQUIRE_DISTRIBUTION_READY SPARKLE_PRIVATE_KEY
args=(--jobs 3)
if [[ -n "${TOKEN_MONITOR_BUILD_SDK:-}" ]]; then
  export TOKEN_MONITOR_QA_SDK="$TOKEN_MONITOR_BUILD_SDK"
  args+=(--sdk "$TOKEN_MONITOR_BUILD_SDK" --build-system native)
fi
swift test "${args[@]}"
bash scripts/check-menu-bar-rendering.sh
bash scripts/check-session-recovery.sh

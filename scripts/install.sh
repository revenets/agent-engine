#!/usr/bin/env bash
# Builds a Release copy of Agent Engine and installs it to /Applications.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED_DATA="$ROOT/build/DerivedData"
APP_NAME="AgentEngine.app"
DESTINATION="/Applications/$APP_NAME"

# Signing defaults to the project's team. Override with DEVELOPMENT_TEAM=<your team ID>,
# or AD_HOC=1 to sign for this Mac only (no Apple developer account needed).
SIGNING=()
if [[ "${AD_HOC:-0}" == "1" ]]; then
  SIGNING=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
elif [[ -n "${DEVELOPMENT_TEAM:-}" ]]; then
  SIGNING=(DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM")
fi

echo "Building Release..."
xcodebuild \
  -project "$ROOT/AgentEngine/AgentEngine.xcodeproj" \
  -scheme AgentEngine \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED_DATA" \
  -quiet \
  build \
  CLANG_COVERAGE_MAPPING=NO \
  CLANG_ENABLE_CODE_COVERAGE=NO \
  ${SIGNING[@]+"${SIGNING[@]}"}

BUILT_APP="$DERIVED_DATA/Build/Products/Release/$APP_NAME"

# Instrumented binaries drop default.profraw into the agent's project folder on every hook call.
if nm -m "$BUILT_APP/Contents/MacOS/AgentEngine" | grep -q __llvm_profile; then
  echo "Build contains code-coverage instrumentation; refusing to install." >&2
  exit 1
fi

if pgrep -x AgentEngine >/dev/null; then
  echo "Quitting the running copy..."
  osascript -e 'tell application id "com.revenets.AgentEngine" to quit' >/dev/null 2>&1 || true
  sleep 1
  pkill -x AgentEngine || true
fi

echo "Installing to ${DESTINATION}..."
rm -rf "$DESTINATION"
ditto "$BUILT_APP" "$DESTINATION"

open "$DESTINATION"
echo "Done. Agent Engine is running from ${DESTINATION}."

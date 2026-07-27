#!/usr/bin/env bash
# Build, install and launch DualCam Studio on a connected iPhone, then stream
# the capture logs.
#
# Prerequisites, both one-time and both done in a GUI:
#   1. Xcode > Settings > Accounts — sign in with your Apple ID.
#   2. On the iPhone: Settings > Privacy & Security > Developer Mode > On,
#      then restart the phone.
#
# Usage:
#   scripts/install-device.sh                 # auto-selects the only connected device
#   scripts/install-device.sh <device-udid>
#   TEAM=XXXXXXXXXX BUNDLE_ID=com.you.App scripts/install-device.sh
set -euo pipefail

cd "$(dirname "$0")/.."

TEAM="${TEAM:-53HV9PWYKP}"
BUNDLE_ID="${BUNDLE_ID:-com.sathyasankar.DualCamStudio}"
CONFIGURATION="${CONFIGURATION:-Debug}"
DERIVED="build"

# ---------------------------------------------------------------- device ----

UDID="${1:-}"
if [ -z "$UDID" ]; then
  UDID=$(xcrun devicectl list devices 2>/dev/null \
    | awk '$0 ~ /available/ && $0 !~ /unavailable/ {print $(NF-2)}' \
    | head -1)
fi

if [ -z "$UDID" ]; then
  echo "No available device found. Connect an iPhone, unlock it, and trust this Mac." >&2
  echo "Then check: xcrun devicectl list devices" >&2
  exit 1
fi

echo "▸ Device: $UDID"

# ----------------------------------------------------------------- build ----

echo "▸ Building ($CONFIGURATION)…"
xcodebuild \
  -project DualCamStudio.xcodeproj \
  -scheme DualCamStudio \
  -destination "id=$UDID" \
  -configuration "$CONFIGURATION" \
  -derivedDataPath "$DERIVED" \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM" \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
  build

APP=$(find "$DERIVED/Build/Products/$CONFIGURATION-iphoneos" -maxdepth 1 -name '*.app' | head -1)
if [ -z "$APP" ]; then
  echo "Build succeeded but no .app was produced." >&2
  exit 1
fi

# --------------------------------------------------------------- install ----

echo "▸ Installing $(basename "$APP")…"
xcrun devicectl device install app --device "$UDID" "$APP"

cat <<'EOF'

▸ Launching. If this is the first install from a new certificate, iOS will
  refuse until you trust it:
    Settings > General > VPN & Device Management > Developer App > Trust

EOF

xcrun devicectl device process launch \
  --device "$UDID" \
  --terminate-existing \
  --console \
  "$BUNDLE_ID"

# `--console` attaches to the process and streams until you press Ctrl-C.
#
# The app's own diagnostics go to the unified log rather than stdout, so for the
# capture trace — negotiated formats, hardware cost, recording lifecycle — use:
#
#   log stream --device-name "$(xcrun devicectl list devices | awk '/connected/{print $1, $2}')" \
#       --predicate 'subsystem == "com.sathyasankar.DualCamStudio"'
#
# or open Console.app, select the phone, and filter by that subsystem.

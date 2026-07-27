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

echo "▸ Launching…"
xcrun devicectl device process launch --device "$UDID" --terminate-existing "$BUNDLE_ID"

# ------------------------------------------------------------------ logs ----

cat <<EOF

▸ Running. Streaming capture logs — press Ctrl-C to stop.

  A healthy start-up logs a line like:
    Negotiated 1080p @30 — front 1920x1080, rear 1920x1080, hardwareCost 0.612

EOF

xcrun devicectl device console --device "$UDID" 2>/dev/null \
  | grep --line-buffered -E "DualCamStudio|Negotiated|hardwareCost|Recording|capture|Audio session"

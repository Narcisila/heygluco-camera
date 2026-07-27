#!/usr/bin/env bash
# Fast type-check of every app source file without a full Xcode build.
#
# Useful as a tight edit/verify loop: it exercises the real iOS SDK and Swift 6
# language mode, and finishes in seconds where `xcodebuild` takes minutes.
# It does not replace a real build — it skips asset catalogs, Info.plist
# processing, linking and the test targets.
set -euo pipefail

cd "$(dirname "$0")/.."

SDK="${SDK:-iphoneos}"
TARGET="${TARGET:-arm64-apple-ios18.0}"

# macOS ships bash 3.2, which has no `mapfile`; read the list the portable way.
SOURCES=()
while IFS= read -r file; do
  SOURCES+=("$file")
done < <(find Sources -name '*.swift' | sort)

if [ ${#SOURCES[@]} -eq 0 ]; then
  echo "No Swift sources found." >&2
  exit 1
fi

echo "Type-checking ${#SOURCES[@]} files against ${SDK} (${TARGET})…"
xcrun --sdk "$SDK" swiftc \
  -typecheck \
  -target "$TARGET" \
  -swift-version 6 \
  "${SOURCES[@]}"

echo "Type-check passed."

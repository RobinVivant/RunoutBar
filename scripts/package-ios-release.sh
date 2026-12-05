#!/usr/bin/env bash
# Build RunoutCompanion.app (unsigned arm64 Release) and package Runout-<version>-iOS-unsigned.ipa.
# Writes build/Runout-<version>-iOS-unsigned.ipa and its .sha256 file, and prints the ipa path.
# With a tag as the argument (v1.2.3), fails unless it matches the version in Resources/Info.plist.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -gt 1 ]]; then
  echo "Usage: scripts/package-ios-release.sh [tag]" >&2
  exit 2
fi

version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)"
if [[ $# -eq 1 && "$1" != "v$version" ]]; then
  echo "Tag $1 does not match version $version in Resources/Info.plist" >&2
  exit 1
fi

(
  cd iOS
  xcodegen generate --quiet
  xcodebuild \
    -project RunoutCompanion.xcodeproj \
    -scheme RunoutCompanion \
    -configuration Release \
    -destination "generic/platform=iOS" \
    -derivedDataPath build/release-ios \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    DEVELOPMENT_TEAM="" \
    build >&2
)

app="iOS/build/release-ios/Build/Products/Release-iphoneos/RunoutCompanion.app"
if [[ ! -d "$app" ]]; then
  echo "Expected built app at $app" >&2
  exit 1
fi

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/Payload"
cp -R "$app" "$stage/Payload/RunoutCompanion.app"

# Strip any provisioning profiles or signatures so the IPA is cleanly sideloadable/re-signable.
find "$stage/Payload/RunoutCompanion.app" \( -name "embedded.mobileprovision" -o -name "_CodeSignature" \) -prune -exec rm -rf {} +

mkdir -p build
ipa="build/Runout-$version-iOS-unsigned.ipa"
rm -f "$ipa" "$ipa.sha256"
ditto -c -k --norsrc --noextattr --keepParent "$stage/Payload" "$ipa"
(cd build && shasum -a 256 "$(basename "$ipa")" > "$(basename "$ipa").sha256")
echo "$ipa"

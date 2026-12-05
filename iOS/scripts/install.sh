#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ ! -f Config/Signing.local.xcconfig ]]; then
  echo "Missing iOS/Config/Signing.local.xcconfig." >&2
  echo "Copy Config/Signing.local.xcconfig.example and set DEVELOPMENT_TEAM = <your 10-char team ID>." >&2
  exit 1
fi

UDID="${1:-}"
CONFIG="${2:-Debug}"

if [[ -z "$UDID" ]]; then
  LISTING="$(mktemp)"
  xcrun devicectl list devices --json-output "$LISTING" >/dev/null
  UDID="$(python3 -c '
import json, sys
devices = json.load(open(sys.argv[1]))["result"]["devices"]
phones = [
    d for d in devices
    if d.get("hardwareProperties", {}).get("deviceType") == "iPhone"
    and d.get("hardwareProperties", {}).get("reality") != "simulated"
]
phones.sort(key=lambda d: d.get("connectionProperties", {}).get("tunnelState") == "unavailable")
if phones:
    print(phones[0]["hardwareProperties"]["udid"])
' "$LISTING")"
  rm -f "$LISTING"
fi

if [[ -z "$UDID" ]]; then
  echo "No physical iPhone found. Connect and unlock it, or pass UDID as first argument." >&2
  exit 1
fi

echo "Generating Xcode project..."
xcodegen generate --quiet

echo "Building RunoutCompanion ($CONFIG) for device $UDID..."
env -u SSH_CONNECTION -u SSH_CLIENT -u SSH_TTY \
  xcodebuild \
    -project RunoutCompanion.xcodeproj \
    -scheme RunoutCompanion \
    -configuration "$CONFIG" \
    -destination "id=$UDID" \
    -derivedDataPath build \
    -allowProvisioningUpdates \
    -allowProvisioningDeviceRegistration \
    build

APP_PATH="build/Build/Products/${CONFIG}-iphoneos/RunoutCompanion.app"
echo "Installing $APP_PATH to $UDID..."
xcrun devicectl device install app --device "$UDID" "$APP_PATH"

echo "Done! Installed RunoutCompanion on $UDID."

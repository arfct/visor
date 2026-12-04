#!/bin/sh
# Builds Visor for download: archives the Release configuration, has Xcode sign
# it with team TVA9Z8LD95's cloud-managed Developer ID certificate and submit
# it to the notary service, waits for the ticket, and zips the stapled app into
# dist/. This is how arfct/alchemy signs Quicksilver Pro (quicksilver-pro.sh).
#
#   scripts/release.sh [--build N]
#
# Needs Xcode signed in to an account on team TVA9Z8LD95 that may use
# Developer ID, or ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID (an App Store
# Connect API key) in its place. Publishes nothing.
set -eu

build=
while [ $# -gt 0 ]; do
  case "$1" in
    --build) build=${2:-}; shift 2 ;;
    *) echo "usage: release.sh [--build N]" >&2; exit 2 ;;
  esac
done

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root/App"
build=${build:-$(git rev-list --count HEAD)}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

auth=
if [ -n "${ASC_KEY_PATH:-}" ]; then
  auth="-authenticationKeyPath $ASC_KEY_PATH -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID"
fi

xcodegen generate --quiet
# shellcheck disable=SC2086
xcodebuild -quiet -project Visor.xcodeproj -scheme Visor -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$work/Visor.xcarchive" CURRENT_PROJECT_VERSION="$build" \
  -skipPackagePluginValidation -allowProvisioningUpdates $auth archive

cat > "$work/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>destination</key><string>upload</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>TVA9Z8LD95</string>
</dict>
</plist>
PLIST
# shellcheck disable=SC2086
xcodebuild -quiet -exportArchive -archivePath "$work/Visor.xcarchive" \
  -exportOptionsPlist "$work/export.plist" -exportPath "$work/upload" -allowProvisioningUpdates $auth

# The notary service answers in minutes; until then the export reports the
# archive as still processing. Ten minutes, then the run fails rather than hangs.
tries=0
# shellcheck disable=SC2086
until xcodebuild -exportNotarizedApp -archivePath "$work/Visor.xcarchive" \
    -exportPath "$work/notarized" -allowProvisioningUpdates $auth >/dev/null 2>&1; do
  tries=$((tries + 1))
  [ "$tries" -lt 40 ] || { echo "error: no notarization ticket after 10 minutes" >&2; exit 1; }
  sleep 15
done
xcrun stapler validate "$work/notarized/Visor.app"

mkdir -p "$root/dist"
version=$(defaults read "$work/notarized/Visor.app/Contents/Info" CFBundleShortVersionString)
zip="$root/dist/Visor-$version-$build.zip"
rm -f "$zip"
ditto -c -k --keepParent "$work/notarized/Visor.app" "$zip"
echo "$zip"

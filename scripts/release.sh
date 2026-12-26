#!/bin/sh
# Builds Visor for download: archives the Release configuration, has Xcode sign
# it with team TVA9Z8LD95's cloud-managed Developer ID certificate and submit
# it to the notary service, waits for the ticket, and zips the stapled app into
# dist/, the way arfct/alchemy signs Quicksilver Pro (quicksilver-pro.sh). It
# then signs the zip with Visor's own Sparkle EdDSA key. With --publish it puts the
# zip in the appcast on the gh-pages branch, which GitHub Pages serves
# (publish-update.sh), and every copy updates itself on its next check.
#
#   scripts/release.sh [--build N] [--publish --notes FILE]
#
# The build number comes from the commit (below). --publish refuses
# uncommitted changes, a build not above the published one, and a missing or
# empty notes file. The notes are Markdown, written for the people who install
# Visor: Sparkle's update window shows them, and a build of a commit on main
# also goes on GitHub Releases with them.
#
# Needs Xcode signed in to an account on team TVA9Z8LD95 that may use
# Developer ID, or ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID (an App Store
# Connect API key) in its place; and the Sparkle EdDSA key whose public half is
# SPARKLE_PUBLIC_KEY in App/project.yml, in the keychain under the account
# "visor" or as SPARKLE_PRIVATE_KEY.
set -eu

build=
publish=
notes=
while [ $# -gt 0 ]; do
  case "$1" in
    --build) build=${2:-}; shift 2 ;;
    --publish) publish=1; shift ;;
    --notes) notes=${2:-}; shift 2 ;;
    *) echo "usage: release.sh [--build N] [--publish --notes FILE]" >&2; exit 2 ;;
  esac
done

if [ -n "$publish" ]; then
  grep -q '[^[:space:]]' "$notes" 2>/dev/null || { echo "error: --publish needs --notes FILE, with the release notes in it" >&2; exit 1; }
  notes=$(cd "$(dirname "$notes")" && pwd)/$(basename "$notes")
fi

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root/App"
# Sparkle offers an update only when its build number is higher than the
# running copy's, comparing it a part at a time, numerically. A build of a
# commit on main is main's commit count there; a branch build is the count
# where it left main, then its own commits: 41.3 is three commits past main's
# 41, above 41 and below main's next build, 42. --build overrides it.
git -C "$root" fetch -q origin main
head=$(git -C "$root" rev-parse HEAD)
if [ -n "$publish" ] && [ -n "$(git -C "$root" status --porcelain --untracked-files=no)" ]; then
  echo "error: uncommitted changes; a published build must be a commit" >&2; exit 1
fi
stable=
if git -C "$root" merge-base --is-ancestor "$head" origin/main; then stable=1; fi
if [ -n "$publish" ] && [ -n "$stable" ]; then
  gh auth status --hostname github.com >/dev/null 2>&1 || { echo "error: gh is missing or isn't signed in, and the GitHub release needs it" >&2; exit 1; }
fi
if [ -z "$build" ]; then
  if [ -n "$stable" ]; then
    build=$(git -C "$root" rev-list --count "$head")
  else
    base=$(git -C "$root" merge-base "$head" origin/main)
    build=$(git -C "$root" rev-list --count "$base").$(git -C "$root" rev-list --count "$base..$head")
  fi
fi
echo "$build" | grep -Eq '^[0-9]+(\.[0-9]+){0,2}$' || { echo "error: --build must be up to three numbers joined by periods" >&2; exit 2; }
# 0 when build number $1 is higher than $2, comparing each part as a number.
higher() {
  awk -v a="$1" -v b="$2" 'BEGIN { n = split(a, x, "."); m = split(b, y, "."); if (m > n) n = m
    for (i = 1; i <= n; i++) { if (x[i] + 0 > y[i] + 0) exit 0; if (x[i] + 0 < y[i] + 0) exit 1 }
    exit 1 }'
}
# A release must outrank the published build, or no installed copy updates.
feed=$(sed -nE 's/^ *SUFeedURL: (.*)$/\1/p' project.yml)
if [ -n "$publish" ]; then
  published=$(curl -fsSL "$feed" | sed -nE 's/.*<sparkle:version>([0-9.]+)<.*/\1/p' | head -1)
  [ -n "$published" ] || { echo "error: couldn't read the published build from $feed" >&2; exit 1; }
  higher "$build" "$published" || { echo "error: build $build isn't higher than the published $published" >&2; exit 1; }
fi
# Kept between runs, and where Sparkle's sign_update is found.
packages=$root/.build/xcode-packages
work=$(mktemp -d)
# Xcode writes the app project's Sparkle pin into the package's Package.resolved,
# and the next `swift build` takes it out, because Package.swift has no Sparkle.
# The file goes back as it was, whether or not the build succeeds.
cp "$root/Package.resolved" "$work/Package.resolved"
trap 'cp "$work/Package.resolved" "$root/Package.resolved"; rm -rf "$work"' EXIT

auth=
if [ -n "${ASC_KEY_PATH:-}" ]; then
  auth="-authenticationKeyPath $ASC_KEY_PATH -authenticationKeyID $ASC_KEY_ID -authenticationKeyIssuerID $ASC_ISSUER_ID"
fi

xcodegen generate --quiet
# shellcheck disable=SC2086
xcodebuild -quiet -project Visor.xcodeproj -scheme Visor -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$work/Visor.xcarchive" -clonedSourcePackagesDirPath "$packages" CURRENT_PROJECT_VERSION="$build" VISOR_COMMIT="$head" \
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
zip="$root/dist/visor-$version-$build.zip"
rm -f "$zip"
ditto -c -k --keepParent "$work/notarized/Visor.app" "$zip"

# Sparkle installs only an update signed with the key whose public half is the
# app's SUPublicEDKey: the keychain's (account "visor") on a Mac,
# SPARKLE_PRIVATE_KEY in CI.
sign_update=$packages/artifacts/sparkle/Sparkle/bin/sign_update
if [ -n "${SPARKLE_PRIVATE_KEY:-}" ]; then
  signed=$(printf %s "$SPARKLE_PRIVATE_KEY" | "$sign_update" --ed-key-file - "$zip")
else
  # sign_update reading the keychain waits on an access dialog nobody sees on
  # a headless Mac; generate_keys created the key and reads it without one.
  # The export lands in $work (mode 700), which the trap removes.
  "$packages/artifacts/sparkle/Sparkle/bin/generate_keys" --account visor -x "$work/sparkle.key" >/dev/null
  signed=$("$sign_update" --ed-key-file "$work/sparkle.key" "$zip")
  rm -f "$work/sparkle.key"
fi
signature=$(printf %s "$signed" | sed -nE 's/.*sparkle:edSignature="([^"]+)".*/\1/p')
[ -n "$signature" ] || { echo "error: sign_update gave no signature" >&2; exit 1; }
echo "$zip"

if [ -n "$publish" ]; then
  # First, because it can be run again for the same build; once the appcast
  # names this build, release.sh refuses it.
  if [ -n "$stable" ]; then
    "$root/scripts/github-release.sh" "$zip" "$build" "$version" "$head" "$notes"
  fi
  "$root/scripts/publish-update.sh" "$zip" "$build" "$version" "$signature" "$notes"
fi

#!/bin/bash
# Compiles the release app for a real iPhone, unsigned. Pass a path to also pack an .ipa there.
# The public repo never packs one: it only checks that the device build works.
set -o pipefail
mkdir -p build
xcodebuild -scheme Eggiku -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' -derivedDataPath build/device \
  -clonedSourcePackagesDirPath build/spm -skipPackagePluginValidation -skipMacroValidation \
  CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" build > build/device.log 2>&1
code=$?
if [ $code -ne 0 ]; then
  grep -E '(error|fatal error):' build/device.log | sort -u | head -20 | sed "s#$PWD/##g; s#^#::error::#"
  tail -20 build/device.log
  exit $code
fi
app=build/device/Build/Products/Release-iphoneos/Eggiku.app
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Info.plist"; }
lipo -info "$app/Eggiku" | grep -q arm64 || { echo "::error::not an iPhone binary"; exit 1; }
[ "$(plist CFBundleIdentifier)" = app.eggiku.phone ] || { echo "::error::wrong bundle ID"; exit 1; }
[ "$(plist DTPlatformName)" = iphoneos ] || { echo "::error::wrong platform"; exit 1; }
echo "::notice::Eggiku $(plist CFBundleShortVersionString) ($(plist CFBundleVersion)), iOS $(plist MinimumOSVersion)+, $(du -sh "$app" | cut -f1)"
[ -n "$1" ] || exit 0
stage=$(mktemp -d)
mkdir "$stage/Payload"
ditto "$app" "$stage/Payload/Eggiku.app"
mkdir -p "$(dirname "$1")"
out="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
rm -f "$out"
(cd "$stage" && zip -qry "$out" Payload) && unzip -tq "$out"

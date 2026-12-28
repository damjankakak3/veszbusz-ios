#!/usr/bin/env bash
# Builds VezBusz.ipa for sideloading, and with --simulator a zip for Appetize.
# Needs a Mac with Xcode 27 and xcodegen. Output goes to build/.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen --quiet
mkdir -p build
version=$(sed -n 's/^ *MARKETING_VERSION: *//p' project.yml)

if [[ "${1:-}" == "--simulator" ]]; then
    xcodebuild -quiet -project VeszBusz.xcodeproj -scheme VeszBusz -configuration Release \
        -destination "generic/platform=iOS Simulator" -derivedDataPath build/dd CODE_SIGN_IDENTITY=- build
    (cd build/dd/Build/Products/Release-iphonesimulator && zip -qry "$OLDPWD/build/VezBusz-$version-simulator.zip" VezBusz.app)
    echo "build/VezBusz-$version-simulator.zip"
    exit
fi

xcodebuild -quiet -project VeszBusz.xcodeproj -scheme VeszBusz -configuration Release \
    -destination "generic/platform=iOS" -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO \
    DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES build
stage=$(mktemp -d)
mkdir "$stage/Payload"
cp -R build/dd/Build/Products/Release-iphoneos/VezBusz.app "$stage/Payload/"
app="$stage/Payload/VezBusz.app"
# Sideloading tools sign it again with the user's Apple ID, but read the
# entitlements to ask for from here.
codesign --force --sign - --entitlements Widgets/Support/Widgets.entitlements "$app/PlugIns/VeszBuszWidgets.appex"
codesign --force --sign - --entitlements App/Support/App.entitlements "$app"
(cd "$stage" && zip -qry VezBusz.ipa Payload)
# Zipping into the last one would keep the files that are gone since.
mv -f "$stage/VezBusz.ipa" "build/VezBusz-$version.ipa"
echo "build/VezBusz-$version.ipa"

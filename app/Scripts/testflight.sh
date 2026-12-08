#!/bin/zsh
# Archives the app and uploads it to App Store Connect (TestFlight, internal testing only).
# Uses the Apple ID signed in to Xcode. The build number is the UTC time, so every upload is unique.
set -euo pipefail
cd "${0:A:h}/.."
build=$(date -u +%Y%m%d%H%M)
out=${TMPDIR:-/tmp}/sauna-testflight-$build
xcodegen generate --quiet
xcodebuild -project Sauna.xcodeproj -scheme Sauna -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$out/Sauna.xcarchive" \
  -allowProvisioningUpdates CURRENT_PROJECT_VERSION=$build -quiet archive
xcodebuild -exportArchive -archivePath "$out/Sauna.xcarchive" \
  -exportOptionsPlist Config/ExportOptions-TestFlight.plist -exportPath "$out/export" \
  -allowProvisioningUpdates -quiet
echo "Hochgeladen: Build $build (Archiv: $out/Sauna.xcarchive)"

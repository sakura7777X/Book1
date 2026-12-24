#!/bin/bash
# 生成未签名的 .ipa（需要在 Mac 上、装好 Xcode 与 XcodeGen）。
set -euo pipefail
cd "$(dirname "$0")/.."
PACKAGES="${PACKAGES:-$PWD/build/packages}"
mkdir -p build/logs build/ipa
if ! xcodebuild -project LuminaReader.xcodeproj -scheme LuminaReader -configuration Release \
  -destination "generic/platform=iOS" -archivePath build/LuminaReader.xcarchive \
  -derivedDataPath build/derived-release -clonedSourcePackagesDirPath "$PACKAGES" \
  -skipPackagePluginValidation -skipMacroValidation \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  archive > build/logs/archive.log 2>&1; then
  grep -E "error:" build/logs/archive.log | sort -u | head -60
  tail -30 build/logs/archive.log
  exit 1
fi
rm -rf build/payload && mkdir -p build/payload/Payload
cp -R build/LuminaReader.xcarchive/Products/Applications/LuminaReader.app build/payload/Payload/
APP=build/payload/Payload/LuminaReader.app
/usr/libexec/PlistBuddy -c "Print :MinimumOSVersion" "$APP/Info.plist"
rm -f build/ipa/*.ipa
(cd build/payload && /usr/bin/zip -qry ../ipa/LuminaReader-unsigned.ipa Payload)
ls -lh build/ipa

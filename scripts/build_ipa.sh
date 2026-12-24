#!/bin/bash
# 生成 .ipa（需要在 Mac 上、装好 Xcode 与 XcodeGen）。不用任何证书，可直接用巨魔安装，也可以再用自己的 Apple ID 签名。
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
# 临时签名只为带上权限清单：完全没有清单时，巨魔会自动补上调试权限，iOS 16 就会要求打开“开发者模式”。
codesign --force --sign - --generate-entitlement-der --entitlements scripts/entitlements.plist "$APP"
rm -f build/ipa/*.ipa
(cd build/payload && /usr/bin/zip -qry ../ipa/LuminaReader.ipa Payload)
/usr/bin/python3 scripts/check_ipa.py build/ipa/LuminaReader.ipa

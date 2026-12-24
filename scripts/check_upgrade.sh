#!/bin/bash
# 升级检查：先装旧版、导入并读几页，再盖着装新版，确认书和进度都在。
# 用法：check_upgrade.sh 旧版源码目录 [txt|epub]（两边都已执行过 scripts/ci.sh build，且用同一台模拟器）
set -uo pipefail
cd "$(dirname "$0")/.."
OLD="$1"
KIND="${2:-txt}"
if [ "$KIND" = epub ]; then BEFORE=testEPUBFlow AFTER=testKeepsEPUBAfterUpgrade; else BEFORE=testTXTFlow AFTER=testKeepsBooksAfterUpgrade; fi
UDID="$(cat build/device.txt)"
xcrun simctl bootstatus "$UDID" -b > /dev/null
xcrun simctl uninstall "$UDID" com.local.luminareader

# 旧版自己的界面测试会导入书，跳到后面的章节再退出。
(cd "$OLD" && xcodebuild -project LuminaReader.xcodeproj -scheme LuminaReader -destination "platform=iOS Simulator,id=$UDID" \
  -derivedDataPath build/derived -clonedSourcePackagesDirPath "$PACKAGES" -skipPackagePluginValidation -skipMacroValidation \
  -only-testing:"LuminaReaderUITests/ReaderFlowTests/$BEFORE" test-without-building) | grep -E "^Test Case .*(passed|failed)|error:"

dump() {
  local data db
  data="$(xcrun simctl get_app_container "$UDID" com.local.luminareader data)"
  echo "$1：版本 $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$(xcrun simctl get_app_container "$UDID" com.local.luminareader app)/Info.plist")"
  echo "目录 $data"
  db="$(find "$data" -name "*.sqlite" | head -1)"
  sqlite3 "$db" "select title, format, filePath, coverPath from books; select * from reading_progress;" 2>&1 | cut -c1-300
  find "$data/Library" "$data/Documents" -type f \( -name "*.txt" -o -name "*.epub" -o -name "*.jpg" -o -name "*.png" \) | sed "s#$data##"
}
dump "旧版"
xcrun simctl terminate "$UDID" com.local.luminareader
xcrun simctl install "$UDID" build/derived/Build/Products/Debug-iphonesimulator/LuminaReader.app
dump "盖着装之后"

mkdir -p build/results
TEST_RUNNER_LUMINA_UPGRADE=1 xcodebuild -project LuminaReader.xcodeproj -scheme LuminaReader -destination "platform=iOS Simulator,id=$UDID" \
  -derivedDataPath build/derived -clonedSourcePackagesDirPath "$PACKAGES" -skipPackagePluginValidation -skipMacroValidation \
  -only-testing:"LuminaReaderUITests/ReaderFlowTests/$AFTER" -resultBundlePath "build/results/upgrade-$KIND.xcresult" \
  test-without-building | tee build/logs/upgrade.log | grep -E "^Test Case .*(passed|failed|skipped)|error:"
status=${PIPESTATUS[0]}
dump "新版打开之后"
exit "$status"

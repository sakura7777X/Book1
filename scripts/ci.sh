#!/bin/bash
# 云端编译用脚本：build | unit | ui | epub-ui | repeat | export
set -uo pipefail
cd "$(dirname "$0")/.."
PACKAGES="${PACKAGES:-$PWD/build/packages}"
DERIVED="$PWD/build/derived"
LOGS="$PWD/build/logs"
mkdir -p "$LOGS" build/results

# 选模拟器：可用 DEVICE_NAME 指定机型，否则取最新系统里的第一台 iPhone。
pick_device() {
  xcrun simctl list devices available -j | DEVICE_NAME="${DEVICE_NAME:-}" /usr/bin/python3 -c '
import json, os, re, sys
want = os.environ["DEVICE_NAME"]
rows = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    match = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not match: continue
    for device in devices:
        name = device["name"]
        if (want and name == want) or (not want and re.fullmatch(r"iPhone \d+", name)):
            rows.append((int(match[1]), int(match[2]), device["udid"], name))
rows.sort()
print(rows[-1][2])'
}
UDID_FILE=build/device.txt
if [ ! -s "$UDID_FILE" ]; then pick_device > "$UDID_FILE"; fi
DESTINATION="platform=iOS Simulator,id=$(cat "$UDID_FILE")"

COMMON=(-project LuminaReader.xcodeproj -scheme LuminaReader
  -derivedDataPath "$DERIVED" -clonedSourcePackagesDirPath "$PACKAGES"
  -skipPackagePluginValidation -skipMacroValidation
  CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO SWIFT_OPTIMIZATION_LEVEL=-O)

# 云端机器很慢，先把模拟器完整开机，并让 App 冷启动一次，免得第一项测试因启动超时而失败。
warm_up() {
  local udid app
  udid="$(cat "$UDID_FILE")"
  app="$DERIVED/Build/Products/Debug-iphonesimulator/LuminaReader.app"
  xcrun simctl bootstatus "$udid" -b > "$LOGS/boot.log" 2>&1
  xcrun simctl install "$udid" "$app" && xcrun simctl launch "$udid" com.local.luminareader
  # 刚开机时系统还在后台整理，机器最慢，等它缓过来再开始点。
  sleep 60
  xcrun simctl terminate "$udid" com.local.luminareader
  return 0
}

run() { # 名称 参数...
  local name="$1"; shift
  local log="$LOGS/$name.log"
  # 完整输出进日志文件，屏幕上只留测试进度。
  xcodebuild "$@" 2>&1 | tee "$log" | grep --line-buffered -E "^Test Case .*(passed|failed)|LUMINA_METRIC|: error: "
  local status=${PIPESTATUS[0]}
  if [ $status -ne 0 ]; then
    echo "::group::$name 出错的行"
    grep -E "(error:|fatal error|XCTAssert.* failed|\*\* .*FAILED|Assertion|crashed|Restarting after)" "$log" | sort -u | head -120
    echo "::endgroup::"
    if grep -q "^Restarting after" "$log"; then
      echo "::group::闪退前的输出"
      grep -B 45 -m 1 "^Restarting after" "$log" | cut -c1-600
      echo "::endgroup::"
      xcrun xcresulttool get test-results summary --path "build/results/$name.xcresult" | head -c 6000
    fi
    echo "---- 日志末尾"; tail -40 "$log"
  else
    grep -E "(Executed [0-9]+ tests|\*\* .*SUCCEEDED|LUMINA_METRIC)" "$log" | tail -60
  fi
  echo "---- 本项目的警告"
  grep -E "/Sources/.*warning:|/Tests/.*warning:" "$log" | grep -v "/packages/" | sort -u | head -40
  return $status
}

case "$1" in
  build)
    run build "${COMMON[@]}" -destination "$DESTINATION" build-for-testing
    ;;
  unit)
    warm_up
    run unit "${COMMON[@]}" -destination "$DESTINATION" \
      -only-testing:LuminaReaderTests -resultBundlePath build/results/unit.xcresult test-without-building
    ;;
  ui)
    # Intel 云端机器上，网页进程会把界面测试拖到超时，EPUB 流程改由 epub-ui 在苹果芯片上跑。
    SKIP=()
    warm_up
    if [ "$(uname -m)" = x86_64 ]; then SKIP=(-skip-testing:LuminaReaderUITests/ReaderFlowTests/testEPUBFlow -skip-testing:LuminaReaderUITests/ReaderFlowTests/testEPUBPageTurnStyles); fi
    run ui "${COMMON[@]}" -destination "$DESTINATION" -only-testing:LuminaReaderUITests ${SKIP[@]+"${SKIP[@]}"} \
      -resultBundlePath build/results/ui.xcresult test-without-building
    ;;
  epub-ui)
    warm_up
    run ui "${COMMON[@]}" -destination "$DESTINATION" -only-testing:LuminaReaderUITests/ReaderFlowTests/testEPUBFlow \
      -only-testing:LuminaReaderUITests/ReaderFlowTests/testEPUBPageTurnStyles \
      -resultBundlePath build/results/ui.xcresult test-without-building
    ;;
  # 把某一项测试连做多遍，用来查时好时坏的问题，例如：repeat LuminaReaderUITests/ReaderFlowTests/testTXTSelection 8
  repeat)
    warm_up
    run repeat "${COMMON[@]}" -destination "$DESTINATION" -only-testing:"$2" \
      -test-iterations "$3" -resultBundlePath build/results/repeat.xcresult test-without-building
    ;;
  export)
    /usr/bin/python3 scripts/print_crashes.py
    for bundle in build/results/*.xcresult; do
      [ -e "$bundle" ] || continue
      out="build/screenshots/$(basename "$bundle" .xcresult)"
      mkdir -p "$out"
      xcrun xcresulttool export attachments --path "$bundle" --output-path "$out" || continue
      /usr/bin/python3 scripts/print_screenshots.py "$out"
    done
    ;;
  *) echo "用法：$0 build|unit|ui|epub-ui|repeat|export"; exit 2 ;;
esac

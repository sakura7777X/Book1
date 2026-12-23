#!/bin/bash
# 云端编译用脚本：build | unit | ui | export
set -uo pipefail
cd "$(dirname "$0")/.."
PACKAGES="${PACKAGES:-$PWD/build/packages}"
DERIVED="$PWD/build/derived"
LOGS="$PWD/build/logs"
DEVICE="${DEVICE:-iPhone 16}"
OS_VERSION="${OS_VERSION:-18.5}"
mkdir -p "$LOGS" build/results

COMMON=(-project LuminaReader.xcodeproj -scheme LuminaReader
  -derivedDataPath "$DERIVED" -clonedSourcePackagesDirPath "$PACKAGES"
  -skipPackagePluginValidation -skipMacroValidation
  CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO)

run() { # 名称 参数...
  local name="$1"; shift
  local log="$LOGS/$name.log"
  xcodebuild "$@" > "$log" 2>&1
  local status=$?
  if [ $status -ne 0 ]; then
    echo "::group::$name 出错的行"
    grep -E "(error:|fatal error|XCTAssert.* failed|\*\* .*FAILED|Assertion|crashed|Restarting after)" "$log" | sort -u | head -120
    echo "::endgroup::"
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
    run build "${COMMON[@]}" -destination "platform=iOS Simulator,name=$DEVICE,OS=$OS_VERSION" build-for-testing
    ;;
  unit)
    run unit "${COMMON[@]}" -destination "platform=iOS Simulator,name=$DEVICE,OS=$OS_VERSION" \
      -only-testing:LuminaReaderTests -resultBundlePath build/results/unit.xcresult test-without-building
    ;;
  ui)
    run ui "${COMMON[@]}" -destination "platform=iOS Simulator,name=$DEVICE,OS=$OS_VERSION" \
      -only-testing:LuminaReaderUITests -resultBundlePath build/results/ui.xcresult test-without-building
    ;;
  export)
    for bundle in build/results/*.xcresult; do
      [ -e "$bundle" ] || continue
      out="build/screenshots/$(basename "$bundle" .xcresult)"
      mkdir -p "$out"
      xcrun xcresulttool export attachments --path "$bundle" --output-path "$out" || true
    done
    ;;
  *) echo "用法：$0 build|unit|ui|export"; exit 2 ;;
esac

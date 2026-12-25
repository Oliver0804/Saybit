#!/bin/bash
# 在隔離的家目錄跑 macOS 單元測試：不啟動 App，也不碰使用者實際的 Saybit 日誌、歷史與設定。
# 用法：scripts/test-isolated.sh [DerivedData 路徑]
set -euo pipefail
cd "$(dirname "$0")/.."
DD="${1:-/tmp/saybit-test-dd}"
xcodebuild build-for-testing -project speakertpyer.xcodeproj -scheme Saybit -destination 'platform=macOS' \
  -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO -quiet

PRODUCTS="$DD/Build/Products/Debug"
APP="$PRODUCTS/Saybit.app/Contents"
DEV="$(xcode-select -p)"
PLATFORM="$DEV/Platforms/MacOSX.platform/Developer"
RUN="$(mktemp -d)"
trap 'rm -rf "$RUN"' EXIT
mkdir "$RUN/home"
# Core Data 模型從 Bundle.main 載入，所以要跟 xctest 放在一起
cp "$(xcrun -f xctest)" "$RUN/"
cp -R "$APP/Resources/speakertpyer.momd" "$RUN/"

# 只改 HOME 不夠：UserDefaults 由系統的 cfprefsd 代寫，仍會寫到真實家目錄。
# 用 sandbox 擋掉 cfprefsd，並禁止寫入真實的 ~/Library。DYLD_* 要由 env 設定，否則會被系統程式清掉。
PROFILE="(version 1)(allow default)
(deny mach-lookup (global-name \"com.apple.cfprefsd.agent\") (global-name \"com.apple.cfprefsd.daemon\"))
(deny file-write* (subpath \"$HOME/Library\"))"

sandbox-exec -p "$PROFILE" /usr/bin/env \
  CFFIXED_USER_HOME="$RUN/home" HOME="$RUN/home" SAYBIT_ISOLATED_TESTS=1 \
  DYLD_INSERT_LIBRARIES="$APP/MacOS/Saybit.debug.dylib" \
  DYLD_FRAMEWORK_PATH="$PRODUCTS:$PLATFORM/Library/Frameworks:$DEV/../SharedFrameworks:$PLATFORM/Library/PrivateFrameworks" \
  DYLD_LIBRARY_PATH="$PLATFORM/usr/lib" \
  "$RUN/xctest" "$APP/PlugIns/speakertpyerTests.xctest"

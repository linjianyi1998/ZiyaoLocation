#!/usr/bin/env bash
#
# 知遥定位 · 本地 / CI 通用构建脚本（需要 macOS + Xcode）
# 产出：
#   build/ZiyaoLocation.dylib                       （arm64 单架构，codesign/ldid 伪签）
#   build/ZiyaoLocation-hookonly.dylib              （排障版：仅 Hook，无悬浮窗）
#   build/ZiyaoLocation-diag1-config.dylib          （排障：只初始化配置 NSUserDefaults）
#   build/ZiyaoLocation-diag2-emptyview.dylib       （排障：只给钉钉窗口加透明空视图）
#   build/ZiyaoLocation-diag3-uiheld.dylib          （排障：只构建悬浮界面但不挂窗口）
#   build/ZiyaoLocation_<ver>_iphoneos-arm64.deb    （Dopamine / 无根越狱安装包）
#   build/ZiyaoLocation_<ver>.zip                   （dylib + 过滤 plist，手动安装用）
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

NAME="ZiyaoLocation"
VERSION="1.3.0"
BUNDLE_ID="com.zhiyao.zllocation"
MIN_IOS="14.0"

OUT="$ROOT/build"
STAGE="$ROOT/build/stage"
rm -rf "$OUT"
mkdir -p "$OUT" "$STAGE"

if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
  echo "error: 未找到 Xcode iOS SDK（本脚本只能在 macOS + Xcode 环境运行）" >&2
  exit 1
fi

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
echo "==> SDK: $SDK"

COMMON_FLAGS=(
  -fobjc-arc
  -O2
  -Wall
  -Wno-unused-function
  -Wno-deprecated-declarations
  -isysroot "$SDK"
  -miphoneos-version-min="$MIN_IOS"
  -I"$ROOT/src"
  -F"$SDK/System/Library/Frameworks"
  -framework Foundation
  -framework UIKit
  -framework CoreLocation
  -framework CoreGraphics
  -framework QuartzCore
  -framework MapKit
)

SRC_FILES=("$ROOT/src"/*.m)

build_variant() {
  local outname="$1"
  shift
  echo "==> 编译 $outname ..."
  xcrun --sdk iphoneos clang -arch arm64 "${COMMON_FLAGS[@]}" "$@" \
    -dynamiclib -install_name "@executable_path/Frameworks/$outname" \
    -o "$OUT/$outname" \
    "${SRC_FILES[@]}"
}

# 只产出 arm64 单架构（钉钉主程序为 arm64；单架构体积更小、避免胖二进制切片问题）
build_variant "$NAME.dylib"
# 排障版：只安装 Hook，不创建任何界面（ZL_DISABLE_OVERLAY）
build_variant "$NAME-hookonly.dylib" -DZL_DISABLE_OVERLAY
# 分段排障（ZL_DIAG_MODE=1/2/3）
build_variant "$NAME-diag1-config.dylib" -DZL_DIAG_MODE=1
build_variant "$NAME-diag2-emptyview.dylib" -DZL_DIAG_MODE=2
build_variant "$NAME-diag3-uiheld.dylib" -DZL_DIAG_MODE=3

if command -v ldid >/dev/null 2>&1; then
  echo "==> 伪签名 (ldid -S) ..."
  for sign_target in "$OUT"/*.dylib; do
    ldid -S "$sign_target"
  done
elif command -v codesign >/dev/null 2>&1; then
  echo "==> 伪签名 (codesign ad-hoc) ..."
  for sign_target in "$OUT"/*.dylib; do
    codesign --force --sign - "$sign_target"
  done
else
  echo "==> 未找到签名工具，跳过伪签名（真机注入前必须签名）"
fi

echo "==> 打包 .deb ..."
PKG_DIR="$STAGE/pkg"
INJECT_DIR="$PKG_DIR/var/jb/Library/TweakInject"
mkdir -p "$INJECT_DIR" "$PKG_DIR/DEBIAN"
cp "$OUT/$NAME.dylib" "$INJECT_DIR/$NAME.dylib"
cp "$ROOT/$NAME.plist" "$INJECT_DIR/$NAME.plist"
chmod 0755 "$INJECT_DIR/$NAME.dylib"
chmod 0644 "$INJECT_DIR/$NAME.plist"

SIZE="$(du -sk "$INJECT_DIR" | cut -f1)"
cat > "$PKG_DIR/DEBIAN/control" <<EOF
Package: $BUNDLE_ID
Name: 知遥定位（钉钉）
Version: $VERSION
Architecture: iphoneos-arm64
Description: 钉钉 9.0.2 虚拟定位插件，悬浮窗可视化操作（作者：知遥）
Maintainer: 知遥 <linjianyi1998@users.noreply.github.com>
Author: 知遥
Section: Tweaks
Depends: firmware (>= 14.0)
Installed-Size: $SIZE
EOF
chmod 0644 "$PKG_DIR/DEBIAN/control"

DEB_PATH="$OUT/${NAME}_${VERSION}_iphoneos-arm64.deb"
python3 "$ROOT/scripts/make_deb.py" "$PKG_DIR" "$DEB_PATH"

echo "==> 打包 .zip ..."
ZIP_DIR="$STAGE/zip"
mkdir -p "$ZIP_DIR"
cp "$OUT/$NAME.dylib" "$ZIP_DIR/$NAME.dylib"
cp "$ROOT/$NAME.plist" "$ZIP_DIR/$NAME.plist"
( cd "$ZIP_DIR" && zip -q "$OUT/${NAME}_${VERSION}.zip" "$NAME.dylib" "$NAME.plist" )

echo ""
echo "==> 构建完成："
echo "    $OUT/$NAME.dylib"
echo "    $OUT/$NAME-hookonly.dylib"
echo "    $OUT/$NAME-diag1-config.dylib"
echo "    $OUT/$NAME-diag2-emptyview.dylib"
echo "    $OUT/$NAME-diag3-uiheld.dylib"
echo "    $DEB_PATH"
echo "    $OUT/${NAME}_${VERSION}.zip"
ls -lh "$OUT"/*.dylib "$DEB_PATH" "$OUT/${NAME}_${VERSION}.zip"

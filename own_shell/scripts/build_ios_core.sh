#!/usr/bin/env bash
# 在 macOS + Xcode 环境下构建自研核心 iOS 静态库（真机 + 模拟器）并打包为 XCFramework。
# 用法：在仓库根目录执行 bash own_shell/scripts/build_ios_core.sh
# 环境变量：
#   IOS_CORE_DEVICE_ONLY=1  只构建真机切片并复制到 ios/Frameworks（CI 免签名编译用，跳过模拟器与 XCFramework）
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OWN_SHELL_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$OWN_SHELL_DIR/.." && pwd)"
CORE_DIR="$REPO_ROOT/xiaobaopu_core"
OUT_DIR="$OWN_SHELL_DIR/ios/Frameworks"
BUILD_TMP="$CORE_DIR/target/ios-xcframework"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "此脚本仅能在 macOS 上运行（需要 Xcode 工具链）。" >&2
  exit 1
fi

# 静态库不能裁剪导出符号，否则 App 链接时会找不到 FRB 的 C 符号。
export CARGO_PROFILE_RELEASE_STRIP=none

rustup target add aarch64-apple-ios
cd "$CORE_DIR"
cargo build --release --target aarch64-apple-ios
DEVICE_LIB="$CORE_DIR/target/aarch64-apple-ios/release/libxiaobaopu_core.a"
mkdir -p "$OUT_DIR" "$BUILD_TMP"
cp -f "$DEVICE_LIB" "$OUT_DIR/libxiaobaopu_core_device.a"

if [[ "${IOS_CORE_DEVICE_ONLY:-0}" == "1" ]]; then
  echo "IOS_CORE_DEVICE_ONLY=1：已复制真机静态库到 $OUT_DIR/libxiaobaopu_core_device.a"
  echo "跳过模拟器切片与 XCFramework（CI 免签名编译用）。"
  exit 0
fi

rustup target add aarch64-apple-ios-sim x86_64-apple-ios
cargo build --release --target aarch64-apple-ios-sim
cargo build --release --target x86_64-apple-ios

rm -rf "$BUILD_TMP" "$OUT_DIR/XiaobaopuCore.xcframework"
mkdir -p "$BUILD_TMP" "$OUT_DIR"
SIM_ARM64_LIB="$CORE_DIR/target/aarch64-apple-ios-sim/release/libxiaobaopu_core.a"
SIM_X64_LIB="$CORE_DIR/target/x86_64-apple-ios/release/libxiaobaopu_core.a"

lipo -create "$SIM_ARM64_LIB" "$SIM_X64_LIB" -output "$BUILD_TMP/libxiaobaopu_core_sim.a"
cp -f "$BUILD_TMP/libxiaobaopu_core_sim.a" "$OUT_DIR/libxiaobaopu_core_sim.a"

xcodebuild -create-xcframework \
  -library "$DEVICE_LIB" \
  -library "$BUILD_TMP/libxiaobaopu_core_sim.a" \
  -output "$OUT_DIR/XiaobaopuCore.xcframework"

echo "已生成: $OUT_DIR/XiaobaopuCore.xcframework"
echo "并已复制: $OUT_DIR/libxiaobaopu_core_device.a / libxiaobaopu_core_sim.a"
echo "下一步：Xcode 打开 Runner.xcworkspace，配置签名后真机验证。"

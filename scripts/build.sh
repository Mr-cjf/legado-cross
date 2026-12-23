#!/usr/bin/env bash
# legado-cross 构建入口（macOS / Linux / Git Bash）
# 用法:
#   scripts/build.sh <android|ios|windows|macos|linux|harmony> [debug|release] [target-platform]
# 环境变量:
#   FLUTTER                  flutter 可执行文件（默认 PATH 中的 flutter）
#   FLUTTER_STORAGE_BASE_URL Android engine 制品源（缺失当前版本制品时自动回退官方源）
#   FLUTTER_OHOS_SDK         Flutter-OH SDK 根目录（harmony 用）
set -euo pipefail

PLATFORM="${1:-}"
MODE="${2:-debug}"
TARGET_PLATFORM="${3:-}"
FLUTTER_BIN="${FLUTTER:-flutter}"
OFFICIAL_STORAGE="https://storage.googleapis.com"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "$SCRIPT_DIR/../apps/reader" && pwd)"

usage() {
  echo "用法: scripts/build.sh <android|ios|windows|macos|linux|harmony> [debug|release] [target-platform]" >&2
  exit 2
}

[[ -n "$PLATFORM" ]] || usage
[[ "$MODE" == "debug" || "$MODE" == "release" ]] || usage

run() {
  echo "> $*"
  "$@"
}

cd "$APP_DIR"

case "$PLATFORM" in
  android)
    # 探测当前 FLUTTER_STORAGE_BASE_URL 是否有当前版本的 engine 制品，缺失则回退官方源
    if [[ -n "${FLUTTER_STORAGE_BASE_URL:-}" ]]; then
      FLUTTER_PATH="$(command -v "$FLUTTER_BIN" || true)"
      STAMP_FILE="$(dirname "$(dirname "$FLUTTER_PATH")")/bin/cache/engine.stamp"
      if [[ -f "$STAMP_FILE" ]]; then
        STAMP="$(tr -d '[:space:]' < "$STAMP_FILE")"
        CODE="$(curl -s -o /dev/null -w '%{http_code}' -I --max-time 15 \
          "${FLUTTER_STORAGE_BASE_URL%/}/download.flutter.io/io/flutter/flutter_embedding_debug/1.0.0-${STAMP}/flutter_embedding_debug-1.0.0-${STAMP}.pom" || true)"
        if [[ "$CODE" != "200" ]]; then
          echo "警告: FLUTTER_STORAGE_BASE_URL=${FLUTTER_STORAGE_BASE_URL} 缺少当前 Flutter 版本的 engine 制品（HTTP ${CODE}），回退 ${OFFICIAL_STORAGE}" >&2
          export FLUTTER_STORAGE_BASE_URL="$OFFICIAL_STORAGE"
        fi
      fi
    fi
    ARGS=(build apk "--$MODE")
    [[ -n "$TARGET_PLATFORM" ]] && ARGS+=(--target-platform "$TARGET_PLATFORM")
    run "$FLUTTER_BIN" "${ARGS[@]}"
    echo "产物目录: build/app/outputs/flutter-apk/"
    ;;
  ios)
    [[ "$(uname -s)" == "Darwin" ]] || { echo "iOS 构建需在 macOS 上执行（需要 Xcode）。" >&2; exit 1; }
    run "$FLUTTER_BIN" build ios "--$MODE" --no-codesign
    echo "产物目录: build/ios/iphoneos/"
    ;;
  windows)
    run "$FLUTTER_BIN" build windows "--$MODE"
    echo "产物目录: build/windows/x64/runner/"
    ;;
  macos)
    [[ "$(uname -s)" == "Darwin" ]] || { echo "macOS 构建需在 macOS 上执行（需要 Xcode）。" >&2; exit 1; }
    run "$FLUTTER_BIN" build macos "--$MODE"
    echo "产物目录: build/macos/Build/Products/"
    ;;
  linux)
    [[ "$(uname -s)" == "Linux" ]] || { echo "Linux 构建需在 Linux 上执行（需要 clang/cmake/ninja/libgtk-3-dev）。" >&2; exit 1; }
    run "$FLUTTER_BIN" build linux "--$MODE"
    echo "产物目录: build/linux/x64/runner/"
    ;;
  harmony)
    SDK="${FLUTTER_OHOS_SDK:-}"
    [[ -n "$SDK" && -d "$SDK/bin" ]] || { echo "缺少 Flutter-OH SDK：请设置 FLUTTER_OHOS_SDK（CPF-Flutter/flutter_flutter 检出目录）。" >&2; exit 1; }
    [[ -d "$APP_DIR/ohos" ]] || { echo "缺少 apps/reader/ohos 平台工程：需在 Flutter-OH SDK 下执行 flutter create --platforms ohos . 生成。" >&2; exit 1; }
    [[ -n "${DEVECO_SDK_HOME:-}" || -n "$(command -v hvigorw || true)" ]] || { echo "缺少 HarmonyOS 工具链：请安装 DevEco Studio 或 Command Line Tools 并配置 DEVECO_SDK_HOME、hvigorw、ohpm、hdc。" >&2; exit 1; }
    ARGS=(build hap "--$MODE")
    [[ -n "$TARGET_PLATFORM" ]] && ARGS+=(--target-platform "$TARGET_PLATFORM")
    run "$SDK/bin/flutter" "${ARGS[@]}"
    echo "产物目录: ohos/entry/build/default/outputs/default/"
    ;;
  *)
    usage
    ;;
esac

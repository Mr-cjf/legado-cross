#!/usr/bin/env bash
# legado-cross 构建入口（macOS / Linux / Git Bash）
# 用法:
#   scripts/build.sh <android|ios|windows|macos|linux|harmony> [debug|release] [target-platform]
# 环境变量:
#   FLUTTER                  flutter 可执行文件（默认 PATH 中的 flutter）
#   FLUTTER_STORAGE_BASE_URL Android engine 制品源（缺失当前版本制品时自动回退官方源）
#   FLUTTER_OHOS_SDK         Flutter-OH SDK 根目录（harmony 用）
# 版本注入:
#   从 apps/reader/pubspec.yaml 的 version 读取（含 +build），
#   以 --dart-define=APP_VERSION=<version> 传给 flutter build（android/ios/windows/macos/linux）。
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

# 从 apps/reader/pubspec.yaml 读取 version（含 +build），供 --dart-define=APP_VERSION 注入。
read_app_version() {
  local version
  version="$(awk '/^version:[[:space:]]/ {print $2; exit}' "$APP_DIR/pubspec.yaml")"
  if [[ ! "$version" =~ ^[0-9][0-9A-Za-z.+-]*$ ]]; then
    echo "无法从 apps/reader/pubspec.yaml 读取应用版本。" >&2
    exit 1
  fi
  printf '%s' "$version"
}

APP_VERSION="$(read_app_version)"
VERSION_DEFINE="--dart-define=APP_VERSION=$APP_VERSION"

cd "$APP_DIR"

# Android 内嵌原生 Node CLI 运行器（Gradle preBuild 调用 scripts/dsh/android_node/build_android_node.py）的本地准备提示。
# 仅输出提示、不阻止构建：NDK 缺失时由 Android Gradle Plugin 自动安装，Python 版本问题由脚本/Gradle 报错。
show_android_node_hints() {
  local py="${LEGADO_PYTHON:-python3}"
  if ! command -v "$py" >/dev/null 2>&1; then
    echo "提示: 未找到 Python（$py）；Android 内嵌 Node CLI 需要 Python 3.10+（仅标准库），请安装 Python 3 或设置 LEGADO_PYTHON。" >&2
  else
    local ver rc=0
    ver="$("$py" -c 'import sys; v = sys.version_info; print("%d.%d" % v[:2]); sys.exit(0 if v >= (3, 10) else 1)' 2>/dev/null)" || rc=$?
    if [[ -z "$ver" ]]; then
      echo "提示: 无法执行 Python（$py）；请确认 LEGADO_PYTHON 指向可用的 Python 3.10+。" >&2
    elif [[ $rc -ne 0 ]]; then
      echo "提示: Python $ver 低于 3.10；Android 内嵌 Node CLI 构建脚本需要 Python 3.10+。" >&2
    fi
  fi
  if [[ -z "${ANDROID_NDK_HOME:-}" && -z "${ANDROID_NDK_ROOT:-}" && -z "${NDK_HOME:-}" ]]; then
    echo "提示: Android 内嵌 Node CLI 需要 NDK 28.2.13676358；脚本会从 ANDROID_HOME/ndk 或 local.properties 查找，缺失时由 Gradle 自动安装。"
  fi
  echo "提示: nodejs-mobile 发行包缓存: ${LEGADO_NODEJS_MOBILE_CACHE:-$HOME/.cache/legado-cross/nodejs-mobile}（可用 LEGADO_NODEJS_MOBILE_CACHE 覆盖，可跨构建复用）"
}

case "$PLATFORM" in
  android)
    show_android_node_hints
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
    ARGS=(build apk "--$MODE" "$VERSION_DEFINE")
    [[ -n "$TARGET_PLATFORM" ]] && ARGS+=(--target-platform "$TARGET_PLATFORM")
    run "$FLUTTER_BIN" "${ARGS[@]}"
    echo "产物目录: build/app/outputs/flutter-apk/"
    ;;
  ios)
    [[ "$(uname -s)" == "Darwin" ]] || { echo "iOS 构建需在 macOS 上执行（需要 Xcode）。" >&2; exit 1; }
    run "$FLUTTER_BIN" build ios "--$MODE" --no-codesign "$VERSION_DEFINE"
    echo "产物目录: build/ios/iphoneos/"
    ;;
  windows)
    run "$FLUTTER_BIN" build windows "--$MODE" "$VERSION_DEFINE"
    echo "产物目录: build/windows/x64/runner/"
    ;;
  macos)
    [[ "$(uname -s)" == "Darwin" ]] || { echo "macOS 构建需在 macOS 上执行（需要 Xcode）。" >&2; exit 1; }
    run "$FLUTTER_BIN" build macos "--$MODE" "$VERSION_DEFINE"
    echo "产物目录: build/macos/Build/Products/（release 为 Release/legado_cross.app，debug 为 Debug/legado_cross.app）"
    ;;
  linux)
    [[ "$(uname -s)" == "Linux" ]] || { echo "Linux 构建需在 Linux 上执行（需要 clang/cmake/ninja/libgtk-3-dev）。" >&2; exit 1; }
    run "$FLUTTER_BIN" build linux "--$MODE" "$VERSION_DEFINE"
    echo "产物目录: build/linux/x64/$MODE/bundle/"
    ;;
  harmony)
    SDK="${FLUTTER_OHOS_SDK:-}"
    [[ -n "$SDK" && -d "$SDK/bin" ]] || { echo "缺少 Flutter-OH SDK：请设置 FLUTTER_OHOS_SDK（CPF-Flutter/flutter_flutter 检出目录）。" >&2; exit 1; }
    [[ -d "$APP_DIR/ohos" ]] || { echo "缺少 apps/reader/ohos 平台工程：需在 Flutter-OH SDK 下执行 flutter create --platforms ohos . 生成。" >&2; exit 1; }
    [[ -n "${DEVECO_SDK_HOME:-}" || -n "$(command -v hvigorw || true)" ]] || { echo "缺少 HarmonyOS 工具链：请安装 DevEco Studio 或 Command Line Tools 并配置 DEVECO_SDK_HOME、hvigorw、ohpm、hdc。" >&2; exit 1; }
    ARGS=(build hap "--$MODE")
    [[ -n "$TARGET_PLATFORM" ]] && ARGS+=(--target-platform "$TARGET_PLATFORM")
    run "$SDK/bin/flutter" "${ARGS[@]}"
    echo "产物目录: build/ohos/hap/（签名 entry-default-signed.hap，未签名 entry-default-unsigned.hap）"
    ;;
  *)
    usage
    ;;
esac

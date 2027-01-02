#!/usr/bin/env bash
# 覆盖翻页跟手拖动（cover-page-drag）：一键复跑 widget 回归测试并落盘日志。
#
# 背景：按 AGENTS.md 第 92 行，仓库日常不保留 Flutter 测试（apps/reader/test 不常驻）。
# 本脚本把同目录的 cover_page_drag_test.dart.src 临时拷进 apps/reader/test 跑完即删，
# 测试日志写入同目录 test-log.txt。不联网、不读写用户数据（测试自带离线夹具）。
#
# 用法：bash docs/evidence/cover-page-drag/run_cover_drag_test.sh
# 可选：FLUTTER=/path/to/flutter bash docs/evidence/cover-page-drag/run_cover_drag_test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
APP="$ROOT/apps/reader"
SRC="$HERE/cover_page_drag_test.dart.src"
LOG="$HERE/test-log.txt"

# Flutter：优先环境变量 FLUTTER，其次 PATH 里的 flutter，最后回退到本机检出路径。
if [ -z "${FLUTTER:-}" ]; then
  if command -v flutter >/dev/null 2>&1; then
    FLUTTER="$(command -v flutter)"
  else
    FLUTTER="/tmp/flutter-src/bin/flutter"
  fi
fi
if [ ! -x "$FLUTTER" ]; then
  echo "找不到可执行的 flutter：$FLUTTER（可用 FLUTTER=... 指定）" >&2
  exit 127
fi

# 退出时（无论成功失败）只清掉本次拷入的测试文件，不做整目录 rm -rf：
# main 在 1.0.39+41 多角色阅读（PR #136）之后于 apps/reader/test 下新增了随仓测试文件，
# 整目录删除会误删它们。目录若由本脚本创建且已空，则一并移除（跑完不留痕）。
CREATED_TEST_DIR=0
cleanup() {
  rm -f "$APP/test/cover_page_drag_test.dart"
  if [ "$CREATED_TEST_DIR" = "1" ]; then
    rmdir "$APP/test" 2>/dev/null || true
  fi
}
trap cleanup EXIT

if [ ! -d "$APP/test" ]; then
  mkdir -p "$APP/test"
  CREATED_TEST_DIR=1
fi
cp "$SRC" "$APP/test/cover_page_drag_test.dart"

cd "$APP"
"$FLUTTER" test --no-pub test/cover_page_drag_test.dart --reporter expanded 2>&1 | tee "$LOG"

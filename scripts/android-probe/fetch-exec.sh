#!/usr/bin/env bash
# fetch-exec.sh — 下载并组装「Android PRoot spike」所需的执行资源。
#
# 重要（合规）：本脚本抓取的 PRoot / rootfs / dsh runtime 均**不得提交进仓库**，
# 只输出到临时目录（WSL 侧或 Windows 侧临时目录），仅用于技术探测。
#   - PRoot (Termux 补丁版): GPL-2.0，含 Termux patches
#   - Ubuntu base rootfs: 含 GPL 组件 + Ubuntu 商标要求
#   - deepseek-harness-runtime: 见其 THIRD_PARTY_NOTICES
#
# 用法（WSL Ubuntu-24.04）：
#   ./fetch-exec.sh [OUT_DIR]
# 默认 OUT_DIR（WSL）：Windows 用户临时目录下的 legado-wave7/android-probe
#   （经 /mnt/c/Users/<Windows 用户名>/AppData/Local/Temp/...）；
#   非 WSL 或取不到 Windows 用户名时回退 ${TMPDIR:-/tmp}/legado-wave7/android-probe
# 依赖: curl, dpkg-deb, sha256sum, python3 (zipfile 解包)
set -euo pipefail

win_user="${USERNAME:-}"
if [ -z "$win_user" ] && command -v cmd.exe >/dev/null 2>&1; then
  win_user="$(cmd.exe /c 'echo %USERNAME%' 2>/dev/null | tr -d '\r' || true)"
fi
if [ -n "$win_user" ] && [ -d "/mnt/c/Users/$win_user/AppData/Local/Temp" ]; then
  DEFAULT_OUT="/mnt/c/Users/$win_user/AppData/Local/Temp/legado-wave7/android-probe"
else
  DEFAULT_OUT="${TMPDIR:-/tmp}/legado-wave7/android-probe"
fi
OUT="${1:-$DEFAULT_OUT}"
mkdir -p "$OUT"

# ---------- 固定 URL + SHA-256（上游版本固定，便于复核） ----------
ROOTFS_URL="https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release/ubuntu-base-24.04.5-base-amd64.tar.gz"
ROOTFS_FILE="ubuntu-base-24.04.5-base-amd64.tar.gz"
ROOTFS_SHA="e77b6f10c2590cef872b33ee9f635a0e3fd1f57fb074c0e52b5c7f56147a0c86"

# Termux 官方仓库（packages.termux.dev）— 预编译 x86_64/android 二进制
TERMUX_POOL="https://packages.termux.dev/apt/termux-main/pool/main"
PROOT_DEB="proot_5.1.107.105_x86_64.deb"
PROOT_URL="$TERMUX_POOL/p/proot/$PROOT_DEB"
PROOT_SHA="34ffe5451db21351365202c4932b0713d668628c34aad4a04046fe2dacc9e388"

TALLOC_DEB="libtalloc_2.6.0_x86_64.deb"
TALLOC_URL="$TERMUX_POOL/libt/libtalloc/$TALLOC_DEB"
TALLOC_SHA="55769ac31bb6ff4ac4ef3df9e12d4d78a48ac788047d3b45581bdcf577c93fff"

SHMEM_DEB="libandroid-shmem_0.7_x86_64.deb"
SHMEM_URL="$TERMUX_POOL/liba/libandroid-shmem/$SHMEM_DEB"
SHMEM_SHA="ffa9e4c87467b158b148d0ff92dda796aa038276c2075af3269cdcdb06f25797"

# dsh runtime（PyPI: deepseek-harness-runtime-bin==0.3.0rc2）
PYPI_JSON="https://pypi.org/pypi/deepseek-harness-runtime-bin/0.3.0rc2/json"
WHEEL_TAG="manylinux_2_28_x86_64"
RUNTIME_EXE="deepseek-harness-sdk-runtime-linux-x64"
RUNTIME_RG="deepseek-harness-sdk-runtime-linux-x64-rg"

fetch() { # fetch <url> <file> <sha256>
  local url="$1" file="$2" sha="$3"
  if [ ! -f "$OUT/$file" ]; then
    echo "[fetch] $url"
    curl -fL --retry 3 --retry-delay 2 -o "$OUT/$file.part" "$url"
    mv "$OUT/$file.part" "$OUT/$file"
  else
    echo "[cache] $file"
  fi
  local got
  got=$(sha256sum "$OUT/$file" | awk '{print $1}')
  if [ "$got" != "$sha" ]; then
    echo "[sha256 MISMATCH] $file"; echo "  want $sha"; echo "  got  $got"; exit 1
  fi
  echo "[sha256 ok] $file"
}

fetch "$ROOTFS_URL" "$ROOTFS_FILE" "$ROOTFS_SHA"
fetch "$PROOT_URL"  "$PROOT_DEB"  "$PROOT_SHA"
fetch "$TALLOC_URL" "$TALLOC_DEB" "$TALLOC_SHA"
fetch "$SHMEM_URL"  "$SHMEM_DEB"  "$SHMEM_SHA"

# ---------- runtime wheel：从 PyPI JSON 取 URL 与 sha256 ----------
WHEEL_FILE="runtime-x86_64.whl"
if [ ! -f "$OUT/$WHEEL_FILE" ]; then
  meta=$(curl -fsSL "$PYPI_JSON")
  url_sha=$(META="$meta" python3 - "$WHEEL_TAG" <<'PY'
import json,os,sys
tag=sys.argv[1]
d=json.loads(os.environ["META"])
for f in d["urls"]:
    if tag in f["filename"] and f["filename"].endswith(".whl"):
        print(f["url"], f["digests"]["sha256"]); break
else:
    sys.exit("no wheel for tag: "+tag)
PY
)
  set -- $url_sha
  curl -fL --retry 3 -o "$OUT/$WHEEL_FILE.part" "$1"
  mv "$OUT/$WHEEL_FILE.part" "$OUT/$WHEEL_FILE"
fi
echo "[wheel] $WHEEL_FILE $(stat -c%s "$OUT/$WHEEL_FILE")B sha256=$(sha256sum "$OUT/$WHEEL_FILE" | awk '{print $1}')"

# ---------- 解 deb / wheel ----------
rm -rf "$OUT/xtract" "$OUT/wheelsrc"
mkdir -p "$OUT/xtract"
for d in proot libtalloc libandroid-shmem; do
  mkdir -p "$OUT/xtract/$d"
  dpkg-deb -x "$OUT/${d}_"*_x86_64.deb "$OUT/xtract/$d"
done
python3 - "$OUT/$WHEEL_FILE" "$OUT/wheelsrc" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    z.extractall(sys.argv[2])
PY

# ---------- 组装 jniLibs（模拟 dsh-Go 的 jniLibs + useLegacyPackaging 方案） ----------
J="$OUT/jniLibs/x86_64"
rm -rf "$OUT/jniLibs"; mkdir -p "$J"
P="$OUT/xtract/proot/data/data/com.termux/files/usr"
cp "$P/bin/proot"                          "$J/libproot.so"
cp "$P/libexec/proot/loader"               "$J/libprootloader.so"
cp "$OUT/xtract/libtalloc/data/data/com.termux/files/usr/lib/libtalloc.so.2.6.0" "$J/libtalloc.so"
cp "$OUT/xtract/libandroid-shmem/data/data/com.termux/files/usr/lib/libandroid-shmem.so" "$J/libandroid-shmem.so"

# Termux proot 的 NEEDED 是 libtalloc.so.2；jniLibs 里文件必须叫 libtalloc.so
# → 等长替换 DT_NEEDED 字符串（字节数不变，不破坏 ELF 结构）。
python3 - "$J/libproot.so" <<'PY'
import sys
p=sys.argv[1]
b=open(p,'rb').read()
old=b'libtalloc.so.2\x00'; new=b'libtalloc.so\x00\x00\x00'
print('libtalloc.so.2 occurrences:', b.count(old))
assert b.count(old)==1, 'unexpected DT_NEEDED occurrences'
open(p,'wb').write(b.replace(old,new))
PY
chmod 755 "$J"/*.so

# ---------- 输出清单 ----------
echo
echo "=== staged jniLibs ($OUT/jniLibs/x86_64) ==="
ls -l "$J"
echo "=== runtime ($OUT/wheelsrc/deepseek_harness_runtime/runtime) ==="
ls -l "$OUT/wheelsrc/deepseek_harness_runtime/runtime"
echo "=== sha256 ==="
sha256sum "$J"/*.so \
  "$OUT/wheelsrc/deepseek_harness_runtime/runtime/$RUNTIME_EXE" \
  "$OUT/wheelsrc/deepseek_harness_runtime/runtime/$RUNTIME_RG" \
  "$OUT/$ROOTFS_FILE"
echo
echo "下一步："
echo "  1) Windows 侧构建（jniLibs 指向 $OUT/jniLibs）："
echo "     flutter build apk --debug --target-platform android-x64 -PprobeTargetSdk=35 -PprobeJniLibs=<OUT>/jniLibs"
echo "  2) 把 rootfs/runtime 推到设备暂存区："
echo "     adb push <OUT>/$ROOTFS_FILE /data/local/tmp/probe/rootfs.tar.gz"
echo "     adb push <OUT>/wheelsrc/.../$RUNTIME_EXE /data/local/tmp/probe/opt/dsh/"
echo "  3) 用 run-probe.ps1 安装、注入、运行并收集证据。"
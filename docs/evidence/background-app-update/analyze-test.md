# 全量 analyze / test 与脚本验证（修复后最终复审）

- 日期：2027-01-01（03:38–03:54 复审；其中 03:50–03:54 为双模式导入缺陷修复后复跑；前次记录 03:15–03:25）
- 分支：`feature/background-app-update`（worktree：`.dsh/gitworktree/feature-设计应用图标`，HEAD `cee1fec111b1871618aa5758dbad40b6e16a033d`）
- 环境：Windows、Flutter 3.50.1（stable，revision `ae9b586f34`）、Dart 3.14.0、Python 3.12.10、Node v26.15.1
- 结论：
  - `flutter analyze --no-pub` 通过（exit 0，`No issues found!`）。
  - 全量 `flutter test --no-pub`：`+3537 ~11 -3`，3 个失败均为既有基线 `test/services/agent_host/` 用例（与预期一致，见「失败说明 A」）。
  - 目标测试集 `test/services/app_update` + `test/features/reader` 全过：`+1323 ~2`（见命令 2）。
  - 任务书第 3 条 Python 命令（`python -m unittest scripts.test_*`，从仓库根以 `scripts.` 包路径运行）**修复后通过**：`Ran 64 tests in 58.965s → OK (skipped=2)`，exit 0。此前（03:38–03:50 首轮）报 `Ran 42 tests → FAILED (errors=2)`，2 个 error 为 `test_package_macos` / `test_package_linux` 模块导入失败（`ModuleNotFoundError: No module named 'package_windows'`）；该双模式导入缺陷已修复（`scripts/package_macos.py:15-30`、`scripts/package_linux.py:16-31` 改为 `if __package__:` 相对导入 / `else:` 绝对导入），见「失败说明 B」。用例数由 42 变为 64 的原因：首轮两个失败模块各计 1 个 error 用例，修复后实际贡献 14 + 10 = 24 个用例（其余 3 个模块仍为 40 个）。全量 `discover -s scripts` 仍只有 9 个既有 aapt 环境失败（见「失败说明 C」）。
  - `git diff --check` 干净；`git status --short`：M=30、??=24、total=54。

## 命令与结果表

| # | 命令 | 退出码 | 结果摘要 | 耗时 |
| --- | --- | --- | --- | --- |
| 1a | `flutter analyze --no-pub`（workdir `apps/reader`） | **0** | `No issues found! (ran in 4.0s)` | 9.6s |
| 1b | `flutter test --no-pub`（workdir `apps/reader`，全量） | **1** | `03:27 +3537 ~11 -3: Some tests failed.`（通过 3537、跳过 11、失败 3；失败清单见「失败说明 A」） | 216.0s |
| 2 | `flutter test --no-pub test/services/app_update test/features/reader`（workdir `apps/reader`） | **0** | `02:44 +1323 ~2: All tests passed!`（通过 1323、跳过 2） | 173.4s |
| 3 | `python -m unittest scripts.test_merge_checksums scripts.test_android_signing_workflow scripts.test_ci_changed_targets scripts.test_package_macos scripts.test_package_linux`（workdir 仓库根） | **0** | 修复双模式导入后复跑：`Ran 64 tests in 58.965s` → `OK (skipped=2)`（通过 62、跳过 2）；修复前为 `Ran 42 tests → FAILED (errors=2)`（见「失败说明 B」） | 59.6s |
| 4 | `git diff --check` | **0** | 无输出（无空白/冲突标记问题） | — |
| 5 | `git status --short` | **0** | M=30、??=24、total=54（写本证据前后一致：`docs/evidence/background-app-update/` 为未跟踪目录） | — |
| 6（补充） | `python -m unittest test_package_macos test_package_linux test_merge_checksums test_ci_changed_targets`（workdir `scripts`） | **0** | `Ran 43 tests in 57.216s` → `OK (skipped=2)` | 57.2s |
| 7（补充） | `python -m unittest discover -s scripts -p 'test_*.py'`（CI 方式，workdir 仓库根） | **1** | 修复后复跑：`Ran 105 tests in 69.745s` → `FAILED (failures=9, skipped=3)`；9 个失败全部为 `test_check_android_artifact` 的 aapt 缺失（既有，见「失败说明 C」），新增 0 失败 | 70.4s |

说明：任务书第 1 条给出的嵌套命令 `pwsh -NoProfile -Command 'Set-Location -LiteralPath apps/reader && flutter analyze --no-pub && flutter test --no-pub'` 因 `&&` 串联会先跑 analyze 再跑 test，实际按 1a、1b 分开计时执行（同一 workdir），结果等价；均未超时（216.0s < 600s），未拆分重试。

## 失败说明

### A. 全量 `flutter test` 的 3 个失败（`test/services/agent_host/`，与本次改动无关，与预期一致）

本次改动范围不含 `apps/reader/lib/services/agent_host/` 与 `apps/reader/test/services/agent_host/`：`git diff HEAD --name-only -- apps/reader/lib/services/agent_host apps/reader/test/services/agent_host` 为空，且 `git log --oneline -2 -- apps/reader/test/services/agent_host` 最近提交为 `bed7c63 feat: Android 内置官方 dsh Web UI 并收敛为唯一常驻宿主`。3 个失败均为 Windows 环境差异：

1. `test/services/agent_host/android_web_flock_test.dart` —「Node24 验证静态 ESM 导入、锁状态、超时及拒绝边界」：`verify.cjs:62` 断言 `resolved.url` 期望 `'legado:android-session-flock'`、实际 `undefined`（日志：`Expected: <0> / Actual: <1>`，`- 'legado:android-session-flock'`）。根因：`apps/reader/lib/services/agent_host/android_node_compat.dart:57` 的 `path.endsWith('/node_modules/@deepseek-ai/dsh-session-persistence-jsonl/lib/index.js')` 在 Windows 上 `fileURLToPath` 返回反斜杠路径，endsWith 不匹配 → `hooks.resolve` 走 `nextResolve` 返回 fallback Symbol → `resolved.url` 为 undefined。本机 Node v26.15.1（测试要求 Node 24+，故执行该用例）。
2. `test/services/agent_host/dsh_web_host_test.dart` —「EmbeddedAgentHost + WebAgentHost 单宿主生命周期 start → restartWithConfig → stop → start → close 始终仅一个 Web 进程」：参数位置 `[3]` 期望反斜杠路径 `C:\Users\14023\AppData\Local\Temp\...\patches\legado-mcp.patch.yml`，实际正斜杠 `C:/Users/14023/AppData/Local/Temp/.../patches/legado-mcp.patch.yml`。
3. `test/services/agent_host/dsh_web_host_test.dart` —「DshWebHost.start 正常 stdout 行 → 返回校验过的 Uri，参数/环境/patch 符合约定」：同上路径分隔符差异（`expectedPatchPath` 为反斜杠、实际参数为正斜杠）。

3 个失败均在 `apps/reader/test/services/agent_host/`，属 Windows 路径分隔符语义差异，非本次 app_update 改动引入；与任务书预期（`android_web_flock_test` Node24、`dsh_web_host_test` ×2）完全一致。

### B. 任务书第 3 条 Python 命令的 2 个 error（新增脚本的包模式导入缺陷，**已修复**）

命令：`python -m unittest scripts.test_merge_checksums scripts.test_android_signing_workflow scripts.test_ci_changed_targets scripts.test_package_macos scripts.test_package_linux`（workdir 仓库根）。

- 首轮结果（修复前）：`Ran 42 tests in 59.892s` → `FAILED (errors=2)`，exit 1，60.5s。
- 2 个 error（均为模块加载阶段，不是用例断言失败）：
  1. `ERROR: test_package_macos (unittest.loader._FailedTest.test_package_macos)` → `ModuleNotFoundError: No module named 'package_windows'`
  2. `ERROR: test_package_linux (unittest.loader._FailedTest.test_package_linux)` → `ModuleNotFoundError: No module named 'package_windows'`
- 根因：
  - 测试文件已做双模式导入：`scripts/test_package_macos.py:12-15` 与 `scripts/test_package_linux.py:11-14` 为 `if __package__: from . import package_macos else: import package_macos`（与既有 `scripts/test_package_windows.py:12-15` 约定一致）。
  - 但被导入的模块本身用了裸顶层导入：`scripts/package_macos.py:15` 与 `scripts/package_linux.py:16` 均为 `from package_windows import (...)`。
  - 以 `scripts.` 包路径运行时（`python -m unittest scripts.test_package_macos`），`__package__` 非空，测试用 `from . import package_macos` 走相对导入；此时 `sys.path` 是仓库根而非 `scripts/`，`package_windows` 无法作为顶层模块解析 → `ModuleNotFoundError`。（`scripts/` 无 `__init__.py`，按命名空间包处理。）
- 修复（已实施，03:50–03:54）：在 `scripts/package_macos.py:15-30` 与 `scripts/package_linux.py:16-31` 改为与测试文件一致的双模式导入：
  ```python
  if __package__:
      from .package_windows import (
          EXCLUDED_NAMES, EXCLUDED_STEM, EXCLUDED_SUFFIXES,
          LOCAL_FILE_VARIANT, TEST_NAME, is_runtime_json,
      )
  else:
      from package_windows import (
          EXCLUDED_NAMES, EXCLUDED_STEM, EXCLUDED_SUFFIXES,
          LOCAL_FILE_VARIANT, TEST_NAME, is_runtime_json,
      )
  ```
  - `scripts/package_windows.py`、`scripts/merge_checksums.py` 无跨脚本导入，不存在同类问题，未改动；其余逻辑零改动。
  - 修复后验证：包模式 `python -c "import scripts.package_macos, scripts.package_linux"` 通过；直接运行 `python scripts/package_windows.py --help` / `scripts/package_macos.py --help` / `scripts/package_linux.py --help` 均 exit 0（测试内 `subprocess` 直接执行脚本的用例也全部通过）。
  - 修复后复跑任务书第 3 条命令：`Ran 64 tests in 58.965s` → `OK (skipped=2)`，exit 0（此前 42 tests / errors=2）；新增 0 失败。
- 影响范围：不影响 CI 方式（`.github/workflows/ci.yml:113` 为 `python3 -m unittest discover -s scripts -p 'test_*.py' -v`，discover 会把 `scripts/` 放入 `sys.path` 且模块以顶层名加载）与 `scripts` 目录内直接运行（两条补充命令 6、7 均验证通过）；仅影响「从仓库根以 `scripts.` 包路径直接运行」这一方式。

### C. `python -m unittest discover -s scripts` 的 9 个失败（已知既有，全部为 `test_check_android_artifact` 缺 aapt）

命令 7（CI 方式，修复双模式导入后复跑）：`Ran 105 tests in 69.745s` → `FAILED (failures=9, skipped=3)`，exit 1，70.4s。9 个 FAIL 全部位于 `scripts/test_check_android_artifact.py` 的 `AndroidArtifactTest`，stderr 均为 `Android artifact rejected: Could not run aapt`（本机无 aapt 导致的既有失败，无新增失败）：

1. `test_publish_uses_relative_checksum_and_keeps_the_validated_bytes`
2. `test_publish_with_matching_signer_fingerprint`
3. `test_rejects_extra_signer_despite_matching_fingerprint`
4. `test_rejects_failed_signature_even_if_a_fingerprint_is_printed`
5. `test_rejects_missing_signer_fingerprint`
6. `test_rejects_package_version_name_and_build_number_mismatches`（field=`dev.example.legado_cross`）
7. `test_rejects_package_version_name_and_build_number_mismatches`（field=`2.3.4`）
8. `test_rejects_package_version_name_and_build_number_mismatches`（field=`versionCode='7'`）
9. `test_rejects_unexpected_signer_fingerprint`

105 个用例中：9 failures、3 skipped、93 通过。

## 详细记录

### 1. analyze + 全量 test

```powershell
Set-Location '...\feature-设计应用图标\apps\reader'
flutter analyze --no-pub    # exit 0, 9.6s, "No issues found! (ran in 4.0s)"
flutter test --no-pub       # exit 1, 216.0s, "03:27 +3537 ~11 -3: Some tests failed."
```

- 失败清单（`Failing tests:` 段）：
  - `test/services/agent_host/android_web_flock_test.dart: Node24 验证静态 ESM 导入、锁状态、超时及拒绝边界`
  - `test/services/agent_host/dsh_web_host_test.dart: DshWebHost.start 正常 stdout 行 → 返回校验过的 Uri，参数/环境/patch 符合约定`
  - `test/services/agent_host/dsh_web_host_test.dart: EmbeddedAgentHost + WebAgentHost 单宿主生命周期 start → restartWithConfig → stop → start → close 始终仅一个 Web 进程`

### 2. 目标测试集

```powershell
Set-Location '...\apps\reader'
flutter test --no-pub test/services/app_update test/features/reader
```

- `02:44 +1323 ~2: All tests passed!`，exit 0，173.4s（通过 1323、跳过 2）。

### 3. Python 脚本测试

```powershell
Set-Location '...\feature-设计应用图标'
python -m unittest scripts.test_merge_checksums scripts.test_android_signing_workflow scripts.test_ci_changed_targets scripts.test_package_macos scripts.test_package_linux
# 修复前（03:38–03:50 首轮）：exit 1, 60.5s, "Ran 42 tests in 59.892s / FAILED (errors=2)"
# 修复后（03:50–03:54 复跑）：exit 0, 59.6s, "Ran 64 tests in 58.965s / OK (skipped=2)"
```

- 首轮 2 个 error 的根因与修复见「失败说明 B」；修复后 64 个用例全部通过（62 通过 + 2 跳过），其中 `test_package_macos` 14 个、`test_package_linux` 10 个、其余 3 个模块 40 个。
- 补充验证 1（`scripts` workdir）：`python -m unittest test_package_macos test_package_linux test_merge_checksums test_ci_changed_targets` → `Ran 43 tests in 57.216s` / `OK (skipped=2)`，exit 0。
- 补充验证 2（CI 方式，修复后复跑）：`python -m unittest discover -s scripts -p 'test_*.py'` → `Ran 105 tests in 69.745s` / `FAILED (failures=9, skipped=3)`，exit 1，9 个失败全为 aapt 缺失（见「失败说明 C」），新增 0 失败。

### 4. git 检查

```powershell
git diff --check        # exit 0，无输出
git status --short      # M=30、??=24、total=54
```

- 修改（M，30 个）与未跟踪（??，24 个）明细与 `git status --short` 输出一致；`docs/evidence/background-app-update/` 为未跟踪目录（本文件位于其中）。
- `apps/reader/pubspec.lock` 仍在修改列表中（镜像 URL 改动，提交前需回退；本次未改）。

## 未解决项 / 限制

- **新增脚本包模式导入缺陷（本轮发现，已修复）**：`scripts/package_macos.py:15-30`、`scripts/package_linux.py:16-31` 已改为双模式导入（`if __package__:` 相对导入 / `else:` 绝对导入）；任务书第 3 条命令修复后复跑 `Ran 64 tests in 58.965s → OK (skipped=2)`，exit 0，`git diff --check` exit 0，`python scripts/package_{windows,macos,linux}.py --help` 均 exit 0。
- 全量 `flutter test` 仍有 3 个 `test/services/agent_host/` 失败（Windows 路径分隔符 / Node 26 环境差异），非本次 app_update 改动引入；与预期一致。
- `python -m unittest discover -s scripts` 的 9 个 `test_check_android_artifact` 失败为已知既有项（本机无 aapt），本次未新增失败。
- 本次修复仅改 `scripts/package_macos.py`、`scripts/package_linux.py` 两处导入块并更新本证据文件，未改其它源码，未 commit / push / pub get。

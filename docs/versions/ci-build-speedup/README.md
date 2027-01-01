# ci-build-speedup：自动化构建加速优化

| 字段 | 内容 |
| --- | --- |
| 需求标识 | ci-build-speedup |
| 需求名称 | 自动化构建加速优化 |
| 绑定功能分支 | `dsh-808f8e13-b08b` |
| 目标合并分支 | main |
| 需求状态 | 已合并|
| 创建日期 | 2027-01-01 |
| 更新日期 | 2027-01-01|

## 背景与目标

`自动构建`（`.github/workflows/ci.yml`）在 push `main` 与 PR 两条路径上都明显偏慢，实测基线（GitHub Actions API 与 job 日志时间戳）：

- push `main`（仅文档改动）run `53110216334`：端到端 **387s**，其中 `analyze-test` 374s（`flutter test` 290s、手机伴侣 Python 离线测试 30s、`flutter analyze` 18s、契约测试 8s）；`build-linux`（112s）、`build-macos`（270s，含排队 111s）、`build-ios`（267s，含排队 112s）在 push 上不上传任何产物却无条件运行，占用 macOS 并发额度并造成排队。
- 全量 push run `53111062068` / `53105013390`：端到端 **655s / 631s**，关键路径为 `build-windows-release`（排队 30s + 执行 584s）→ `merge-checksums`（+27s）→ `build-summary`（+10s）。其内部：`setup-python`（写死 `'3.10'`，runner 未预装需联网下载）42s、`flutter-action` 84~100s、`flutter build windows` 423~439s（Flutter 调 `cmake --build` 不传 `--parallel`）。Android release 执行 335~366s：无 Gradle 缓存、每次 `sdkmanager` 重装未预装的 NDK、`app/build.gradle.kts` 的 `ndkVersion = flutter.ndkVersion` 与 CI 安装的 NDK 28.2 不一致导致 AGP 另下第二套 NDK 与 CMake 3.22.1。
- PR run `53109406260`：端到端 **475s**，`Windows 调试版` 465s（构建 352s）、`analyze-test` 366s（`flutter test` 285s）、`build-android` 356s（`assembleDebug` 286s）。

本分支完成后：PR 与 push 各跑该跑的任务（push 不再运行 debug job），Flutter 单元测试 4 路并行，Python 改用 runner 预装 3.12，Gradle/NDK/CMake/SPM 有缓存，Android SDK/NDK 与 Linux apt 按需安装，Windows 并行编译，各 job 有超时约束，PR 新提交自动取消旧 run。

## 交付范围

本分支交付的优化项（`.github/workflows/ci.yml` 为主）：

1. **PR / push 职责收敛**：`build-linux`、`build-macos`、`build-ios` 加 `if: github.event_name == 'pull_request'`（与既有 `build-android`、`build-windows` 一致），5 个 PR debug job 的调试附件统一 `retention-days: 7`；`build-summary` 的 `name` 期望表达式与结果表同步改为 `"$E_DEBUG"`，避免「❌ 意外跳过 / 意外执行」。
2. **Flutter 单元测试 4 分片并行**：`analyze-test` 去掉单步 `flutter test`（保留 `flutter pub get`、`flutter analyze` 与两组 Python 离线测试）；新增 `test-shards` job（`matrix.shard: [0, 1, 2, 3]`，`fail-fast: false`，`flutter test --total-shards=4 --shard-index=${{ matrix.shard }} --concurrency=4`），并接入 `build-summary` 的 `needs`、失败项汇总与结果表行。
3. **Python 预装版本**：全部 `actions/setup-python@v5` 的 `python-version` 由 `'3.10'` 改为 `'3.12'`（脚本仅用标准库、要求 ≥3.10，镜像预装 3.12 命中 toolcache）；`merge-checksums` 直接删除 `setup-python` 步骤（用系统 `python3` 跑标准库脚本）。
4. **构建缓存**：Android 两个 job 加 `gradle/actions/setup-gradle@v4` 与 NDK `28.2.13676358` / CMake `3.22.1` 的 `actions/cache@v4`；macOS 两个 job 加 Swift Package Manager 缓存（`~/Library/Caches/org.swift.swiftpm`，不缓存整个 DerivedData）。
5. **并行编译与 NDK 统一**：顶层 `env` 加 `CMAKE_BUILD_PARALLEL_LEVEL: '4'`；`apps/reader/windows/CMakeLists.txt` 在插件引入前加 `add_compile_options(/MP)`（Windows C++ 文件级并行）；`apps/reader/android/gradle.properties` 开启 `org.gradle.parallel` / `org.gradle.caching`；`apps/reader/android/app/build.gradle.kts` 的 `ndkVersion` 固定为 `28.2.13676358`，与内嵌 Node 构建脚本、CI 安装/缓存的 NDK 一致。
6. **按需安装、并发与超时**：Linux 桌面构建依赖用 `dpkg -s` 检测后缺啥装啥（`build-linux-release`、`build-linux`）；Android SDK/NDK/CMake 由 `sdkmanager` 按需安装（`build-android`、`build-android-test-artifact`，保留 `aapt`/`apksigner`/`GITHUB_PATH`/`ANDROID_NDK_HOME` 输出）；新增顶层 `concurrency`（PR 取消同分支旧 run，main push/dispatch 不取消）；各 job 补 `timeout-minutes`（`analyze-test` 20、`test-shards` 15、`build-android` 25、`build-android-test-artifact` 25、`build-windows` 25、`build-windows-release` 25、`build-linux-release` 20、`build-linux` 15、`build-macos-release` 40、`build-macos` 20、`build-ios` 20、`merge-checksums` 10）。
7. **契约测试**：`scripts/test_android_signing_workflow.py` 类 `SigningWorkflowContractTest` 内新增 `test_pr_only_debug_jobs_and_summary_consistency`、`test_flutter_test_shards_parallel_and_summarized`、`test_ci_python_version_uses_preinstalled_312`，不改动原有断言。
8. **正式签名门禁与补充项**（审查修复）：`sign-android` 的 `needs` 加入 `test-shards`，`if`、`build-summary` 的 `E_ANDROID_SIGN` 与 `sign-android` 期望判定均要求 `needs.test-shards.result == 'success'`；`select-targets` 补 `timeout-minutes: 5`；`analyze-test` 名称与汇总行改为「静态检查与离线测试」；macOS/iOS 统一 SPM 缓存 key 为 `spm-${{ runner.os }}-${{ hashFiles('apps/reader/pubspec.lock') }}`，`build-ios` 补同款缓存步骤；契约测试新增 `test_sign_android_gated_by_test_shards`、`test_cache_keys_and_ios_spm_cache`。

明确排除与不改变的内容：

- 四端发行资产名与结构不变（`legado-cross-android.apk`、`legado-cross-windows-x64.zip`、`legado-cross-linux-x64.tar.gz`、`legado-cross-macos-universal.zip`、`SHA256SUMS.txt`），ABI、包格式与校验流程不变。
- 正式签名边界不变：`sign-android` 仍仅 `refs/heads/main` 且非 PR 触发，仍由 `android-signing.yml` 门禁，4 个签名 secret 映射不变。
- 不自动发版：`ci.yml` 仍只产出 artifact，不含 `gh release` 步骤。
- 测试覆盖不减少：Flutter 单元测试仍全量执行（改为 4 分片并行），`flutter analyze`、手机伴侣与脚本契约两组 Python 离线测试全部保留。
- 不改 `scripts/ci_changed_targets.py` 的平台分类逻辑。

## 功能与行为

- **PR 触发**：`analyze-test`、`test-shards`（4 个分片）与 5 个 debug job（Android/Windows/Linux/macOS/iOS）并跑；汇总表新增「Flutter 单元测试（4 分片）」行。
- **push `main` / 手动 `workflow_dispatch`**：`select-targets` 按改动选择平台，仅运行选中的 release 构建、Android release 测试 APK、正式签名与 `merge-checksums`；debug job 为 `skipped`，汇总表按 `$E_DEBUG=false` 判定为「⏭️ 已按条件跳过」；`flutter test` 仍通过 `test-shards` 执行，覆盖不因场景减少。
- **并发与超时**：同分支（同 event + ref）新推送会取消进行中的旧 run（仅 PR）；单 job 超时阈值见上，超时按失败处理并由汇总表反映。
- **失败汇总一致**：`test-shards` 失败计入「失败项汇总 · 单元测试分片」，未完成判定含 `needs.test-shards.result != 'success'`，与 release/debug 期望判定保持自洽。
- **正式签名门禁**：`sign-android` 仅在 `analyze-test`、`test-shards`（4 个分片全部成功）与 `build-android-test-artifact` 均成功且为 main 非 PR 时运行；任一分片失败即 `skipped`，绝不产出正式签名附件。

## 阶段成果

- 阶段 1（已完成，本地）：`ci.yml` 全部改动 + 3 个新契约测试方法 + 本需求文档 + `docs/versions/README.md` 索引行 + `AGENTS.md` CI 描述更新；本地 YAML/结构自检与新增测试通过。
- 阶段 2（进行中）：已与并行任务汇合（Windows `/MP`、Android Gradle/NDK 改动已含在本次提交），补加 `test_windows_parallel_compile_flags`、`test_sign_android_gated_by_test_shards`、`test_cache_keys_and_ios_spm_cache`；按审查修复正式签名门禁与 P2 项；本地全量测试通过，本次提交推送并创建 PR 触发真实 CI 验证与耗时采集。
- 阶段 3（待执行）：PR 通过与只读审查后合并 `main`，跑全量 push 验证四端发行与关键路径耗时，回填实测数据并更新本需求状态。

## 验收标准

- [x] `ci.yml` 通过 YAML 解析；`build-summary` 的 `format('失败项汇总…')` 模板 14 个占位符与 14 个失败项参数一致（本地静态自检通过）。
- [x] 原有 `test_only_main_and_non_pr_callers`、`test_ci_maps_all_signing_secrets` 条件与 6 个新增契约测试方法全部通过（本地 `python3 -m unittest` 定向运行）。
- [ ] PR CI：4 个 `test-shards` 分片与 `build-summary` 均 `success`，汇总名称含「全部通过」；`analyze-test` + `test-shards` 并行完成时间目标 < 160s（基线 366s），`Windows 调试版` 目标 < 280s（基线 465s）。
- [ ] 合并后 `main` 全量 push：`build-linux`/`build-macos`/`build-ios` 均为 `skipped`，`build-android-test-artifact`、`sign-android`、`build-windows-release`、`build-linux-release`、`build-macos-release`、`merge-checksums` 全部 `success`，端到端目标 < 450s（基线 655s / 631s）。
- [ ] 四端发行附件与 `SHA256SUMS.txt` 全部生成且逐条校验一致。
- [ ] `test-shards` 任一分片失败时，`sign-android` 必须为 skipped，绝不产出正式签名附件（契约测试 `test_sign_android_gated_by_test_shards` 已本地通过，真实 main 失败路径待 CI 验收）。
- [x] `python3 -m unittest discover -s scripts -p 'test_*.py'` 与 `python3 -m unittest discover -s scripts/dsh -p 'test_mobile*.py'` 通过（本地：`scripts` 111 项 OK；`scripts/dsh` 84 项 OK、1 跳过）。

## 依赖与待确认事项

- **并行任务依赖**：`apps/reader/windows/CMakeLists.txt`（`/MP`）、`apps/reader/android/gradle.properties`、`apps/reader/android/app/build.gradle.kts`（`ndkVersion`）由另一并行任务修改，已汇合到本次提交并由 `test_windows_parallel_compile_flags` 覆盖。
- **可复用工作流超时限制**：GitHub 文档明确列出调用可复用工作流的 job 仅支持 `name`/`uses`/`with`/`secrets`/`strategy`/`needs`/`if`/`concurrency`/`permissions`（`timeout-minutes` 不在其中），因此 `sign-android` 调用 job 未设超时；其实际签名 job 的超时需在 `.github/workflows/android-signing.yml` 内设置（本次未改该文件）。
- **冷 / 热缓存区分**：Gradle、NDK/CMake、SPM 缓存首次为未命中，汇报耗时时须分别给出冷启动与稳态命中数据，不虚报收益。
- **缓存 key 维护**：NDK `28.2.13676358` / CMake `3.22.1` 版本变化时须同步更新 `actions/cache` key 与按需安装步骤。
- **MSVC 并发内存风险**：若 Windows 日志出现 `cl.exe` C1060/C1076 内存不足，将 `/MP` 调为 `/MP2` 或降低 `CMAKE_BUILD_PARALLEL_LEVEL` 重测。
- **待确认**：`main` 合并后是否用 `workflow_dispatch`（`target: all`）再跑一次以采集稳态缓存耗时（仅读取读数，不做其它发布操作）。

## 关联文档

- CI 定义：`.github/workflows/ci.yml`、`.github/workflows/android-signing.yml`
- 契约测试：`scripts/test_android_signing_workflow.py`
- 协作与发布规则：[AGENTS.md](../../../AGENTS.md)「试用版发布」「文件归属」
- 版本规范：[docs/versions/README.md](../README.md)

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-01 | 用户提出缩短自动化构建耗时（PR 与 push main 两条路径） | 初版需求，无前后差异 | `.github/workflows/ci.yml`、`scripts/test_android_signing_workflow.py`、`AGENTS.md`、`docs/versions/README.md`、`apps/reader/windows/CMakeLists.txt`、`apps/reader/android/gradle.properties`、`apps/reader/android/app/build.gradle.kts` | 建立本文档与索引行；`ci.yml`、契约测试与 `AGENTS.md` 改动完成，PR 与 main 实测待执行 |
| 2027-01-01 | 审查发现正式签名只门控 `analyze-test` 与测试附件，未门控 `test-shards` | 验收标准新增「`test-shards` 任一分片失败时，`sign-android` 必须为 skipped，绝不产出正式签名附件」；补充 `select-targets` 超时、SPM 缓存 key 简化与 `build-ios` SPM 缓存、`analyze-test` 文案 | `.github/workflows/ci.yml`、`scripts/test_android_signing_workflow.py`、本需求文档、`docs/versions/README.md` 索引行 | `sign-android` 的 `needs`/`if` 与 `build-summary` 门禁加入 `test-shards`，新增两个契约测试方法，本地全量测试通过 |


## 合并与实测记录（2027-01-01）

- 合并 PR：
  - PR #54（`dsh-808f8e13-b08b` → `main`）：CI 优化主体，merge commit `9c5fc570`。
  - PR #60（`ci/stabilize-test-shards` → `main`）：将测试分片并发由 `--concurrency=4` 收敛为 `--concurrency=2`，消除计时敏感用例在 4 vCPU runner 上偶发预算到期抖动，merge commit `da594ba72a`。
- 保留功能分支绑定：`dsh-808f8e13-b08b`。
- 实测结果（GitHub Actions 真实运行）：
  - PR CI（run 53124376799）：全绿 335s（历史基线 475s，省 140s）；Windows debug 465s→304s（构建 352s→约 156s），Android debug 356s→222s。
  - main 四端全量 release（run 53125159675）：`completed/success` 汇总「全部通过」，端到端 462s（含 select-targets 排队约 117s；历史基线 631~655s），纯 job 执行链约 336s。Windows release 584s→252s（构建 423~439s→165s）；Android release 冷缓存 498s / 热缓存 205s（构建 287s→107s）；macOS release 315s；Linux release 115s；正式签名 28s，四端发行附件与 SHA256SUMS.txt 全部生成。
  - 安全门禁验证：热缓存中间轮 run 53122204158 因测试分片偶发失败时，`sign-android` 正确跳过（E_ANDROID_SIGN=false），未产出正式签名 APK。

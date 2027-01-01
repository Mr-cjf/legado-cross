# ci-build-speedup：自动化构建加速优化

| 字段 | 内容 |
| --- | --- |
| 需求标识 | ci-build-speedup |
| 需求名称 | 自动化构建加速优化 |
| 绑定功能分支 | `dsh-808f8e13-b08b` |
| 目标合并分支 | main |
| 需求状态 | 开发中（部分范围已被后续变更替代，见「后续变更」） |
| 创建日期 | 2027-01-01 |
| 更新日期 | 2027-01-02 |

## 背景与目标

`自动构建`（`.github/workflows/ci.yml`）在 push `main` 与 PR 两条路径上都明显偏慢，实测基线（GitHub Actions API 与 job 日志时间戳）：

- push `main`（仅文档改动）run `53110216334`：端到端 **387s**，其中 `analyze-test` 374s（`flutter test` 290s、手机伴侣 Python 离线测试 30s、`flutter analyze` 18s、契约测试 8s）；`build-linux`（112s）、`build-macos`（270s，含排队 111s）、`build-ios`（267s，含排队 112s）在 push 上不上传任何产物却无条件运行，占用 macOS 并发额度并造成排队。
- 全量 push run `53111062068` / `53105013390`：端到端 **655s / 631s**，关键路径为 `build-windows-release`（排队 30s + 执行 584s）→ `merge-checksums`（+27s）→ `build-summary`（+10s）。其内部：`setup-python`（写死 `'3.10'`，runner 未预装需联网下载）42s、`flutter-action` 84~100s、`flutter build windows` 423~439s（Flutter 调 `cmake --build` 不传 `--parallel`）。Android release 执行 335~366s：无 Gradle 缓存、每次 `sdkmanager` 重装未预装的 NDK、`app/build.gradle.kts` 的 `ndkVersion = flutter.ndkVersion` 与 CI 安装的 NDK 28.2 不一致导致 AGP 另下第二套 NDK 与 CMake 3.22.1。
- PR run `53109406260`：端到端 **475s**，`Windows 调试版` 465s（构建 352s）、`analyze-test` 366s（`flutter test` 285s）、`build-android` 356s（`assembleDebug` 286s）。

本分支完成后：PR 与 push 各跑该跑的任务（push 不再运行 debug job），Flutter 单元测试 4 路并行，Python 改用 runner 预装 3.12，Gradle/NDK/CMake/SPM 有缓存，Android SDK/NDK 与 Linux apt 按需安装，Windows 并行编译，各 job 有超时约束，PR 新提交自动取消旧 run。

## 后续变更（2027-01-01）：测试移出 CI、PR 调试构建删除、macOS 公证迁至 release-auto

本需求之后又有一次范围调整（下方原文保留为历史记录，不回改）：

- **测试移出 CI**：`analyze-test`、`test-shards` 已从 `ci.yml` 删除，CI 不再运行 `flutter analyze`、`flutter test` 与 Python 离线测试；测试仍在仓库中，需本地手动运行（`flutter analyze`、`python3 -m unittest discover -s scripts -p 'test_*.py'`、`python3 -m unittest discover -s scripts/dsh -p 'test_mobile*.py'`；Flutter 测试代码已于 2027-01-02 按用户要求删除，`flutter test` 不可用）。
- **PR 调试构建删除**：`on` 中移除 `pull_request`，5 个 PR debug job 与 `pr-targets` 已删除；`ci.yml` 只在 push `main` 与手动 `workflow_dispatch` 触发发行构建，`concurrency` 改为 `cancel-in-progress: false`；`build-summary` 的 `needs` 缩为 8 项（`select-targets`、`build-android-test-artifact`、`sign-android`、`build-windows-release`、`build-linux-release`、`build-macos-release`、`build-ios-release`、`merge-checksums`）。
- **macOS 公证迁至 `release-auto`**：`ci.yml` 的 `build-macos-release` 不再做签名/公证，只产出 unsigned 包（artifact 名带 `-unsigned`）；`release-auto.yml` 新增 `notarize-macos` job 做 `codesign` + `notarytool` + `stapling` + 重打包，并把已公证产物与更新后的合并校验和交给 `release` job，`release` job 通过 `auto_release.py --extra-run-id` 使用已公证产物。

据此，本文档下列条目已被替代（原文保留为历史记录）：

- 「交付范围」第 1 项（PR/push 职责收敛、5 个 debug job）、第 2 项（`test-shards` 4 分片）、第 6 项中的 `concurrency` PR 取消分支、第 8 项（`sign-android` 由 `test-shards` 门控）与「明确排除」中的「测试覆盖不减少」。
- 「功能与行为」中 PR 触发、`test-shards` 四路并行、`analyze-test` 与 `sign-android` 门禁的描述。
- 「阶段成果」阶段 2/3 中「PR 触发真实 CI 验证」「合并后 main 全量 push 验证」的验证路径。
- 「验收标准」中 PR CI（4 个 `test-shards` 分片）、push 上 `build-linux`/`build-macos`/`build-ios` 为 `skipped`、`test-shards` 失败门控 `sign-android` 三项（对应 job 与触发方式已删除）。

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
- 测试覆盖不减少：Flutter 单元测试仍全量执行（改为 4 分片并行），`flutter analyze`、手机伴侣与脚本契约两组 Python 离线测试全部保留（**已过时**：后续变更已把测试移出 CI，改为本地手动运行）。
- 不改 `scripts/ci_changed_targets.py` 的平台分类逻辑。

## 功能与行为

> 本节为历史记录：其中 PR 触发、`test-shards`、`analyze-test` 与 `sign-android` 门禁相关条目已被「后续变更」替代。

- **PR 触发**：`analyze-test`、`test-shards`（4 个分片）与 5 个 debug job（Android/Windows/Linux/macOS/iOS）并跑；汇总表新增「Flutter 单元测试（4 分片）」行。
- **push `main` / 手动 `workflow_dispatch`**：`select-targets` 按改动选择平台，仅运行选中的 release 构建、Android release 测试 APK、正式签名与 `merge-checksums`；debug job 为 `skipped`，汇总表按 `$E_DEBUG=false` 判定为「⏭️ 已按条件跳过」；`flutter test` 仍通过 `test-shards` 执行，覆盖不因场景减少。
- **并发与超时**：同分支（同 event + ref）新推送会取消进行中的旧 run（仅 PR）；单 job 超时阈值见上，超时按失败处理并由汇总表反映。
- **失败汇总一致**：`test-shards` 失败计入「失败项汇总 · 单元测试分片」，未完成判定含 `needs.test-shards.result != 'success'`，与 release/debug 期望判定保持自洽。
- **正式签名门禁**：`sign-android` 仅在 `analyze-test`、`test-shards`（4 个分片全部成功）与 `build-android-test-artifact` 均成功且为 main 非 PR 时运行；任一分片失败即 `skipped`，绝不产出正式签名附件。

## 阶段成果

- 阶段 1（已完成，本地）：`ci.yml` 全部改动 + 3 个新契约测试方法 + 本需求文档 + `docs/versions/README.md` 索引行 + `AGENTS.md` CI 描述更新；本地 YAML/结构自检与新增测试通过。
- 阶段 2（进行中）：已与并行任务汇合（Windows `/MP`、Android Gradle/NDK 改动已含在本次提交），补加 `test_windows_parallel_compile_flags`、`test_sign_android_gated_by_test_shards`、`test_cache_keys_and_ios_spm_cache`；按审查修复正式签名门禁与 P2 项；本地全量测试通过，本次提交推送并创建 PR 触发真实 CI 验证与耗时采集。（**已过时**：PR 触发 CI 已删除，见「后续变更」。）
- 阶段 3（待执行）：PR 通过与只读审查后合并 `main`，跑全量 push 验证四端发行与关键路径耗时，回填实测数据并更新本需求状态。（**已被替代**：验证路径改为 push `main` 的发行构建，见「后续变更」。）

## 验收标准

- [x] `ci.yml` 通过 YAML 解析；`build-summary` 的 `format('失败项汇总…')` 模板 14 个占位符与 14 个失败项参数一致（本地静态自检通过）。
- [x] 原有 `test_only_main_and_non_pr_callers`、`test_ci_maps_all_signing_secrets` 条件与 6 个新增契约测试方法全部通过（本地 `python3 -m unittest` 定向运行）。
- [ ] PR CI：4 个 `test-shards` 分片与 `build-summary` 均 `success`，汇总名称含「全部通过」；`analyze-test` + `test-shards` 并行完成时间目标 < 160s（基线 366s），`Windows 调试版` 目标 < 280s（基线 465s）。（**已过时**：PR 触发与 `test-shards` 已删除，见「后续变更」。）
- [ ] 合并后 `main` 全量 push：`build-linux`/`build-macos`/`build-ios` 均为 `skipped`，`build-android-test-artifact`、`sign-android`、`build-windows-release`、`build-linux-release`、`build-macos-release`、`merge-checksums` 全部 `success`，端到端目标 < 450s（基线 655s / 631s）。（**部分已过时**：debug job 已删除，「`skipped`」判定不再适用；其余 release 产物验收仍适用。）
- [ ] 四端发行附件与 `SHA256SUMS.txt` 全部生成且逐条校验一致。
- [ ] `test-shards` 任一分片失败时，`sign-android` 必须为 skipped，绝不产出正式签名附件（契约测试 `test_sign_android_gated_by_test_shards` 已本地通过，真实 main 失败路径待 CI 验收）。（**已过时**：`test-shards` 已删除，该门禁随之取消，见「后续变更」。）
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
| 2027-01-01 | 后续范围调整：测试移出 CI、PR 调试构建删除、macOS 签名/公证迁至 `release-auto` | 新增「后续变更」节；`analyze-test`/`test-shards`/`pr-targets`/5 个 PR debug job 从 `ci.yml` 删除，`build-macos-release` 只产出 unsigned 包，`release-auto.yml` 新增 `notarize-macos`；本文档中与新行为冲突的验收与阶段条目标注为已过时/被替代（不改写原文） | `.github/workflows/ci.yml`、`.github/workflows/release-auto.yml`、`AGENTS.md`、`docs/versions/README.md` 索引行、`docs/design/platform-adaptation-layer.md`、`docs/platform-matrix.md`、本需求文档 | 文档同步到新行为；历史条目加注保留 |
| 2027-01-02 | 用户要求把「自动构建」执行时长压到约 5 分钟 | 在既有优化上追加：`test-shards` 并发 4、main push 取消旧 run、macOS/iOS 移除 `setup-python`、macOS release 浅检出、Windows 增量构建缓存（含恢复 `ci_restore_mtime.py` 修复 checkout 刷新源码 mtime 导致缓存失效）、`android-signing` job 超时；不改业务代码/依赖版本/产物与校验逻辑 | `.github/workflows/ci.yml`、`.github/workflows/android-signing.yml`、`scripts/test_android_signing_workflow.py`、`scripts/ci_restore_mtime.py`、`scripts/test_release_packaging.py`、`AGENTS.md`、本需求文档 | 已完成，本地契约测试通过；真实 CI 耗时与缓存命中率待实测 |
| 2027-01-02 | 线上实测 run `53176477266`：Windows「恢复未变更源文件的修改时间」在无上次构建记录（首次冷启动、缓存未命中）分支因 GitHub Windows runner stdout 为 cp1252 打印中文抛 `UnicodeEncodeError` 失败（0.02min） | 两个 mtime 步骤增加 `env: PYTHONUTF8: '1'`；`scripts/ci_restore_mtime.py` 的 `main()` 开头将 stdout/stderr 重配置为 UTF-8（`errors='replace'`），覆盖无 marker、有 marker、`--mark`、告警全部打印路径；新增 cp1252 控制台契约测试与步骤 env 断言 | `.github/workflows/ci.yml`、`scripts/ci_restore_mtime.py`、`scripts/test_release_packaging.py`、`scripts/test_android_signing_workflow.py`、本需求文档 | 已完成，本地测试通过；重新推送后真实 CI 待复验 |
| 2027-01-02 | 合并 `main`（PR #100 等）到 CI 改造分支 `dsh-a12ac55f-0b1d` | 两边范围并存：以本分支的「测试移出 CI、无 PR 触发、公证在 `release-auto`」为准，保留 main 的 Windows 增量缓存（`ci_restore_mtime.py` 恢复/标记两步与 `PYTHONUTF8: '1'`）、macOS/iOS 预装 python3 与 macOS 浅检出、`android-signing` 超时；main 的 `test-shards` 并发与 main push 取消旧 run 两项随本分支删除 `test-shards`、`cancel-in-progress: false` 而失效 | `.github/workflows/ci.yml`、`scripts/test_android_signing_workflow.py`、`AGENTS.md`、`docs/standards/git-workflow.md`、本需求文档 | 5 个冲突文件按「本分支 CI 形态 + main 非测试优化」解决，本地契约测试与 Python 离线测试通过 |
| 2027-01-02 | 实测基线 #258 后执行侧微调：合并 `merge-checksums` 到 `build-summary`、iOS/macOS 增加 Xcode compilation cache | 删除独立 `merge-checksums` job，其步骤与 gating 移入 `build-summary` 前部；`build-summary` needs 7 项、timeout 2→15、permissions `contents: read`、`R_MERGE` 改 `steps.merge_checksums.outcome` 并新增 `M_MERGE_MISMATCH`；`build-ios-release`、`build-macos-release` 构建前新增 `actions/cache@v4` 缓存 Xcode 内容寻址 compilation cache 并给构建步骤加 `COMPILATION_CACHE_ENABLE_CACHING`/`COMPILATION_CACHE_CAS_PATH`；Android 构建逻辑不改；契约测试与 AGENTS/platform-matrix/本文档同步 | `.github/workflows/ci.yml`、`scripts/test_android_signing_workflow.py`、`AGENTS.md`、`docs/platform-matrix.md`、本需求文档 | 已完成，本地契约测试通过；推送后真实 CI 与缓存命中率待实测 |
| 2027-01-02 | 实测 run #262 汇总问题：`build-ios-release` 未获 runner 被取消，`needs.build-ios-release.result` 为 `abandoned`；汇总脚本未匹配 `cancelled:*` 而落入 `*` 显示 `❔ 未知` 并 exit 1（合并/上传步骤本身成功） | 汇总 `row()` 新增 `abandoned:*` 分支，文案「🚫 已放弃（未获 runner）」并保持 `failed=1`；失败项模板把 `abandoned` 与 `failure` 同列为失败项（仍 8 占位符，第 8 槽保留空串）；明确 `abandoned` 是 GitHub `needs.<job>.result` 新取值而非 workflow 内映射；`E_MERGE`/合并 gating 与 artifact 校验逻辑不变 | `.github/workflows/ci.yml`、`scripts/test_android_signing_workflow.py`、本需求文档 | 已完成，本地测试通过；重新推送后真实 CI 待复验 |
| 2027-01-02 | 实测 run #264：macOS Xcode 编译缓存命中 `macos-xcode-compilation-cache-…` 但缓存仅 202 B 空包，`构建 macOS release` 2.83min（#262 冷启动 4.12min，差异或为 runner 波动） | 两处构建步骤 env 改为 Flutter 会转发的 `FLUTTER_XCODE_COMPILATION_CACHE_ENABLE_CACHING`/`FLUTTER_XCODE_COMPILATION_CACHE_CAS_PATH`（删除裸 `COMPILATION_CACHE_*`）；缓存 primary key 追加 `-${{ github.run_id }}`，`restore-keys` 改为含 `runner.os` 的固定前缀，避免 actions/cache 命中空包后永不保存；同步契约测试与 AGENTS/platform-matrix/本文档 | `.github/workflows/ci.yml`、`scripts/test_android_signing_workflow.py`、`AGENTS.md`、`docs/platform-matrix.md`、本需求文档 | 已完成，本地测试通过；推送后真实 CI 观察缓存归档大小与耗时，若仍为空包/无收益则回退两套缓存步骤与 env |

## 2027-01-02 构建时长压缩优化

> 合并说明：本节为 main 侧 2027-01-02 的优化记录，已随 `main` 合入本分支（提交 1be5ab9 之后）。其中「单元测试分片并发」与「main push 取消旧 run」两项已过时（分支 1be5ab9 删除 test-shards、`cancel-in-progress: false` 且无 PR 触发），原文保留为历史记录；其余优化项（macOS/iOS 预装 python3、macOS 浅检出、Windows 增量缓存与 `ci_restore_mtime.py`、`android-signing` 超时）已保留。

基线：全量五端 push 端到端 13–16 分钟，其中排队 1–11.6 分钟（中位约 5.6 分钟）、执行约 7.5 分钟；最慢 job 为 `build-windows-release` 6.4–6.9 分钟（`flutter-action` 1.28 分钟 + 构建 step 4.77 分钟 + 打包上传 0.2 分钟），`test-shards` 每片 `--concurrency=2` 耗时 4.4–4.9 分钟。本轮仅调整 CI 编排，不改业务代码、依赖版本、产物结构与校验逻辑；下列各项均可在对应步骤原地回退。

| 优化项 | 改动 | 预期收益 | 回退方式 |
| --- | --- | --- | --- |
| 单元测试分片并发（**已过时（分支 1be5ab9 删除 test-shards）**） | `test-shards` 的 `flutter test` 由 `--concurrency=2` 改为 `--concurrency=4` | 用满 4 vCPU runner；单分片由 4.4–4.9 分钟降至约 3 分钟级 | 改回 `--concurrency=2`（含契约测试断言）；`test-shards` 与 `flutter test` 已删除，无需回退 |
| main push 取消旧 run（**已过时（分支 1be5ab9 删除 test-shards）**：本分支已无 `pull_request` 触发，`cancel-in-progress` 为 `false`） | 顶层 `concurrency.cancel-in-progress` 改为 `pull_request` 或 `push` 时为真，`workflow_dispatch` 仍不取消；group 保持 `ci-<event>-<ref>` | 连续推送只保留最新 run，消除旧 run 占 runner 造成的排队（实测排队中位约 5.6 分钟） | 条件改回 `github.event_name == 'pull_request'`；本分支保持 `cancel-in-progress: false` |
| macOS/iOS 移除 `setup-python` | `build-macos-release`、`build-ios-release` 删除 `actions/setup-python@v5`，直接使用 runner 预装 `python3`（`package_macos.py`、`package_ios.py`、内联 plistlib/zipfile 脚本仅用标准库，要求 Python 3.10+；runner 镜像预装 3.12，见交付范围第 3 条） | 去掉两步 Python 环境准备与 toolcache 校验开销 | 恢复两处 `uses: actions/setup-python@v5` + `with: python-version: '3.12'` |
| macOS release 浅检出 | `build-macos-release` 的 `actions/checkout` 由 `fetch-depth: 0` 改为 `1` | 减少历史拉取；`build.sh`、`package_macos.py` 与签名/公证步骤均不依赖 git 历史、tag 或 describe，macOS 不使用 mtime 恢复（`ci_restore_mtime.py` 仅由 Windows 增量缓存调用，git 历史依赖随之移到 `build-windows-release`） | 改回 `fetch-depth: 0` |
| Windows 增量构建缓存 | `build-windows-release` 在构建前新增 `actions/cache@v4`，缓存实际输出根目录 `apps/reader/build/windows/x64`（由 `scripts/build.ps1` 在 `apps/reader` 下执行 `flutter build windows --release` 产生，打包读取其下 `runner/Release`），key 含 `apps/reader/pubspec.lock` 与 `apps/reader/windows/**` 的 hash，`restore-keys` 前缀 `windows-release-build-`；因 `actions/checkout` 会把源码 mtime 刷新为当前时间（比缓存中的编译产物新），恢复缓存后、构建前调用从 git 历史恢复的 `scripts/ci_restore_mtime.py` 回拨未变更跟踪文件 mtime 到 2000-01-01，构建成功后 `--mark` 在当前缓存目录记录本次 HEAD；该 job checkout 设 `fetch-depth: 0` 供 `git diff <上次构建 sha>..HEAD` 计算变更文件。两处 Python 步骤设 `env: PYTHONUTF8: '1'`，脚本 `main()` 开头将 stdout/stderr 重配置为 UTF-8（`errors='replace'`），避免 cp1252 控制台打印中文抛 `UnicodeEncodeError`（首次冷启动 run `53176477266` 实测问题）；步骤旁注释写明回退方法 | 稳态命中时复用 CMake/Ninja 已编译对象，避免 checkout 刷新 mtime 造成全量重编，压缩 Windows 构建 step 的 4.77 分钟；首次为冷缓存无收益，且任何控制台编码下都不再因中文输出失败 | 删除「缓存 Windows 增量构建产物」「恢复未变更源文件的修改时间」「记录本次 Windows 构建快照」三个步骤，并把 checkout 的 `fetch-depth` 改回 `1`（不影响其它步骤与产物校验）；编码修复本身无需单独回退 |
| 正式签名 job 超时 | `android-signing.yml` 的 `sign-android` job 增加 `timeout-minutes: 20`（调用方 `sign-android` 是可复用工作流调用 job，GitHub 不支持在调用 job 上设 `timeout-minutes`） | 签名配置缺失、下载或校验异常时 20 分钟自动收敛，避免失败取消拖尾 | 删除该行 |
| 契约测试 | `scripts/test_android_signing_workflow.py`：`--concurrency` 断言改为 4（**已过时（分支 1be5ab9 删除 test-shards）**，合并后移除），原「`ci_restore_mtime.py` 不存在」断言改为存在且仅 Windows 缓存使用（合并后为 `is_file()` 且仅 Windows 缓存使用）；新增 `test_concurrency_cancels_superseded_pr_and_main_push_runs`（合并后改写为 `test_concurrency_does_not_cancel_runs`：无 `pull_request`、`cancel-in-progress: false`）、`test_macos_jobs_use_preinstalled_python_and_shallow_checkout`、`test_windows_release_caches_incremental_build_directory`（含 fetch-depth 0 与 mtime 恢复/标记顺序）、`test_android_signing_job_has_timeout`、`test_flutter_test_shards_removed`（合并后按新形态改写）；`scripts/test_release_packaging.py` 恢复 `RestoreMtimeTest`（新增同一提交重跑回拨测试）与 `OLD_MTIME` 常量断言 | 锁住上述契约，防止回退或误删约束 | 删除新增测试方法并改回断言 |

说明与风险：

- `release-auto.yml` 在 `workflow_run` 自动发布时传 `--require-latest-main`，`scripts/auto_release.py` 会跳过 head 不是当前 main 最新提交的构建（`SkipRelease`），因此 main push 取消旧 run 不会丢失发版（**已过时（分支 1be5ab9 删除 test-shards）**：本分支 `cancel-in-progress: false` 不取消任何 run，`--require-latest-main` 契约仍保留）；`workflow_dispatch` 不取消，避免打断手动全量构建（含 `target=all` 采集）。
- Windows 缓存依赖托管 runner 工作区路径稳定（`D:\a\<repo>\<repo>`）与 runner 镜像工具链一致；若出现 CMake 缓存路径、mtime 恢复或编译器版本不兼容导致构建失败或仍全量重编，按上表回退三处步骤与 `fetch-depth: 1`。缓存只含构建中间目录（含 `.last-build-sha` 标记），不改变打包、校验和与上传逻辑；命中率与冷/热耗时须在真实 CI 中分别采集，不虚报收益。脚本回拨的是未变更跟踪文件的 mtime（`OLD_MTIME=946684800`）而非逐个取 git 提交时间；git 历史不可用（浅检出）或 marker 缺失时脚本告警并跳过，退化为全量重编，不阻断构建。
- 时序状态：本轮改动完成后本地契约测试通过，真实 CI 端到端耗时（目标约 5 分钟）待下一次 main 全量 push 实测回填。

## 2027-01-02 执行侧微调：收尾 job 合并与 Xcode compilation cache

最新实测基线（CI 改造后 #258 全量五端 success）：端到端 **6.72 min**，关键路径已是 **macOS release ZIP 5.68 min**（其中「构建 macOS release」4.40 min）；iOS job **2.27 min**（构建 1.68 min）；Android 暖缓存 **2.65–3.15 min**。历史数据 4.20 / 4.53 min 仅作为改造前历史对比，不再作为当前基线。

| 优化项 | 改动 | 预期收益 | 回退方式 |
| --- | --- | --- | --- |
| 合并 `merge-checksums` → `build-summary` | 删除独立 `merge-checksums` job；把其全部步骤（checkout、读取版本 `id: meta`、5 个 `download-artifact`、合并并逐条校验、回显、上传 `legado-cross-release-checksums-<ver>-<sha>`）移到 `build-summary` 步骤前部。原 job 级 `if` 转成每个步骤的 gating：每步显式 `success() && !cancelled() &&` 原 needs 条件（含 `!cancelled()` 的 `if` 不再隐式 `success()`）；下载步骤保留各自 `needs.<release>.result == 'success'` 并叠加完整 gating；回显与上传追加 `steps.merge_checksums.outcome == 'success'`。`build-summary`：needs 去掉 `merge-checksums`（保留 7 项顺序）、`timeout-minutes: 2 → 15`、`permissions: {} → contents: read`（checkout 需要）、`defaults.run` 设 `working-directory: .` / `shell: bash`，job 级 `if: ${{ !cancelled() }}` 与汇总步骤 `if: ${{ !cancelled() }}` 不变。汇总：`R_MERGE: ${{ steps.merge_checksums.outcome }}`；`E_MERGE` 保持原 merge job if 去掉 `!cancelled()` 的等价 needs 表达式；新增 `M_MERGE_MISMATCH: ${{ (steps.merge_checksums.outcome == 'success') != (E_MERGE 等价表达式) }}` 并在汇总 shell 中显式判定。失败项模板保持 8 个占位符（7 个 needs 失败项 + 第 8 项保留槽，传空串）。上传 artifact 名与 SHA-256 逐条校验脚本不变，`release-auto.yml` 的 `notarize-macos` 与 `auto_release.py --extra-run-id` 仍按原 artifact 名消费 | 少一个独立 job（原合并 job 约 27s + 排队/runner 启动与依赖跳数），收尾阶段一次完成合并、校验、上传与汇总；失败时汇总表同时给出 `发行校验和合并` 行与期望判定 | 恢复独立 `merge-checksums` job（原 needs/if/步骤/上传）、`build-summary` 的 8 项 needs 与原 `R_MERGE: needs.merge-checksums.result`/timeout 2/permissions `{}`，并同步还原契约测试与文档；也可直接 revert 本次提交 |
| iOS Xcode compilation cache | `build-ios-release` 在 flutter-action 之后、读取版本/构建之前新增「准备 iOS Xcode 编译缓存目录」（`mkdir -p "$RUNNER_TEMP/xcode-compilation-cache"`）与「缓存 iOS Xcode 编译缓存」（`actions/cache@v4`，`path: ${{ runner.temp }}/xcode-compilation-cache`，key `ios-xcode-compilation-cache-${{ runner.os }}-${{ hashFiles('apps/reader/ios/Podfile.lock', 'apps/reader/pubspec.lock', 'apps/reader/ios/Runner.xcodeproj/project.pbxproj') }}`，`restore-keys` 前缀 `ios-xcode-compilation-cache-`）；「构建 iOS release（无证书凭据时不签名）」步骤 env 增加 `COMPILATION_CACHE_ENABLE_CACHING: 'YES'` 与 `COMPILATION_CACHE_CAS_PATH: ${{ runner.temp }}/xcode-compilation-cache` | 复用 Xcode 26 内容寻址 compilation cache，缩短 iOS job（基线 2.27 min，构建 1.68 min）；首次冷缓存无收益 | 删除「准备 iOS Xcode 编译缓存目录」「缓存 iOS Xcode 编译缓存」两个步骤，并删除构建步骤 env 中上述两个变量；不影响产物、签名与校验 |
| macOS Xcode compilation cache | `build-macos-release` 在 flutter-action 之后、构建之前新增「准备 macOS Xcode 编译缓存目录」（同一 `$RUNNER_TEMP/xcode-compilation-cache`）与「缓存 macOS Xcode 编译缓存」（`actions/cache@v4`，key `macos-xcode-compilation-cache-${{ runner.os }}-${{ hashFiles('apps/reader/macos/Podfile.lock', 'apps/reader/pubspec.lock', 'apps/reader/macos/Runner.xcodeproj/project.pbxproj') }}`，`restore-keys` 前缀 `macos-xcode-compilation-cache-`）；「构建 macOS release」步骤 env 增加同样两个变量。**与历史已回退的 `Intermediates.noindex` 目录缓存不同**：本次只缓存 Xcode 内容寻址 compilation cache（CAS），不缓存整个 Xcode 中间产物目录，也不做 mtime 回拨 | 复用 Xcode 编译缓存，压缩当前关键路径 macOS release ZIP（基线 5.68 min，其中构建 4.40 min）；首次冷缓存无收益 | 删除「准备 macOS Xcode 编译缓存目录」「缓存 macOS Xcode 编译缓存」两个步骤，并删除构建步骤 env 中上述两个变量；不触碰历史已回退的 Intermediates/SPM 缓存 |
| Android（本轮不改构建逻辑） | 保持 `gradle/actions/setup-gradle@v6`、NDK/CMake 与 nodejs-mobile 缓存、`org.gradle.parallel`/`org.gradle.caching` 不变；暖缓存实测 2.65–3.15 min（改造前 4.20/4.53 min 为 setup-gradle v4→v6 缓存键换代的一次性 miss，仅作历史对比） | 下轮实测确认 v6 已保存缓存后的稳态耗时；本轮零风险 | 无需回退（无改动）。可选安全小优化（仅建议、未实施）：后续可在 job 中只读打印 Gradle 缓存命中/体积，或把 NDK/CMake 缓存 key 关联 runner 镜像版本，避免镜像升级后复用失效缓存 |
| 契约测试与文档 | `scripts/test_android_signing_workflow.py`：needs 改 7 项、占位符 8/失败项参数 7、timeout 15；删除对独立 `merge-checksums` job 的断言；新增 `test_build_summary_merges_merge_checksums_with_gating`（无独立 job、步骤顺序、每步 gating、5 个下载附加条件、upload `steps.merge_checksums.outcome == 'success'`、`R_MERGE`/`E_MERGE`/`M_MERGE_MISMATCH`、artifact 名与 mapfile/merge 命令）与 `test_xcode_compilation_cache_for_ios_and_macos`（两 job 的缓存路径/key hash 输入/restore-keys/env/顺序/回退注释）；`AGENTS.md`、`docs/platform-matrix.md` 同步为工作流 8 个 job（`build-summary` 含合并校验和、7 个上游 needs） | 锁定新结构、gating、缓存 key 与回退契约，防止回退误删 | 随实现一起 revert 本次提交 |

说明与风险：

- **失败项模板第 8 项**：GitHub job 级 `name` 不能读取 `steps` 上下文，合并校验和已无独立 `needs` 结果可读，因此第 8 个占位符保留空串槽位；合并/校验/上传步骤失败由单独步骤的红色状态、汇总表 `发行校验和合并` 行与 `M_MERGE_MISMATCH` 期望判定以及汇总步骤退出码 1 反映，job `name` 可能仍显示「结果汇总 · 全部通过」，排查以步骤状态与结果表为准。
- **gating 语义**：原 merge job if 含 `!cancelled()`，移入步骤后不再隐式要求前一步成功；所有 merge 阶段后续步骤显式写 `success()`，前一步失败时后续步骤自动跳过并最终由汇总步骤报错，不会上传不完整校验和。
- **缓存 key 与缺失文件**：`apps/reader/ios/Podfile.lock`、`apps/reader/macos/Podfile.lock` 当前仓库中不存在，`hashFiles` 仅按已存在文件计算；待生成后自动纳入 key。两条 Xcode cache 的 restore-keys 前缀互相独立（`ios-xcode-compilation-cache-` / `macos-xcode-compilation-cache-`），避免 iOS/macOS 产物串用。
- **冷/热缓存**：Xcode compilation cache 首次与 key 变化后为冷缓存，无收益；须在真实 CI 中分别采集冷启动与稳态命中耗时，不虚报收益。macOS 构建此前对 `Intermediates.noindex` 目录缓存的负向实测结论仍成立，本次为不同的 Xcode 内容寻址缓存机制。
- **时序状态**：本轮改动完成后本地契约测试与 YAML 结构校验通过；推送后真实 CI（新 run 的 `build-summary` 合并校验和、iOS/macOS 缓存命中与端到端耗时）待实测回填。

## 2027-01-02 `abandoned` 结果修复（run #262）

- 现象：合并后的 `build-summary` 中合并/上传步骤均成功（checksums artifact 383 bytes 已上传），步骤 env 为 `R_MERGE=success`、`E_MERGE=true`、`M_MERGE_MISMATCH=false`，但「生成结果汇总表」以 exit 1 失败；日志显示 `R_IOS_RELEASE=abandoned`（iOS job 排队后未获 runner 被取消，耗时 15.03 min）。
- 根因：`R_IOS_RELEASE` 等 `R_*` env 直接取自 `${{ needs.<job>.result }}`（`ci.yml` 汇总步骤 env），`abandoned` 是 GitHub 对「已排队/待运行但未获 runner 即被放弃」job 返回的 `needs.<job>.result` 取值，不是 workflow 内自建映射。汇总脚本 `row()` 的 `case "$2:$3"` 只覆盖 `success`、`skipped`、`failure`、`cancelled`，`abandoned` 落入 `*)` 显示「❔ 未知」并置 `failed=1`（因此 exit 1 的失败判定本身没有错，只是文案不明确）。
- 归因：这是 CI 改造提交（`1be5ab9` / `a0c2342` 删除测试与 PR 调试后）就存在的汇总脚本盲区，**不是**合并 `merge-checksums` 引入；合并前的独立 `merge-checksums` + `build-summary` 形态下，同样会出现 `R_IOS_RELEASE=abandoned` 落入 `❔ 未知` 并使汇总失败（原 `needs.build-ios-release.result != 'failure'/'cancelled'` 的合并门控也一直把 `abandoned` 排除在合并阻塞之外）。
- 修复：
  - `row()` 新增 `abandoned:*) label='🚫 已放弃（未获 runner）'; failed=1 ;;`，明确展示且不放松失败判定（该行仍令 `failed=1`，汇总步骤 exit 1、`build-summary` job/run 仍失败）。
  - `build-summary` job 级失败项模板首条件改为 `(contains(needs.*.result, 'failure') || contains(needs.*.result, 'abandoned'))`，7 个平台失败项参数改为 `(needs.<job>.result == 'failure' || needs.<job>.result == 'abandoned') && ' · …' || ''`，占位符仍为 8 个（第 8 槽保留空串）；被 abandoned 的平台会以「失败项汇总 · iOS 安装包」等形式出现在 job 名称中。
  - 未改 `E_MERGE`、下载/合并/上传 gating、artifact 名与 SHA-256 逐条校验：iOS 被 abandoned 时下载步骤因 `needs.build-ios-release.result == 'success'` 不成立而跳过，合并校验和仅包含成功平台资产（与合并前原 `merge-checksums` job if 语义一致），平台缺失由 iOS 汇总行失败与汇总退出码暴露。
  - 契约测试：`test_build_summary_needs_and_failure_placeholders` 更新失败项参数正则并断言含 `abandoned`；新增 `test_summary_reports_abandoned_job_as_failure`，实际用 Git Bash 执行汇总步骤脚本（`R_IOS_RELEASE=abandoned`、`R_MERGE=success`、`E_MERGE=true`、`M_MERGE_MISMATCH=false`），断言退出码 1、汇总表输出「🚫 已放弃（未获 runner）」且不再出现「❔ 未知」，同时合并行为仍显示 ✅ 成功。
- 回退方式：删除 `abandoned:*` case 分支，还原失败项模板条件与对应测试断言即可（或直接 revert 该提交）；不影响 artifacts、校验和与 `release-auto` 的 `notarize-macos`/`auto_release.py --extra-run-id` 契约。

## 2027-01-02 Xcode compilation cache 修正（#264 202 B 空包）

- 实测证据（run `53197411791` / #264，macOS release ZIP job `164736550606`，runner 镜像 `macos-26-arm64`）：`Cache hit for: macos-xcode-compilation-cache-macOS-7be867…` → `Cache Size: ~0 MB (202 B)` → `Cache restored successfully`；post-job 输出 `Cache hit occurred on the primary key …, not saving cache`；构建日志仅见 `> flutter build macos --release …`、`Building macOS application...`、`✓ Built … (75.6MB)`，无 `CompilationCache`/`Compilation cache`/`CAS` 行（Flutter 给 xcodebuild 传 `-quiet` 抑制了构建日志）。构建后 `$RUNNER_TEMP/xcode-compilation-cache` 仍为空，说明 Xcode 未把 CAS 数据写入该目录，原裸 env 方案未生效。
- 根因 1（env 未转发）：Flutter 只把 **`FLUTTER_XCODE_` 前缀**的环境变量转成 xcodebuild 构建参数（`flutter_tools/lib/src/ios/xcodeproj.dart` 的 `environmentVariablesAsXcodeBuildSettings()`，macOS `build_macos.dart` 与 iOS `mac.dart` 均追加其结果）；裸 `COMPILATION_CACHE_ENABLE_CACHING`/`COMPILATION_CACHE_CAS_PATH` 不会被 Flutter 转发，xcodebuild 也不把任意环境变量当 build settings，故 `COMPILATION_CACHE_ENABLE_CACHING=YES` 实际未开启编译缓存。Flutter 无 `--xcodebuild-options` 选项；备选做法是写入 pbxproj/xcconfig 的 build settings，但 CAS 路径含 `$RUNNER_TEMP` 不适合硬编码，因此采用 `FLUTTER_XCODE_` 前缀。
- 根因 2（空缓存被永久命中）：原 key 只含 `runner.os` + `Podfile.lock`/`pubspec.lock`/`Runner.xcodeproj/project.pbxproj` 的 hash，不含 run 标识；actions/cache 对 primary key 命中后不会保存回写，#262 在缓存目录为空时保存的 202 B 空包被 #264 及后续同 key run 永久命中，即使修好 env 也不会被新内容更新。
- 修复：
  - `build-macos-release` 与 `build-ios-release` 构建步骤 env 改为 `FLUTTER_XCODE_COMPILATION_CACHE_ENABLE_CACHING: 'YES'` 与 `FLUTTER_XCODE_COMPILATION_CACHE_CAS_PATH: ${{ runner.temp }}/xcode-compilation-cache`（删除裸 `COMPILATION_CACHE_*`）；步骤注释说明 Flutter `xcodeproj.dart` 只转发 `FLUTTER_XCODE_` 前缀。
  - 两处 `actions/cache@v4` primary key 末尾追加 `-${{ github.run_id }}`（`macos-xcode-compilation-cache-${{ runner.os }}-${{ hashFiles(...) }}-${{ github.run_id }}` / `ios-…`），每次 run 使用新 key 以在成功后保存包含 CAS 内容的归档；`restore-keys` 保持固定前缀 `macos-xcode-compilation-cache-${{ runner.os }}-` / `ios-xcode-compilation-cache-${{ runner.os }}-`，可恢复上次 run 的缓存。
  - 契约测试 `test_xcode_compilation_cache_for_ios_and_macos` 更新为断言 `FLUTTER_XCODE_*` env 名、key 含 `github.run_id`、`restore-keys` 含 `runner.os`，并断言不存在裸 `COMPILATION_CACHE_ENABLE_CACHING`/`COMPILATION_CACHE_CAS_PATH`；`AGENTS.md` 与 `docs/platform-matrix.md` 同步 env 名与 run_id key 说明。
- 验证与回退：本地契约测试与 YAML 解析通过；推送后首次/第二次运行检查缓存归档是否 >202 B（有实际 CAS 文件）、构建日志是否出现 compilation cache 生效痕迹，以及冷/热构建耗时。若修正后归档仍为空包或无耗时收益，回退方式：删除 `build-macos-release`/`build-ios-release` 中的「准备 … Xcode 编译缓存目录」「缓存 … Xcode 编译缓存」四个步骤，并删除两个构建步骤 env 中的 `FLUTTER_XCODE_COMPILATION_CACHE_ENABLE_CACHING` 与 `FLUTTER_XCODE_COMPILATION_CACHE_CAS_PATH`；key 的 `github.run_id`/`restore-keys` 随缓存步骤一并删除。回退不影响产物、打包与 SHA-256 校验。

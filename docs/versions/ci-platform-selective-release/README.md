# ci-platform-selective-release：按平台路径选端构建与单平台正式版发布

| 字段 | 内容 |
| --- | --- |
| 需求标识 | ci-platform-selective-release |
| 需求名称 | 按平台路径选端构建与单平台正式版发布 |
| 绑定功能分支 | ci/platform-selective-release |
| 目标合并分支 | main |
| 需求状态 | 已合并 |
| 创建日期 | 2027-01-01 |
| 更新日期 | 2027-01-01 |
## 背景与目标

现状（前序 `ci-build-speedup` 引入的临时策略）：`select-targets` 只要原规则命中任一平台，就把 `android`/`windows`/`linux`/`macos`/`ios` 五个开关全部置为 `true`，因此只改一个平台的文件也会触发五端全量构建，正式版自动发布也随之产出五端资产。

目标：按改动路径精确选端构建。只有共有代码的改动才需要五端全平台构建；单平台原生目录或专属脚本的改动只构建对应平台；纯文档/测试/清单改动不打包。正式版 Release 的语义随选端收敛：只包含本次选中平台的资产，并在 Release 标题或正文中注明本次平台。

## 交付范围

- `scripts/ci_changed_targets.py`：按改动路径逐端计算并直接输出 `android`/`windows`/`linux`/`macos`/`ios` 五行开关。
- `.github/workflows/ci.yml`：`select-targets` 的 push 步骤直接消费脚本输出，去掉内联强制五端全选覆写；`merge-checksums` 与 `build-summary` 在单平台/部分平台构建下保持自洽。
- 自动发版（`scripts/auto_release.py` 及发布流程）：按选中平台发布资产，单平台 Release 只含该平台资产并在标题/正文注明平台。
- 契约测试（`scripts/test_android_signing_workflow.py`）与 `AGENTS.md`、需求文档同步。

明确排除：不改 PR 调试构建的 `pr-targets` 选端逻辑；不改各端产物文件名与打包脚本；不降低 Android 正式签名门禁。

## 功能与行为

选端规则（push 到 `main`）：

| 改动路径 | 选端结果 |
| --- | --- |
| `lib/`、`packages/`、`assets/`、`pubspec.*` 等共有代码 | 五端全选（`android`/`windows`/`linux`/`macos`/`ios` 全为 `true`） |
| `apps/reader/android/`、`apps/reader/windows/` 等单平台原生目录 | 只选对应平台 |
| `apps/reader/ios/`、`scripts/package_ios.py` | 只选 `ios` |
| `scripts/build.sh`（内含 android/ios/windows/macos/linux 五个平台分支） | 五端全选（映射五端） |
| 纯文档、测试、清单改动 | 五端全部 `false`，不打包、不发版 |

CI 行为：

- `select-targets` 的 push 步骤执行 `python3 scripts/ci_changed_targets.py "$BEFORE" "$AFTER" >> "$GITHUB_OUTPUT"`，直接写入五行开关，供各 release job 的 `if: needs.select-targets.outputs.<平台> == 'true'` 使用；手动 `workflow_dispatch` 分支保持不变。
- `merge-checksums` 只下载实际成功的平台附件（每个下载步骤都带 `if: needs.<job>.result == 'success'`），合并时用 `find` 动态收集已下载平台的 `SHA256SUMS.txt`，没有硬编码的多端清单，单平台（如仅 Android）时同样通过校验。
- `build-summary` 每行按 `select-targets` 的逐端输出判定：未选中且未执行的平台显示「⏭️ 已按条件跳过」，而不是「❌ 意外跳过」；`sign-android` 用 `E_ANDROID_SIGN`、`merge-checksums` 用 `E_MERGE`，仅在确实应有产出时校验成功。

单平台正式版 Release 语义：

- Release 只包含本次选中平台构建出的资产，`SHA256SUMS.txt` 只覆盖实际发布的资产；
- Release 标题与正文注明本次平台；
- 未选中的平台不产出、不在 Release 中声称，也不被要求出现在汇总或校验和中。

## 阶段成果

- 并行组 A：`scripts/ci_changed_targets.py` 逐端选端输出（实施中）。
- 并行组 B：`ci.yml` 选端与汇总逻辑、契约测试、`AGENTS.md` 与本文档（实施中）。
- 并行组 C：自动发版按选中平台发布并在 Release 注明平台（实施中）。

## 验收标准

- [ ] push 只改 `apps/reader/android/` 时只有 `android=true`，Windows/Linux/macOS/iOS release 全部跳过，`build-summary` 退出码 0。
- [ ] 改 `lib/`、`packages/` 等共有代码时五端全选。
- [ ] 改 `scripts/build.sh` 时五端全选。
- [ ] 改 `apps/reader/ios/` 或 `scripts/package_ios.py` 时只选 `ios`。
- [ ] 纯文档/测试/清单改动五端全部跳过，不打包、不发版。
- [ ] 单平台正式版 Release 只包含该平台资产，标题或正文注明本次平台。
- [ ] `python3 -m unittest scripts.test_android_signing_workflow -v` 通过；`actionlint .github/workflows/ci.yml` 通过。
- [ ] PR 与合并后 `main` 的真实运行结果（各平台 job 与 `build-summary`）待实测补记。

## 依赖与待确认事项

- 三组改动需同时合入：`ci.yml` 消费的五行输出由 `scripts/ci_changed_targets.py` 提供，自动发版依赖 `select-targets` 的逐端开关；拆分合入会导致选端与发布不一致。
- 真实 GitHub Actions 运行与单平台 Release 创建需在合并后验证。

## 关联文档

- [ci-build-speedup](../ci-build-speedup/README.md)：CI 构建加速优化（前序同类 CI 改造，本需求替换其「命中任一平台即五端全选」的临时策略）。
- [ci-agile-release](../ci-agile-release/README.md)：五端自动发版与 iOS 未签名 IPA、macOS 安装包。

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-01 | 用户要求按改动路径选端，只有共有代码才全平台构建，避免单平台改动牵动五端构建与发版 | 原 `select-targets` 命中任一平台即五端全选、自动发版五端齐发；现按路径逐端判断，单平台正式版只发该平台资产 | `ci.yml`、`scripts/ci_changed_targets.py`、自动发版脚本、契约测试、`AGENTS.md` 与本需求文档 | 三组并行实施中 |

## 合并与实测记录

- 合并 PR：#82（merge commit `ac4412c64e065f37d7ba7e7094338ccdf0b01d64`，合并到 `main`）。
- 单平台云端实测：`workflow_dispatch target=android`（run `53160459453`，sha `ac4412c6`）`completed/success`，仅执行 Android release 构建、Android 正式签名与合并校验和，Windows/Linux/macOS/iOS release 与调试 job 全部 skipped，`build-summary` 为「全部通过」；未触发正式版 Release 误发版。
- 本地选端函数实测：`packaging_targets` 验证 10 类路径——Android/iOS/Windows/Linux/macOS 各自目录与 `package_ios.py` 均只选中本端；`lib/` 与 `pubspec.lock` 选中全部五端；`docs/` 与测试文件选中为空。
- 单平台发版由 `test_release_packaging.py` 离线测试覆盖（仅含该平台 4 资产 + SHA256SUMS；已存在同版本 Release 只更新本次平台；`docs_sync` 保留其它平台链接）。
- PR CI 说明：PR 首轮与全新 run 中 Windows/Android/iOS/Linux/测试/静态检查均通过；`macOS 调试版` 因外部 macOS runner 长期排队多次被取消导致汇总失败，合并前已通过本地全量测试与 actionlint。

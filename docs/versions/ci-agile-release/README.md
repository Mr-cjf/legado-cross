# ci-agile-release：五端自动发版与 iOS/Mac 安装包及构建加速

| 字段 | 内容 |
| --- | --- |
| 需求标识 | ci-agile-release |
| 需求名称 | 五端自动发版与 iOS/Mac 安装包及构建加速 |
| 绑定功能分支 | `ci/auto-release-macos-ios` |
| 目标合并分支 | main |
| 需求状态 | 已合并|
| 创建日期 | 2027-01-01 |
| 更新日期 | 2027-01-01|

> **历史记录（已变更）**：本文档中的 `pr-targets` 与 5 个 PR debug 构建（`build-android`/`build-windows`/`build-linux`/`build-macos`/`build-ios`）已从 `ci.yml` 删除（`on` 移除 `pull_request`），macOS 签名/公证也已迁至 `release-auto.yml` 的 `notarize-macos`；下列设计仅作当时需求与实现的历史记录，现行行为见 `AGENTS.md` 与 [ci-build-speedup 需求文档](../ci-build-speedup/README.md)「后续变更」。

## 背景与目标

仓库已具备 Android / Windows / Linux 三端的自动发布，但仍有以下问题：

- 用户没有 Apple 开发者账号（无 Apple 证书、Team ID 与 App Store Connect 凭据），macOS 与 iOS 没有可用的安装包自动产出；既有 macOS release 依赖签名/公证凭据，缺失时只标记 unsigned；iOS 只有 PR 调试构建，没有发行安装包。
- push `main` 时 `scripts/ci_changed_targets.py` 按改动只选择 Android/Windows/Linux/macOS 中的部分平台，发布资产可能不全，也没有 iOS；纯文档、测试等改动还可能触发不必要的调度。
- 每次 PR 都无条件运行 `build-linux`、`build-macos`、`build-ios` 等 debug 构建；macOS 与 iOS 的 Swift Package Manager 缓存（`~/Library/Caches/org.swift.swiftpm`）实测只有十几 KB 的空壳，没有实际复用价值，PR 排队时间较长。
- macOS 构建每次冷编，没有复用 Xcode 编译中间产物。

本分支目标：用户没有 Apple 账号也能拿到 iOS 未签名 IPA 与 macOS 未签名 ZIP（自行重签/放行即可安装）；只要 push `main` 有非文档改动，就全量产出五端（含 iOS）并由自动发布创建 Release；纯文档不打包不发版；PR 按改动路径选择调试平台，减少 macOS 与 iOS 构建排队；用 Xcode 编译中间产物缓存与 mtime 保护加速 macOS 构建。

## 交付范围

包含：

- `.github/workflows/ci.yml`：
  - `select-targets` 增加 `ios` 输出；push 范围由 `ci_changed_targets.py` 结果转换为「命中任一平台 → 五端全选，否则五端全 false」；手动输入增加 `ios` 选项，`all` 为全部五端；`select-targets` 的检出改为 `fetch-depth: 1`。
  - 新增 `pr-targets` job（用 `gh api` 读取 PR 改动文件，不检出代码），五个 debug job 接入其输出实现按路径选择；纯文档 PR 跳过，共享/构建配置变更五端全选，平台目录只选对应平台，无法归类的残余文件保守全选。
  - 删除 `build-macos-release`、`build-macos`、`build-ios` 的 SPM 缓存；`build-macos-release` 改为缓存 `apps/reader/build/macos/Build/Intermediates.noindex` 与 `~/Library/Caches/CocoaPods`，构建前用 `scripts/ci_restore_mtime.py` 恢复未变更源文件的修改时间，构建成功后以 `--mark` 记录本次编译快照版本。
  - 新增 `build-ios-release` job：默认无签名构建未签名 IPA，预留 iOS 签名凭据接口；接入 `merge-checksums` 与 `build-summary`。
- 配套脚本（由并行任务实现）：`scripts/package_ios.py`、`scripts/ci_restore_mtime.py`、`scripts/auto_release.py`、`scripts/docs_sync.py`、`scripts/test_release_packaging.py`。
- 文档：`AGENTS.md`、`docs/versions/README.md` 索引与本文档。
- 契约测试：`scripts/test_android_signing_workflow.py` 更新并新增 iOS/PR 平台选择契约。

明确排除：

- 不申请或内置 Apple 证书/描述文件；不承诺 App Store 上架、TestFlight 或公证。
- 不改变 Android 正式签名门禁与既有四端资产名/结构。
- 不改动平台业务代码与版本号。

## 功能与行为

### 五端全量发版策略

- push 到 `main`：`scripts/ci_changed_targets.py` 仍按原规则判断是否存在需要打包的改动；只要任一平台被命中，就选择 `android`/`windows`/`linux`/`macos`/`ios` 五端全量打包；纯文档、测试等原规则不打包的改动则五端全部跳过，不打包也不发版。
- 手动 `workflow_dispatch`：新增 `ios`（只构建 iOS 安装包）；`all` 改为全部五端（含 iOS）；`both`/`android`/`windows`/`linux`/`macos`/`desktop` 均带 `ios=false`。
- 自动发布（`release-auto`）已包含 macOS（缺凭据时为未签名 ZIP，可随正式版发布）与 iOS（缺凭据时为未签名 IPA，供用户自行重签安装）。
- `merge-checksums` 下载 iOS 安装包附件并纳入合并校验和；`build-summary` 增加 PR 调试平台选择与 iOS 安装包的期望判定与结果行。

### iOS 安装包（无 Apple 账号）

- 无签名凭据时走 `flutter build ios --release --no-codesign`（产物 `apps/reader/build/ios/iphoneos/Runner.app`），再由 `python3 scripts/package_ios.py --app-dir apps/reader/build/ios/iphoneos/Runner.app --output build/ios-artifact --unsigned` 打成 `legado-cross-ios.ipa` 与 `SHA256SUMS.txt`，artifact 名追加 `-unsigned`。
- 该 IPA 未签名，iPhone 无法直接安装；用户需用 **AltStore / Sideloadly** 等工具以个人 Apple ID 重签后安装（免费账号签名有效期以工具提示为准，到期需重签；不提供 Apple 证书或描述文件，本仓库不承担签名凭据风险）。
- 预留未来有 Apple 开发者账号时的签名接口：GitHub Actions secrets `LEGADO_IOS_CERTIFICATE_BASE64`、`LEGADO_IOS_CERTIFICATE_PASSWORD`、`LEGADO_IOS_PROVISIONING_PROFILE_BASE64`，可选 vars `LEGADO_IOS_TEAM_ID`、`LEGADO_IOS_EXPORT_METHOD`（默认 `app-store`）。三者齐全时导入证书与描述文件、现场生成 `ExportOptions.plist` 并 `flutter build ipa --release`；产物同样命名为 `legado-cross-ios.ipa`。签名分支依赖项目具备可用的 iOS 签名配置，未配置时请使用默认的无签名路径。

### macOS 未签名 ZIP 使用指引

- `build-macos-release` 仍以 `LEGADO_MACOS_*` 凭据决定签名/公证；凭据缺失时 artifact 追加 `-unsigned`。用户下载解压后首次打开可能被 Gatekeeper 拦截，可在「系统设置 → 隐私与安全性」允许仍要打开，或执行 `xattr -dr com.apple.quarantine legado_cross.app` 后再打开；正式发行仍需签名与公证凭据。
- 自动发布可携带未签名 macOS ZIP；下载页面按 `-unsigned` 命名区分。

### macOS 编译缓存与 mtime 保护

- 缓存 `apps/reader/build/macos/Build/Intermediates.noindex` 与 `~/Library/Caches/CocoaPods`，key 为 `xcode-macos-<os>-<hash(pubspec.lock)>-<sha>`，`restore-keys` 复用同一 `pubspec.lock` 的旧缓存。
- 缓存恢复后运行 `python3 scripts/ci_restore_mtime.py --intermediates apps/reader/build/macos/Build/Intermediates.noindex`，把未变更源文件的修改时间还原到上次编译时刻，避免 Xcode 误判为增量失效；构建成功后运行 `--mark` 记录本次编译快照版本并随缓存保存。
- `ci_restore_mtime.py` 通过 `git diff <上次构建 sha>..HEAD` 计算未变更文件，因此 `build-macos-release` 的 checkout 使用 `fetch-depth: 0`（仓库历史较小，236 个提交，换取缓存真正可复用）。
- SPM 缓存（`~/Library/Caches/org.swift.swiftpm`）实测为空壳，已从 `build-macos-release`、`build-macos`、`build-ios` 删除。

### PR 调试平台选择（减少排队）

- `pr-targets` 使用 `gh api --paginate "repos/$REPO/pulls/$PR_NUMBER/files?per_page=100" --jq '.[].filename'` 读取 PR 改动文件，不检出代码；超时 5 分钟。
- 规则：全部为纯文档（根目录 `.md` 或 `docs/` 下非 `.py/.json/.yaml/.yml` 文件）→ 五端全 `false`；触及共享/构建配置（`apps/reader/lib/`、`apps/reader/pubspec*`、`apps/reader/assets/`、`apps/reader/macos/Flutter/`、`packages/`、`scripts/`、`.github/`）或无法归类的残余文件 → 五端全 `true`；其余按 `apps/reader/android|windows|linux|macos|ios/` 映射对应平台。已识别为纯文档的文件与平台代码混合时不触发全选。
- 五个 debug job 增加 `needs: pr-targets`，`if` 为 `github.event_name == 'pull_request' && needs.pr-targets.outputs.<平台> == 'true'`；`build-summary` 用 `E_DEBUG_<平台>` 判定「已按条件跳过 / 意外跳过 / 意外执行」，并新增 `pr-targets` 自身的结果行与期望判定。

## 阶段成果

- 阶段 1（本地已完成）：`ci.yml`、契约测试、`AGENTS.md`、`docs/versions/README.md` 索引与本文档已实现；本地契约测试与 actionlint 校验结果见变更记录。
- 阶段 2（待执行）：PR 触发真实 CI，核对 `pr-targets` 输出与 debug 作业跳过逻辑。
- 阶段 3（待执行）：合并 `main` 后跑一次非文档 push，核对五端制品（含 iOS 未签名 IPA）与自动发布资产；纯文档 push 核对不发版；回填实测数据并更新本需求状态。

## 验收标准

- [x] `python3 -m unittest scripts.test_android_signing_workflow -v` 通过（本地结果：Ran 28 tests、OK；2027-01-01）。
- [x] `actionlint .github/workflows/ci.yml` 0 error 0 warning（actionlint v1.7.12，2027-01-01）。
- [ ] PR 仅文档改动：`pr-targets` 五端输出均为 `false`，五个 debug job 与 iOS 安装包均跳过，`build-summary` 为「全部通过」。
- [ ] PR 改动 `apps/reader/android/`：仅 Android debug 运行；改动共享文件时五端 debug 全部运行。
- [ ] push `main` 非文档改动：五端构建（含 `build-ios-release` 产出未签名 `legado-cross-ios.ipa`），`merge-checksums` 合并包含 iOS 的校验和，自动发布创建 Release 并包含 macOS 与 iOS 安装包。
- [ ] push `main` 纯文档改动：不打包、不发版。
- [ ] 无证书环境下 `legado-cross-ios.ipa` 可被 AltStore/Sideloadly 重签安装（需真机验收）。
- [ ] macOS 编译中间产物缓存命中且 mtime 恢复后构建结果与冷编一致（需 CI 实测）。

## 依赖与待确认事项

- **并行任务依赖**：`scripts/package_ios.py`、`scripts/ci_restore_mtime.py`、`scripts/auto_release.py`、`scripts/docs_sync.py`、`scripts/test_release_packaging.py` 由并行任务实现；本分支 CI 按约定接口调用。
- **自动发布工作流**：`ci.yml` 仅产出 artifact；创建 Release 与文档同步由 `release-auto` 负责，五端资产与校验和需其配套改动合入后才能端到端生效。
- **iOS 签名分支未验证**：当前用户没有 Apple 证书，签名路径（keychain、描述文件、`ExportOptions.plist`）仅作为预留接口，未在真实证书环境下验证；首次启用时需实测并可能需补充 Xcode 工程的 team/signing 配置。
- **真机验收**：未签名 IPA 的重签安装、未签名 macOS ZIP 的 Gatekeeper 放行，以及 Android/Windows/Linux 产物回归需用户在实际设备验证。

## 关联文档

- CI 定义：`.github/workflows/ci.yml`
- 契约测试：`scripts/test_android_signing_workflow.py`
- 协作与发布规则：[AGENTS.md](../../../AGENTS.md)「试用版发布」「正式版发布」
- 相关需求：[ci-build-speedup](../ci-build-speedup/README.md)
- 版本规范：[docs/versions/README.md](../README.md)

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-01 | 用户提出打通自动发版并优化 macOS 与 PR 排队 | 初版需求：在无 Apple 账号前提下增加 iOS 未签名 IPA 与 macOS 未签名 ZIP，push main 非文档改动全量打五端，PR 按路径选择调试平台，优化 macOS 编译缓存并移除 SPM 缓存 | `.github/workflows/ci.yml`、`scripts/test_android_signing_workflow.py`、`AGENTS.md`、`docs/versions/README.md`、本文件及并行任务的发布/打包脚本 | 建立本文档与索引行；CI、契约测试与文档改动完成，本地契约测试 28 项通过、actionlint 0 error 0 warning，真实 CI 与真机验收待执行 |
- 自动发布补充约束：`workflow_run` 自动触发的正式版发布，要求被发布 run 的提交等于当前 `main` 最新提交（`--require-latest-main`），若旧 run 晚完成则跳过，保证正式版始终基于主分支最新代码；手动填 `run_id` 补发不受此限。

- 自动发布与签名校验增强：Release 已存在时自动补齐缺失的 macOS/iOS 资产并合并更新 `SHA256SUMS`；Android 旧版签名 APK 下载增加最多 3 次网络重试（仍严格校验文件大小与 SHA256）。


## 合并与实测结果（2027-01-01）

- 合并 PR：PR #70（五端发版与 iOS 安装包主体，merge commit `594b1bae`）、PR #75（已发版本补全与下载重试，merge commit `f87fd26c`），均已合并到 `main`。
- 实测结果：
  - 手动五端全量构建（workflow_dispatch `target=all`，run `53143053346`）全绿 success（总耗时 436s），其中 `iOS 安装包（IPA）` 构建 job 136s（编译 99s）即成功产出 IPA，Android 签名校验 18s 通过，Windows/Linux/macOS 全部成功。
  - 自动发布 Release：`release-auto.yml` 成功自动创建正式版 Release `v1.0.27`，包含 **12 个资产**（Android/iOS/Linux/macOS/Windows 五端各固定名+带版本号副本 + 两份 SHA256SUMS），包含 `legado-cross-ios.ipa`（12.4MB）与 `legado-cross-macos-universal.zip`（27.8MB）。
  - PR #70/#75 审查与补丁验证 CI（run `53134534239`）全绿耗时 294s（基线 475s）。
  - 缓存取舍验证：实测 macOS `Intermediates.noindex` Xcode 增量缓存未带来提速（本轮 367s vs 无该缓存时约 300s），反而增加缓存传输与解包开销，按计划回退该缓存步骤（保留删除原 13KB 无效 SPM 缓存的优化）。
  - 原始 Xcode 编译中间缓存相关辅助脚本（`ci_restore_mtime.py`）随回退一并移除。

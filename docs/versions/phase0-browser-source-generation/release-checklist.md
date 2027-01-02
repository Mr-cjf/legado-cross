# Phase 0 发版执行清单（默认试用版 pre-release）

> 需求主文档：[README.md](./README.md)　|　检查日期：2027-01-02 04:59（UTC+8）　|　性质：只读环境检查 + 执行草案（本轮未执行任何 Git 写操作、未建 Release、未写密钥）

## 0. 结论前置

**当前不满足发版前提，不能发版。** 阻塞项：

1. 绑定功能分支 `feat/phase0-browser-source-generation` **不存在**；全部 Phase 0 改动在保护分支 `main` 的工作区里未提交，`main` 禁止直接提交。
2. 本地 `main` 落后 `origin/main` **32 个提交**，工作区含 **55 个已跟踪文件改动（含 2 个删除）+ 45 个未跟踪项**，且 Phase 0 与既有需求改动混杂。
3. 验收未做：验收标准 0 项勾选；未构建、未真机/真实站点验证；书源使用期诊断 M1 缺设计/实施记录。
4. `gh` CLI 未登录，无法读取 Actions 运行日志与仓库 Secrets/Variables；发版时执行 `gh release create` 需先授权并登录。

## 1. 环境检查结果（只读）

### 1.1 分支与同步状态

| 项 | 实测结果 | 依据 |
| --- | --- | --- |
| 当前分支 | `main`（保护分支） | `git branch --show-current` |
| 本地 HEAD | `a883625`（Merge PR #99 `fix/explore-11`，2027-01-02 02:39:16 +0800） | `git log -1 HEAD` |
| 远程跟踪 `origin/main` | `956efae`（Merge PR #111 `fix/host-p0-globals`，2027-01-02 04:54:10 +0800） | `git fetch origin`（仅更新远程跟踪引用，未改工作区）后 `git log -1 origin/main` |
| 领先 / 落后 | **领先 0，落后 32**（任务书所写「落后 27」已漂移） | `git rev-list --left-right --count HEAD...origin/main` → `0 32` |
| 本地 tag 是否存在 `v1.0.34` | 否；本地 `v1.0.3x` 仅有 `v1.0.31`、`v1.0.32`、`v1.0.33` | `git tag -l 'v1.0.3*'` |
| 远端 tag 是否存在 `v1.0.34` | 否；`git ls-remote --tags origin 'v1.0.3*'` 只返回 v1.0.31 / v1.0.32 / v1.0.33 | `git ls-remote` |
| 版本号（唯一来源 `apps/reader/pubspec.yaml` 的 `version`） | 本地 HEAD 与工作区：`1.0.32+33`；`origin/main`：`1.0.34+35` | `git show HEAD:apps/reader/pubspec.yaml`、`git show origin/main:apps/reader/pubspec.yaml` |
| 绑定功能分支 | 本地与远端均无 `feat/phase0-browser-source-generation` 或含 `phase0`/`browser` 的分支（`git branch -a`） | — |

### 1.2 Release 与 GitHub CLI

| 项 | 实测结果 | 依据 |
| --- | --- | --- |
| `gh auth status` | **未登录**：`You are not logged into any GitHub hosts. To log in, run: gh auth login` | `gh auth status`（退出码 1） |
| `GH_TOKEN` / `GITHUB_TOKEN` 环境变量 | 均未设置 | `$env:GH_TOKEN` / `$env:GITHUB_TOKEN` 为空 |
| `gh release list` / `gh secret list` / `gh variable list` | 均失败（退出码 1，提示未登录）→ **Secrets / Variables 是否已配置无法核实** | `gh` 输出 |
| GitHub 只读 API（MCP，登录为 `Mr-cjf`）最近 10 条 Release | 最新 `v1.0.33`「映想 1.0.33」，published `2027-01-01T19:58:05Z`，`prerelease=false`，`draft=false`；其后没有 `v1.0.34` 或 `preview-*` 条目 → **v1.0.34 尚未发布**（无 tag、无 Release） | GitHub Release 列表只读查询 |
| `origin/main` 当前版本未发布的原因 | 无法核实（`gh` 未登录，读不到 Actions「自动构建」「自动发布」运行日志）；`git log origin/main` 显示 `899d0d3 chore: 将版本号升至 1.0.34+35`（PR #109），此后 `956efae` 已合入 main | 需登录后 `gh run list --workflow "自动构建"` / `gh run list --workflow "自动发布"` 核实 |

### 1.3 工作流引用的签名 Secrets / Variables（只列名称，不含值；是否已配置**未核实**）

| 平台 | Secrets（`secrets.*`） | Variables（`vars.*`） | 依据 |
| --- | --- | --- | --- |
| Android | `LEGADO_ANDROID_KEYSTORE_BASE64`、`LEGADO_ANDROID_STORE_PASSWORD`、`LEGADO_ANDROID_KEY_ALIAS`、`LEGADO_ANDROID_KEY_PASSWORD` | `LEGADO_ANDROID_CERT_SHA256`（签名指纹门禁）、`LEGADO_ANDROID_MIGRATION_FROM`（一次性迁移例外，撤下需 workflow 权限） | `.github/workflows/ci.yml:340-343`、`.github/workflows/android-signing.yml` |
| macOS | `LEGADO_MACOS_CERTIFICATE_BASE64`、`LEGADO_MACOS_CERTIFICATE_PASSWORD`、`LEGADO_MACOS_KEYCHAIN_PASSWORD`、`LEGADO_MACOS_NOTARY_APPLE_ID`、`LEGADO_MACOS_NOTARY_PASSWORD`、`LEGADO_MACOS_NOTARY_TEAM_ID` | `LEGADO_MACOS_SIGNING_IDENTITY` | `.github/workflows/ci.yml:572-578`；`origin/main` 已把签名/公证迁入 `.github/workflows/release-auto.yml` 的 `notarize-macos` job（本地工作区为旧版） |
| iOS | `LEGADO_IOS_CERTIFICATE_BASE64`、`LEGADO_IOS_CERTIFICATE_PASSWORD`、`LEGADO_IOS_PROVISIONING_PROFILE_BASE64` | `LEGADO_IOS_EXPORT_METHOD`、`LEGADO_IOS_TEAM_ID` | `.github/workflows/ci.yml:821-825` |
| release-auto / docs-sync | 仅用仓库自带 `secrets.GITHUB_TOKEN`（无额外 secret） | — | `.github/workflows/release-auto.yml:65,101` |

> 依据 `AGENTS.md`（`origin/main` 版本「macOS 签名/公证凭据」「iOS 签名凭据（可选）」）：macOS 缺凭据 → 未签名 ZIP（仅测试，不得正式发行）；iOS 缺凭据 → 未签名 IPA；Android 正式签名由 `android-signing.yml` 门禁。**未核实任何 secret 已配置**，需用户执行 `gh auth login` 后 `gh secret list` / `gh variable list` 核对。

### 1.4 工作区未提交改动

`git status --short` 共 **100 行**：53 项 ` M`、2 项 ` D`、45 项 `??`（`git diff --shortstat`：55 files changed, 5568 insertions(+), 1991 deletions(-)，含 2 个删除）。与任务书写的「34 修改 + 29 未跟踪」已漂移。

**归属为 Phase 0（本次目标需求）**（按文件路径与名称推断，提交前需逐文件 `git diff` 确认；同名文件如 `platform_capabilities.dart`、`app_runtime.dart`、`app_services.dart`、`main.dart` 含混合改动）：

- 新增未跟踪：`apps/reader/lib/services/browser/`（`browser_bridge.dart`、`browser_models.dart`、`browser_service.dart`）
- 新增未跟踪：`apps/reader/lib/features/reader/presentation/browser/`（`browser_tab.dart`、`browser_toolbar.dart`）
- 新增未跟踪：`apps/reader/lib/app/browser_webview.dart`
- 新增未跟踪：`apps/reader/lib/services/agent_host/source_generation_sop.dart`
- 新增未跟踪：`apps/reader/lib/services/mcp/html_analyzer.dart`、`apps/reader/lib/services/mcp/page_probe_service.dart`
- 修改：`apps/reader/lib/services/mcp/mcp_tools.dart`、`mcp_server.dart`、`apps/reader/lib/services/agent_host/dsh_web_host.dart`、`apps/reader/lib/app/app_runtime.dart`、`apps/reader/lib/app/app_services.dart`、`apps/reader/lib/main.dart`、`apps/reader/lib/core/platform/platform_capabilities.dart`（`browserTab` 门禁；同文件另有平台适配改动）
- 修改文档：`docs/agent-integration.md`（§11.9 书源生成 SOP 注入）
- 未跟踪设计稿：`docs/design/modu-ui-handoff/browser-source-generation/`（`README.md`、`index.html`）
- 新增测试（按 2027-01-02 政策 Flutter 测试代码不再入库，需用户决定去留）：`test/app/browser_webview_controller_test.dart`、`test/services/browser/`、`test/services/mcp/mcp_browser_tools_test.dart`、`mcp_page_tools_test.dart`、`mcp_runtime_browser_wiring_test.dart`、`page_probe_service_test.dart`、`html_analyzer_test.dart`、`test/services/agent_host/source_generation_sop_test.dart`、`test/features/reader/presentation/`（部分）

**归属既有改动（非 Phase 0，不应随本需求 PR 带入）**：

- 整本下载 / 下载缓存 / 刷新按钮（`download-cache-management`、`reader-unicode-preload-download`、`reader-refresh-button` 等需求）：`apps/reader/lib/services/reader_download/*`、`lib/features/reader/data/book_download_manager.dart`（删除）及 `book_download_manager_test.dart`（删除）、`legacy_book_download_migration.dart`、`reader_image_*`（`reader_image_cache.dart` 修改 + `reader_image_service.dart`、`reader_image_offline_store.dart`、`reader_image_headers.dart`、`reader_image_uri.dart` 新增）、`reader_cache_stats.dart`、`reader_cache_management_page.dart`、`settings_download_cache_section.dart`、`reader_page.dart`、`image_reader_page.dart`、`reader_shell.dart`、`reader_content_repository.dart`、`reader_controller.dart`、`reader_settings.dart`、`reader_download_sheet.dart`、`settings_data_about_section.dart`、`settings_page.dart`、`settings_preferences_section.dart`、`settings_route.dart`、`shelf_page.dart`、`core/platform/network_type_probe.dart`、`android/.../NetworkTypeChannel.kt`、`MainActivity.kt` 及对应测试
- 听书 / 投屏（无独立需求文档）：`apps/reader/lib/features/reader/speech/`、`apps/reader/pubspec.yaml`（新增 `flutter_tts: ^4.2.5`）、`pubspec.lock`、`macos/Flutter/GeneratedPluginRegistrant.swift`、`windows/flutter/generated_plugin_registrant.cc`、`windows/flutter/generated_plugins.cmake`、`test/features/reader/cast_resolver_test.dart`、`cast_store_test.dart`、`speech_segmenter_test.dart`
- 平台适配：`core/platform/platform_capabilities.dart` 的 system proxy / 平台能力部分、`test/core/engine/system_proxy/system_proxy_provider_test.dart`、`test/core/platform/platform_capabilities_test.dart`
- 其它设计稿与文档：`docs/design/modu-ui-handoff/download-cache-management/`（未跟踪）、`reader-refresh-button/`（未跟踪）、`docs/design/modu-ui-handoff/visual-spec.md`（U-35/U-36/U-45/U-46 更新）
- **归属待确认（检查期间其他并行任务新增，2027-01-02）**：`apps/reader/lib/services/agent/source_draft_conflicts.dart`、`apps/reader/lib/services/agent/source_rule_patch.dart`（名称指向书源草案冲突 / 规则补丁，可能与本需求或书源使用期诊断相关；提交前按实际需求归属核对）
- 不应提交：`.openidea/`（IDE 本地产物）

## 2. 发版前置：分支与改动整理（需用户授权后执行）

```powershell
# 0) 只读核对（任何时候都可先跑）
git status --short
git branch --show-current
git rev-list --left-right --count HEAD...origin/main

# 1) 创建功能分支（携带工作区未提交改动；若被拒绝/冲突，停止并回报）
git switch -c feat/phase0-browser-source-generation

# 2) 只挑选 Phase 0 相关文件提交（先 git diff 逐文件确认；下列为骨架，按实际清单补全）
git add apps/reader/lib/services/browser apps/reader/lib/features/reader/presentation/browser `
  apps/reader/lib/app/browser_webview.dart apps/reader/lib/services/agent_host/source_generation_sop.dart `
  apps/reader/lib/services/mcp/html_analyzer.dart apps/reader/lib/services/mcp/page_probe_service.dart `
  docs/design/modu-ui-handoff/browser-source-generation docs/versions/phase0-browser-source-generation docs/versions/README.md
# 混合改动文件（mcp_tools.dart / mcp_server.dart / dsh_web_host.dart / app_runtime.dart / app_services.dart / main.dart / platform_capabilities.dart / docs/agent-integration.md）
# 需用 git add -p 按 hunk 挑选 Phase 0 部分，非 Phase 0 hunk 不提交
git add -p

# 3) 提交（范围仅 Phase 0 业务 + 对应设计/需求文档；无关测试按 AGENTS.md「提交前清理无关测试代码」处理）
git commit -m "feat(phase0): 内嵌浏览器 tab、BrowserService、MCP 工具与书源生成 SOP"

# 4) 同步最新 main（rebase 或 merge 二选一，需授权）；处理冲突重点：
#    docs/versions/README.md 索引、apps/reader/test（origin/main 已全部删除）、apps/reader/pubspec.lock、
#    .github/workflows/ci.yml 与 release-auto.yml（本地旧版 vs origin/main 新版）
git fetch origin
git rebase origin/main      # 或 git merge origin/main

# 5) 版本号（唯一来源 apps/reader/pubspec.yaml 的 version；须高于 origin/main 的 1.0.34+35，如 1.0.35+36，实际以用户确认的版本为准）
#    只改 pubspec.yaml 的 version 行，Android versionName/versionCode 由 CI 从 version 派生
```

**非 Phase 0 改动的去路**（需用户决定）：`git stash push -m "phase0-non-phase0" -- <非 Phase 0 路径>`，或留在 `main` 工作区由各自需求分支处理，或另建备份分支。

## 3. 验收（发版前提）

```powershell
# 静态门禁（origin/main 最新政策的唯一 Flutter 验证命令；2027-01-02 起不再运行 flutter test）
pwsh -NoProfile -Command 'Set-Location -LiteralPath apps/reader && flutter analyze --no-pub'
```

- 说明：`flutter pub get` 在 `apps/reader` 下执行；本仓库已按用户要求删除 `apps/reader/test`、`apps/reader/test_driver`（origin/main `fcf9b3a`），**本清单不列 `flutter test` 命令**。若用户要求保留 Phase 0 测试文件，需单独授权并在合并前解决测试政策冲突。
- Python 测试（不受影响，按需）：`python3 -m unittest discover -s scripts/dsh -p 'test_mobile*.py' -v`。
- 功能验收（需真机/真实站点，逐项对照主文档「验收标准」）：
  1. 浏览器 tab 入口 / 地址栏规则 / AI 开关默认关与工具被拒 / 横幅与接管 / 手动暂停 30 秒 / 待办与 SnackBar；
  2. MCP 7 个工具在真实页面的取证与错误码；SOP 注入（首行标记、幂等、`.bak` 备份、失败不阻断）；
  3. 书源生成闭环：真实书站取证 → `analyze_html` → `save_source` 草案 → `debug_source` 四链路 → 用户确认入库（不自动确认）；
  4. 书源使用期诊断 M1 与 DSH 打通（先补设计/实施记录）。
- 验收后：把主需求文档需求状态从 `开发中` 改为 `待验收` → `已验收`，链接真实验证记录（日志/截图/构建产物），未验证项保持未勾选。

## 4. 功能分支 → PR → 合并 main（需授权）

```powershell
git push -u origin feat/phase0-browser-source-generation
gh pr create --base main --head feat/phase0-browser-source-generation `
  --title "feat(phase0): 内嵌浏览器 tab 与书源生成闭环" `
  --body "主需求文档: docs/versions/phase0-browser-source-generation/README.md；验证记录见 ..."
gh pr checks <PR号> --watch     # 需先 gh auth login
gh pr merge <PR号> --merge      # 合并 PR（推送到 main，触发「自动构建」）
```

- `origin/main` 的 `.github/workflows/ci.yml` 只在 `push` 到 `main`（`branches: [main]`）或 `workflow_dispatch` 触发，**已无 PR 调试构建与测试 job**；PR 阶段以本地 `flutter analyze --no-pub` 为静态门禁。
- PR 引用主需求文档与验证结果；PR 仅包含 Phase 0 改动与文档，不带入既有需求改动。
- 合并（或 push 到 main）后触发「自动构建」：按改动路径选端（共有代码改动五端全选），构建 Android / Windows / Linux / macOS / iOS 产物并汇总。

## 5. 发布：试用版（默认路线）与自动正式版的取舍

> **注意**：`origin/main` 的 `.github/workflows/release-auto.yml` 监听「自动构建」`workflow_run completed`，在 `conclusion == 'success'`、`event == 'push'`、`head_branch == 'main'` 时**自动创建正式版 Release**（`scripts/auto_release.py`，`--latest`、tag `vX.Y.Z`、非 prerelease、并跑 `notarize-macos` 与 `docs-sync`）。这与「默认试用版 pre-release（人工 `gh release create preview-<7位提交> --prerelease`）」冲突，**需用户先决策**：
> - 选项 A：接受自动正式版（main push 成功且核心三端产物齐全即发布 vX.Y.Z）——无需人工创建；
> - 选项 B：坚持只发试用版——需避开/禁用自动发布（如 `gh workflow disable "自动发布"`，需授权）后人工创建 pre-release；或在发布前让「自动构建」不产出核心三端。
>
> 未决前不要 push 到 main，以免误发正式版。

试用版人工发布（选项 B，需用户授权并先 `gh auth login`）：

```powershell
# 1) 查看「自动构建」运行并等待成功（或 workflow_dispatch 指定 target：android / windows / desktop / all ...）
gh run list --workflow "自动构建" --limit 5
gh run view <run-id>

# 2) 下载产物 artifact 并核对 SHA256SUMS.txt / sha256（多端合并用 python scripts/merge_checksums.py --output SHA256SUMS.txt INPUT...）
gh run download <run-id> -D build/phase0-artifacts

# 3) 人工创建试用版（7 位提交取 main 上合并后提交的短 sha；资产名固定：legado-cross-android.apk、legado-cross-windows-x64.zip、legado-cross-linux-x64.tar.gz、legado-cross-macos-universal.zip、legado-cross-ios.ipa、SHA256SUMS.txt）
gh release create preview-<7位提交> <assets...> --prerelease --title "<标题>" --notes-file <说明.md>
#    说明首行独占版本标记：<!-- legado-cross-version: X.Y.Z+B -->；写更新点与最短验证路径
#    不预填虚构资产；不改动已发布版本与历史标记

# 4) 实测公开下载链接与 SHA256SUMS.txt 摘要

# 5) 同步文档（试用版人工；正式版由 docs-sync 自动）：updates/preview.json、updates/releases.json、README.md 下载入口、相关需求文档；
#    复核验证状态标注，不把待验证写成已验证；反馈用户含直接下载入口、更新点、最短验证路径
```

## 6. 风险清单

| 编号 | 风险 | 影响 | 缓解 |
| --- | --- | --- | --- |
| R1 | 保护分支 `main` 禁止直接提交；当前所有 Phase 0 改动在 `main` 工作区未提交 | 误提交到 main 违反保护规则 | 先 `git switch -c feat/phase0-browser-source-generation`（需授权），不直接 commit 到 main |
| R2 | 工作区混杂多需求改动（听书 `flutter_tts`、投屏、下载缓存、刷新按钮、平台适配） | 非 Phase 0 改动混入 PR，扩大范围与回归面 | 按第 1.4 节归属拆分；混合文件 `git add -p`；非 Phase 0 改动 stash 或另处理 |
| R3 | 本地落后 origin/main 32 提交；`origin/main` 的 `docs/versions/README.md` 索引已新增 `background-keep-alive`、`reader-body-json-residue` 等行并更新多条 | 合并/变基冲突；本地下述新行需与远端索引合并 | 先 rebase/merge origin/main 再在最新表尾追加本需求索引行；冲突时保留远端行 + 本需求行 |
| R4 | `release-auto.yml` 在 main push 成功且核心三端产物齐全时自动创建正式版 `vX.Y.Z`（非 prerelease） | 与「默认试用版 pre-release」冲突，可能误发正式版 | push main 前先决策（选项 A/B）；B 需禁用自动发布（需授权） |
| R5 | `origin/main` 已升至 `1.0.34+35` 但无 `v1.0.34` tag/Release；原因未核实（`gh` 未登录） | 版本状态异常；若 Phase 0 保持 1.0.34+35 可能不产生新 Release | 登录后查「自动构建」「自动发布」运行日志；发版前 bump `apps/reader/pubspec.yaml` 的 `version`（唯一来源）到新版本 |
| R6 | `gh` CLI 未登录、无 `GH_TOKEN` | 无法读 Secrets/Variables 配置、Actions 日志、无法 `gh release create` | 发版前 `gh auth login`（用户授权）；或确认改用 GitHub MCP |
| R7 | 设计稿 README 头部仍写「提案，待用户确认」，与「设计稿完成已确认」不符；P-01…P-12 待确认点未回填 | 验收依据不清 | 同步设计稿 README 状态与确认结论 |
| R8 | 书源使用期诊断 M1 无设计/实施文档与代码痕迹 | 验收范围不清，无法判定通过 | 验收前补齐设计/实施记录 |
| R9 | 未做任何构建/真机验证；WebView 各端差异（Android/iOS/Windows WebView2/Linux WebKitGTK）、SOP 依赖 dsh `minimal` preset 不加载 AGENTS.md 的兜底 | 真机功能可能不成立 | 按验收标准逐端验证，如实标注「待验证」 |
| R10 | `origin/main` 已删除全部 Flutter 测试代码（`fcf9b3a`），而本地工作区仍有 310 个测试文件（含改动/新增 Phase 0 测试） | 合并时测试文件冲突或被政策视为违规入库 | 与用户确认新增测试去留；合并时接受上游删除；不运行 `flutter test`；静态门禁用 `flutter analyze --no-pub` |
| R11 | `ci.yml` 按路径选端：纯文档/测试/清单改动不打包、不触发 Release | 只改文档的 push 不会产出 Release | 发版提交须含可打包代码（Phase 0 的 `lib/` 改动满足） |
| R12 | 发版须遵守 `app-self-update` 与 `background-app-update` 发布检查项（`preview-<7位提交>` 与独占行版本标记、Android 版本与构建号递增、同包名与签名、五端产物与校验、公开链接实测、同步 `updates/preview.json` 与下载入口） | 遗漏导致更新检查失效/签名基线错误 | 发布前逐项对照 `AGENTS.md`「试用版发布」与两份需求文档 |

## 7. 需用户授权项

1. 创建功能分支并提交（`git switch -c`、`git add`、`git commit`）。
2. 处理非 Phase 0 改动（`git stash` / 另建分支 / 保留原处），以及是否删除 Phase 0 新增测试文件。
3. 版本号 bump（`apps/reader/pubspec.yaml` 的 `version`，建议 `1.0.35+36`，以用户确认版本为准）。
4. 同步 `origin/main`（`git pull` / `rebase` / `merge`）与冲突处理。
5. `gh auth login`（或确认使用 GitHub MCP 读取/操作）。
6. 是否禁用 / 绕过 `release-auto.yml` 自动正式版（坚持试用版时）。
7. `git push` 功能分支、`gh pr create`、`gh pr merge`、push `main`。
8. `gh release create preview-<7位提交> ... --prerelease` 及上传资产、实测公开链接。
9. 修改 `updates/preview.json`、`updates/releases.json`、`README.md` 下载入口等发布文档。
10. 设计稿 README 状态同步与 P-01…P-12 确认结论落盘；书源使用期诊断 M1 设计与实施记录补充。

## 8. 本轮检查执行的只读命令（可复现）

```powershell
git branch --show-current
git status --short
git log -1 --format='%h %ci %s' HEAD
git log -1 --format='%h %ci %s' origin/main
git rev-list --left-right --count HEAD...origin/main
git show origin/main:apps/reader/pubspec.yaml | Select-String '^version:'
git show HEAD:apps/reader/pubspec.yaml | Select-String '^version:'
git tag -l 'v1.0.3*'
git ls-remote --tags origin 'v1.0.3*'
git fetch origin                       # 只更新远程跟踪引用，不改工作区（本轮已执行）
gh auth status
gh release list --limit 10
gh secret list
gh variable list
git ls-tree -r origin/main --name-only -- apps/reader/test | Measure-Object   # 0 个文件（已删除）
```

GitHub Release 列表通过 GitHub MCP 只读查询（登录 `Mr-cjf`）；`gh` CLI 未登录，其 `release`/`secret`/`variable` 命令均失败（退出码 1），对应结果无法核实，已在 1.2、1.3 节标注。

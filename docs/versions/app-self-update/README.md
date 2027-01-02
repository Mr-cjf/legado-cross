# app-self-update：书架「检查应用更新」与 Android 应用内安装

| 字段 | 内容 |
| --- | --- |
| 需求标识 | app-self-update |
| 需求名称 | 书架手动检查应用更新，Android 内下载校验后调起系统安装，Windows x64 引导下载新版 ZIP |
| 绑定功能分支 | 待绑定（用户明确授权本次直接使用 `main`，未另建功能分支） |
| 目标合并分支 | main |
| 需求状态 | 开发中 |
| 创建日期 | 2026-12-24 |
| 更新日期 | 2027-01-01 |

## 背景与目标

应用目前没有自己的更新入口，用户需要手动到发布页查找新版。本次在书架提供「检查应用更新」入口，让用户手动检查本 GitHub 仓库的试用版更新；Android 可在应用内下载并校验后调起系统安装确认，Windows x64 可检查版本并前往官方新版 ZIP 下载。与现有 dsh 运行时更新无关，用户始终掌控安装授权与确认，不做自动静默更新。

## 交付范围

- 书架入口「检查应用更新」；与 dsh 运行时更新相互独立；仅手动触发，不自动检查或静默更新。（2027-01-01 变更：检查时机由 [background-app-update](../background-app-update/README.md) 扩展为应用启动后/回前台/每 24 小时到期自动检查，仅提示、不自动下载、不静默安装；原「仅手动触发、不自动检查」约束不再沿用，原文保留。）
- 检查对象为该 GitHub 仓库的试用版发布。
- 明确展示当前版本与可用新版本；无更新时提示已是最新；检查失败可重试；下载过程显示进度。
- Android：在应用内下载新版 APK，先核对文件长度与 SHA-256，再在本机验证包名、签名和升级版本，明确用户授权后调起系统安装确认；首次需用户在系统中允许本应用安装未知来源应用。
- Windows x64：检查版本并可前往官方新版 ZIP 下载，保留原有安装。
- 版本计划：与文件导入功能同版，Android `1.0.1+2`，Windows x64 一并打包，合并推送 `main` 发布。

明确排除：不做自动检查或静默更新；只承诺 Android 的应用内安装，Windows x64 不承诺应用内自安装；不修改下载直链、预发布版号或下载入口（上线后按实际安排更新）。（2027-01-01 变更：自动检查已按 [background-app-update](../background-app-update/README.md) 启用，仅提示，仍不自动下载或静默安装；Windows 应用内更新改由该需求以应用内下载 + 生成的 `apply_update.ps1` 替换脚本（退出后替换、失败回滚、重启）实现，「Windows x64 不承诺应用内自安装」约束不再沿用；原文保留。）

## 功能与行为

- **入口**：书架提供「检查应用更新」按钮，由用户手动触发；该入口与 dsh 运行时更新无关。（2027-01-01 起由 [background-app-update](../background-app-update/README.md) 补充自动检查触发时机、后台下载与入口进度显示。）
- **检查范围**：从本 GitHub 仓库的试用版发布中获取版本信息，与当前应用版本比对。
- **版本展示**：检查后明确显示当前版本与可用新版本；无新版本时给出已是最新的提示。
- **错误重试**：检查失败时给出提示，可重新发起检查。
- **下载进度**：开始下载后展示进度；失败可重试。
- **Android 下载校验与安装**：应用内下载新版安装包，下载后依次核对文件长度及 SHA-256；通过后在本机验证包名、签名和升级版本；向用户明确说明并取得授权后，调起系统安装确认界面完成安装。校验或验证不通过时不进入安装并给出提示。
- **系统权限**：首次安装时，用户需在系统设置中允许本应用安装未知来源应用；授权与安装确认由用户掌控。
- **Windows x64**：可检查版本，并可前往官方新版 ZIP 下载；不自动替换，原安装保留。

## 发布与维护说明

- **版本检查来源**：读取本 GitHub 仓库的公开 API `releases?per_page=30`，包含试用版（pre-release）；发布说明中需有独占一行的机器标记 `<!-- legado-cross-version: 1.0.1+2 -->`（按实际版本填写），用于识别可用版本。独占一行指该行除标记本身外只允许空白；标记若出现在行内其他文字旁、跨行或格式非法，视为更新信息格式错误，不会退而采用 tag 或标题版本。
- **发布资产**：固定两份资产名（`legado-cross-android.apk`、`legado-cross-windows-x64.zip`）以及 `SHA256SUMS.txt`；Android 应用内更新下载后核对长度与 SHA-256。（2027-01-01 变更：由 [background-app-update](../background-app-update/README.md) 扩展为四端资产 `legado-cross-android.apk`、`legado-cross-windows-x64.zip`、`legado-cross-macos-universal.zip`、`legado-cross-linux-x64.tar.gz` 与 `SHA256SUMS.txt`；原文保留。）
- **兜底清单**：公开 API 返回 403/429（限流或拒绝访问）、连接失败或超时时，使用同仓库 `main` 分支的 `updates/preview.json` 作为兜底清单；API 的其他非 200 状态或协议/数据异常（重定向、格式错误、响应超限）不回退，直接报错。兜底清单与 API 使用同一套版本识别、资产与 SHA-256 校验规则（含独占行版本标记要求）。该文件仅包含已发布的新版，结构仿 GitHub releases 数组，元素字段为 `tag_name`、`name`、`body`、`draft`、`prerelease`、`assets[{name,state,size,digest,browser_download_url}]`。每次发布后同步更新该文件。（2027-01-01 调整：兜底清单随每次正式版发布同步为最新已发布版本条目，原「正式版不改 `updates/preview.json`」规则废止；此前该文件停在 `preview-d21be94`（1.0.18+19），限流回退时最高候选低于当前版本，导致误报「已是最新版本」，详见下文「回退清单现状」。）
- **版本递增**：每次 Android 发布需递增 `versionCode` 并同步校验与版本标记，保证可升级。
- **旧版升级**：尚未包含更新入口的旧版本，首次需手动覆盖安装一次（之后才可使用应用内更新）。
- **首次正式签名迁移**：公开旧版 `preview-db15d36` 使用测试/debug 签名，与正式发布证书不兼容，无法直接覆盖安装。首次正式签名版发布时，需在发布说明中提示用户先备份数据、卸载旧版 `preview-db15d36`、再手动安装正式签名 APK；发布后同步更新 `updates/preview.json` 与下载入口，并撤下 `LEGADO_ANDROID_MIGRATION_FROM`。此后正式签名版本保持同包名、同证书、更高 `versionCode`，可直接覆盖升级并保留数据。
- **每版试用版发布检查项**：
  - 沿用 `preview-<7位提交>` 发布 tag 与发布说明中独占一行的版本标记（见上文「版本检查来源」）。
  - Android 同步递增版本名与构建号（`apps/reader/pubspec.yaml` 的 `version`），并同步校验与版本标记。
  - Android 包使用正式发布证书签名，保持同包名与同一证书，保证可覆盖升级，不破坏既有已发布版本与历史标记；首次从测试签名旧版 `preview-db15d36` 迁移见上条。
  - 发布前确认 `android-signing` 环境已配置 4 个 Secret（`LEGADO_ANDROID_KEYSTORE_BASE64`、`LEGADO_ANDROID_STORE_PASSWORD`、`LEGADO_ANDROID_KEY_ALIAS`、`LEGADO_ANDROID_KEY_PASSWORD`）与 variable `LEGADO_ANDROID_CERT_SHA256`（公开指纹按 `keytool -list -v` 的 SHA256 去掉冒号转小写填写）；配置与迁移说明见 [android-dsh.md](../../android-dsh.md)。
  - 双端包齐全：`legado-cross-android.apk`、`legado-cross-windows-x64.zip` 与 `SHA256SUMS.txt` 一致。
  - 发布后实测公开下载链接可访问，并同步更新 `updates/preview.json` 与下载入口。

- **正式版 `v1.0.39` 的检查更新行为**：版本检查不按 `prerelease` 过滤，只在全部非 draft 发布中按版本标记取版本号最大者（`app_update_catalog.dart:299-312`）。Android / Windows / macOS / Linux 接受 `v1.0.39` 这类 semver tag（`app_update_transport.dart:174`：ASCII 字母数字与 `.-_+`，首字符为字母数字，不含 `..`）；iOS 只认 `preview-[0-9a-f]{7}`（`app_update_transport.dart:155,192`），选中 `v1.0.39` 时报「新版本标签信息无效」（`app_update_catalog.dart:383-384`），不视为可更新版本。
- **正式版仍需备齐各端资产**：判定版本更高后，Android 要求 `legado-cross-android.apk`、Windows 要求 `legado-cross-windows-x64.zip`、macOS 要求 `legado-cross-macos-universal.zip`、Linux 要求 `legado-cross-linux-x64.tar.gz`，各唯一且状态为已上传（`app_update_catalog.dart:344`、`401-403`）；正式版只上传 Android/Windows 两个包时，macOS / Linux 端检查更新报「新版本缺少 …」，不是「已是最新」。
- **回退清单现状：`updates/preview.json` 首条仍为最新正式版 `v1.0.23`（1.0.23+24），尚未随 1.0.24 正式版同步（应更新为 `v1.0.24` / 1.0.24+25，8 资产）**（2027-01-01 调整）：该清单只在公开 API 返回 403/429、超时或连接失败时兜底使用（`app_update_catalog.dart:263`）。此前它停在 `preview-d21be94`（1.0.18+19），且原规则「正式版不改 `updates/preview.json`」（`scripts/compare_android_signers.py` 原要求首条 `prerelease=true` + `preview-[0-9a-f]{7}`）使限流回退时最高候选低于当前 `1.0.22+23`，误报「已是最新版本」。现清单首条为最新正式版条目（`tag_name=v1.0.23`、`draft=false`、`prerelease=false`、body 首行 `<!-- legado-cross-version: 1.0.23+24 -->`、8 个 `state=uploaded` 资产），回退时与 API 主源选出同一版本；`scripts/compare_android_signers.py` 的首条校验相应放宽为允许 `vX.Y.Z` 正式版或 `preview-[0-9a-f]{7}` 试用版（仍要求 `draft=false`、`legado-cross-android.apk` 唯一且已上传、官方下载地址/大小/SHA-256 有效），以首条旧 APK 作为签名基线。
- **正式版发布说明仍用独占一行版本标记**：`<!-- legado-cross-version: 1.0.39+<build> -->`（构建号按实际填写）。带标记前缀但格式非法（行内混排、跨行）时直接报「更新信息格式错误」（`app_update_catalog.dart:174-179`），不回退 tag 或标题；只有整份说明完全没有标记时才会退回按 tag（`v1.0.39`，不带构建号，Android 端的构建号递增校验因此跳过）或标题解析（`app_update_catalog.dart:182-194`、`app_update_models.dart:190-196`）。

## 阶段成果

- 需求与验收计划已记录（本文档）。
- 功能实现、打包与实测验收由后续步骤完成并补充记录。

## 验收标准

- [ ] 书架存在「检查应用更新」入口，仅手动触发，与 dsh 更新功能互不影响。（2027-01-01 变更：触发时机见 [background-app-update](../background-app-update/README.md)——启动后、回前台、每 24 小时到期自动检查，仅提示、不自动下载、不静默安装；手动入口与 dsh 更新相互独立沿用。）
- [ ] 能检查本 GitHub 仓库试用版并明确展示当前版本与可用新版本；无更新时有提示。
- [ ] 检查失败时可重试；下载过程显示进度，下载失败可重试。（2027-01-01 起失败自动重试 3 次并显示第 n/3 次与倒计时，见 [background-app-update](../background-app-update/README.md)；本条的手动重试保留。）
- [ ] Android 下载后核对文件长度与 SHA-256；不一致时报错且不安装。
- [ ] 校验通过后本机验证包名、签名与升级版本；不符合时报错且不安装。
- [ ] 明确用户授权后才调起系统安装确认；首次需允许本应用安装未知来源应用；全程无静默或自动更新。（2027-01-01 变更：自动检查仅提示，不自动下载；安装仍需用户显式授权，见 [background-app-update](../background-app-update/README.md)。）
- [ ] Windows x64 可检查版本并前往官方新版 ZIP 下载，原安装保留。（2027-01-01 变更：Windows 改为应用内下载 + 生成的 `apply_update.ps1` 替换脚本在退出后备份/替换、失败回滚并重启，见 [background-app-update](../background-app-update/README.md)；本条沿用至该实现验收前。）
- [ ] 同版 Android `1.0.1+2` 与 Windows x64 打包，覆盖安装与重启后更新行为正常（待实测）。
- [ ] 公开 API 限流或不可达时可由 `main` 分支 `updates/preview.json` 兜底完成检查；每次发布后该清单同步更新且仅含已发布版本。
- [ ] 发布说明含独占行版本标记，资产名与 `SHA256SUMS.txt` 一致；Android 版本递增，旧版首次手动覆盖安装（待实测）。
- [ ] 实测结论补齐至本文档（当前待验证）。

## 依赖与待确认事项

- 依赖 GitHub 仓库的试用版发布与安装包下载地址；上线后按实际发布更新下载信息。
- 实测结论待补充。

## 关联文档

- [仓库 README](../../../README.md)
- [版本与功能分支规范](../README.md)
- 同版需求：[source-file-import](../source-file-import/README.md)

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2026-12-24 | 用户补充“而且 app 没有自己更新按钮”，并选择与文件导入同版 `1.0.1+2` 合并推送 `main` 发布；先记录需求与验收计划 | 新增应用自更新需求；版本与文件导入合并为同版 | 书架入口、更新逻辑、Android 安装流程、版本发布与文档索引 | 新建本需求文档并登记索引；原文件导入文档与根 README 本轮不改；实测结论待补充 |
| 2026-12-24 | 用户补充发布维护说明并引入 `androidx.core:core:1.13.1` | 新增发布标记、资产、`updates/preview.json` 兜底清单与版本递增要求 | 发布流程、更新检查与第三方声明 | 更新本文档发布与维护说明、验收项，并在 `THIRD_PARTY_NOTICES.md` 登记该依赖；实测结果待补充 |
| 2026-12-24 | 用户明确“完成一个功能或者完成一个 bug 就发版，方便我快速验证或者提需求”，授权后续每项发一版 | 新增每版试用版发布检查项；不改变已发布版本、历史标记与旧版升级说明 | 发布与维护说明、AGENTS.md 试用版发布规则、下一试用版版本号 | 在本文档“发布与维护说明”补充试用版检查项，`AGENTS.md` 增加试用版发布规则，`apps/reader/pubspec.yaml` 升至 `1.0.2+3`；本次不执行发版 |
| 2026-12-29 | Android 正式发布签名与首次迁移（android-signing-release-cert） | 补充正式签名环境配置、首次从测试签名旧版 `preview-db15d36` 迁移及发布后同步清单、撤下迁移变量 | 发布与维护说明、每版发布检查项 | 更新本文档发布与维护说明与检查项；不改变既有已发布版本、历史标记与验收标准 |
| 2027-01-01 | 新需求 [background-app-update](../background-app-update/README.md)（绑定功能分支 `feature/background-app-update`）；原「仅手动触发、不自动检查或静默更新」与「Windows x64 不承诺应用内自安装」两项约束按新需求变更 | 原：仅手动触发检查；不做自动检查或静默更新；只承诺 Android 应用内安装，Windows x64 只引导下载 ZIP。新：应用启动后、回前台、每 24 小时到期自动检查新版本（仅提示，不自动下载、不静默安装）；所有失败自动重试 3 次并显示次数与倒计时；应用内后台下载、断点续传与重启恢复；Windows 应用内下载 + 生成的 `apply_update.ps1` 替换脚本（退出后替换并重启、失败回滚）、macOS/Linux 应用内更新链路、进度填充下载按钮 | 交付范围、功能与行为「入口」、验收标准中的触发时机/重试/Windows 安装项；`docs/versions/README.md` 的 `app-self-update` 行 | 在本文档对应条款后加注变更指向，历史原文与既往变更记录保持原样；冲突验收项已标注；新需求另建文档并登记索引；实现与实测验收在 `feature/background-app-update` 进行（2027-01-01 复审更正：Windows 实际实现为应用内下载 + 生成的 `apply_update.ps1` 替换脚本，无唯一实例锁/外部辅助进程） |
| 2027-01-01 | 1.0.16+17 发布后回写（当前预发布 `preview-d0b1b26`，PR #28 合并 `d0b1b26`；前序 `preview-3356371`，PR #27 合并 `3356371`；前序 `preview-b306b7d`，PR #26 合并 `b306b7d`） | 原无 1.0.16+17 发布记录 → 已发布试用版 1.0.16+17 `preview-d0b1b26`（Release id `505825344`；CI run `53034589886` success；3 资产 sha256 与 `SHA256SUMS.txt` 核对一致）；前序 `preview-3356371`（Release id `505821074`；CI run `53034363454` success；5 资产含 macOS/Linux 发行包）与 `preview-b306b7d`（Release id `505814072`；CI run `53031899616` success；4 资产，macOS unsigned 未上传） | 本文档变更记录、`updates/preview.json`、`README.md`、`docs/windows-install.md`、`docs/evidence/background-app-update/release.md` | 只回写发布记录与下载入口，未改代码、版本号与验收标准 |
| 2027-01-01 | 检查更新回退误报修复（`v1.0.22` 匿名 API 403/429 时回退 `updates/preview.json` 仍为 `preview-d21be94`（1.0.18+19），最高候选低于当前 `1.0.22+23`，误报「已是最新版本」） | 原「正式版不改 `updates/preview.json`」且 `scripts/compare_android_signers.py` 要求首条 `prerelease=true` + `preview-[0-9a-f]{7}` → 兜底清单随每次正式版发布同步为最新已发布版本条目（本次 `v1.0.23`，1.0.23+24，8 资产），签名校验放宽为允许 `vX.Y.Z` 正式版或 `preview-[0-9a-f]{7}` 试用版首条（仍要求 `draft=false`、APK 唯一已上传、官方地址/大小/SHA-256 有效） | 发布与维护说明（兜底清单、回退清单现状）、`updates/preview.json`、`scripts/compare_android_signers.py`、`AGENTS.md` 正式版发布规则 | 更新清单与校验脚本并同步文档；不改 App 源码、版本号与 workflows；后续可把「发布时自动更新 `updates/preview.json`」接入自动发布流程 |

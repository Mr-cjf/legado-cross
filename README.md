# legado-cross

## 下载试用版

**[下载 Android APK](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.44/legado-cross-android-1.0.44.apk)**　**[下载 Windows x64 ZIP](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.44/legado-cross-windows-x64-1.0.44.zip)**　**[下载 macOS Universal ZIP](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.44/legado-cross-macos-universal-1.0.44.zip)**　**[下载 iOS IPA](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.44/legado-cross-ios-1.0.44.ipa)**

[版本说明](https://github.com/Mr-cjf/legado-cross/releases/tag/v1.0.44) · [SHA-256 校验和](https://github.com/Mr-cjf/legado-cross/releases/download/v1.0.44/SHA256SUMS-1.0.44.txt)

当前正式版为 1.0.44（`v1.0.44`）。本版同步 1.0.43 正式版发布信息、下载入口与更新清单；同步 1.0.43 正式版发布信息、下载入口与更新清单（PR #145）。Android 7.0 及以上（minSdk 24），安装这一个 APK 即可。本版使用正式发布签名，与旧测试签名版不兼容覆盖安装——先备份阅读数据，卸载旧版 `preview-db15d36`，再手动安装本版 APK，此后同证书可覆盖升级。已安装 `preview-6f1b942`（1.0.6+7）可直接覆盖升级。已安装 `preview-903a8de`（1.0.7+8）可直接覆盖升级。已安装 `preview-3362b4f`（1.0.8+9）可直接覆盖升级。已安装 `preview-394d901`（1.0.9+10）可直接覆盖升级。已安装 `preview-14d0a2d`（1.0.10+11）可直接覆盖升级。已安装 `preview-614359c`（1.0.11+12）可直接覆盖升级。已安装 `preview-8204dcb`（1.0.12+13）可直接覆盖升级。已安装 `preview-e231a17`（1.0.13+14）可直接覆盖升级。已安装 `preview-c6af740`（1.0.14+15）可直接覆盖升级。已安装 `preview-cb0aa73`（1.0.15+16）可直接覆盖升级。已安装 `preview-d0b1b26`（1.0.16+17）可直接覆盖升级。已安装 `preview-4f6cc58`（1.0.17+18）可直接覆盖升级。已安装 `preview-d21be94`（1.0.18+19）可直接覆盖升级。已安装 `v1.0.19`（1.0.19）可直接覆盖升级。已安装 `v1.0.20`（1.0.20）可直接覆盖升级。已安装 `v1.0.21`（1.0.21）可直接覆盖升级。已安装 `v1.0.22`（1.0.22）可直接覆盖升级。已安装 `v1.0.23`（1.0.23）可直接覆盖升级。已安装 `v1.0.24`（1.0.24）可直接覆盖升级。已安装 `v1.0.25`（1.0.25）可直接覆盖升级。已安装 `v1.0.26`（1.0.26）可直接覆盖升级。已安装 `v1.0.27`（1.0.27）可直接覆盖升级。已安装 `v1.0.28`（1.0.28）可直接覆盖升级。已安装 `v1.0.31`（1.0.31）可直接覆盖升级。已安装 `v1.0.32`（1.0.32）可直接覆盖升级。已安装 `v1.0.33`（1.0.33）可直接覆盖升级。已安装 `v1.0.34`（1.0.34）可直接覆盖升级。已安装 `v1.0.35`（1.0.35）可直接覆盖升级。已安装 `v1.0.36`（1.0.36）可直接覆盖升级。已安装 `v1.0.37`（1.0.37）可直接覆盖升级。已安装 `v1.0.38`（1.0.38）可直接覆盖升级。已安装 `v1.0.39`（1.0.39）可直接覆盖升级。已安装 `v1.0.40`（1.0.40）可直接覆盖升级。已安装 `v1.0.41`（1.0.41）可直接覆盖升级。已安装 `v1.0.42`（1.0.42）可直接覆盖升级。已安装 `v1.0.43`（1.0.43）可直接覆盖升级。

Windows x64：将 `legado-cross-windows-x64.zip` 完整解压到任意可写目录后运行其中的 `legado_cross.exe`（本版（`v1.0.44`）为平铺结构、无顶层目录，解压即用；`preview-c6af740`（1.0.14+15）及更早的包内顶层为 `legado-cross-windows-x64/` 目录）。本版未签名，运行前需安装 VC++ 2015–2022 x64 Redistributable，详见 [windows-install.md](docs/windows-install.md)。

首次使用内嵌 dsh 需要联网。API Key 会明文保存在本机，请只在可信设备上配置。

Android 的验证范围限于模拟器，尚未验证 ARM64 真机与真实模型。Windows 净环境尚未验证。详细状态见下方「验收状态」。

**独立项目、非官方**：本项目是受 Legado（Android 阅读 APP）使用体验启发的跨平台重写项目，与上游 Legado 项目无隶属或背书关系；当前已完成 Wave 1–5（书源引擎、阅读器、MCP/调试 WebSocket、外置 dsh Agent 接入闭环），发布验收（Wave 6）进行中；Wave 7 内嵌 dsh Agent 宿主（Windows）已实现并通过本地 stub 与真实官方 DeepSeek 模型自动验收（证据 `docs/evidence/wave-7/acceptance-real-model.md`；Android 内置 PRoot 路线未采纳）。**Android 单 APK 内嵌 dsh（模拟器专用 debug 入口已通过，正式入口 release APK 已通过模拟器 UI 验收，真实 API 模型与 ARM 真机待验收）**：生产代码走随包 digidem/nodejs-mobile v24.24.0-0（Node v24.24.0）+ 官方 npm 纯 JS `@deepseek-ai/dsh`（`sdk-minimal`），rc.3 锁清单 `apps/reader/assets/dsh/android-dsh-lock.json` 已落盘（当前权威清单与依赖表见 `docs/evidence/wave-7/android-js-dependencies.md`，含 `sdk-minimal`、`undici`，`node-addon-*` 不安装）；阶段 4（最终锁）已在 Windows 临时副本通过 Android 安装/更新代码验证（非手机设备结果，见 `docs/evidence/wave-7/android-npm-install-smoke.md` 阶段 4；早期阶段 3 作为历史保留），支持独立检查更新与回退；用户无需另装服务或配对，模型在应用内配置（可恢复默认 `DEEPSEEK_API_KEY` 凭据，不迁移/不删旧 Key），进程内可切换会话，重启后本地记录可看但上下文不可恢复、需新建会话，SDK 仅接阅读 MCP。Windows x64 受管运行时已通过两版独立更新测试（`docs/evidence/wave-7/windows-update-smoke.md`，夹具旧基线，仓库基线仍 `0.3.0rc2`）；Android 16 x86_64 模拟器（emulator-5556）已用专用 debug 入口通过真实 AppRuntime、内置 Node、官方 npm 干净安装、真实 MCP `list_sources`（本地模拟模型）、rc.3→rc.4→回退 rc.3 与退出释放 PID/端口（`docs/evidence/wave-7/android-single-app-smoke.md`）；正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、仅本地验收、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证）；以往 Android 模拟器证据（旧版阅读/三态面板与独立 Node 探针）和旧伴侣实验不等同本路线验收。详见 `docs/roadmap.md`，运行时更新与 Android 路径见 [dsh-updates.md](docs/dsh-updates.md)、[android-dsh.md](docs/android-dsh.md)、[android-js-dependencies.md](docs/evidence/wave-7/android-js-dependencies.md)。

## 应用内自更新

书架「检查应用更新」提供应用内更新入口（与 dsh 运行时更新相互独立）。应用启动后、回到前台以及距上次检查满 24 小时时自动检查新版本；发现新版本只提示，不自动下载、不静默安装，同一版本只主动提示一次。下载在应用内后台进行：关闭更新对话框或继续阅读不会取消下载，书架入口显示进度，可重开更新对话框继续查看并完成安装。失败自动重试 3 次（退避 2s / 5s / 10s，界面显示第 n/3 次与倒计时，可取消，耗尽后改为手动重试）；下载支持 HTTP Range 断点续传，应用重启后自动继续未完成的下载（保留分片、不重置重试预算，预算耗尽转失败），并恢复未完成的重试与待确认操作；状态保存在 `<support>/app_updates/state.json`（Windows 为 `%APPDATA%\dev.example\legado_cross\app_updates\state.json`）。

各端更新方式：

- **Android**：应用内下载新版 APK，核对长度与 SHA-256，再由原生层复验包名、签名与升级版本，用户显式授权后调起系统安装确认（首次需允许本应用安装未知来源应用）。
- **Windows**：应用内下载 `legado-cross-windows-x64.zip` 并校验后生成替换脚本 `apply_update.ps1`；退出应用后由脚本备份旧文件、替换为新版本并重启应用，失败自动回滚，结果写入 `<support>/app_updates/apply_result.json`。也可手动解压新版覆盖安装目录。
- **macOS**：新增发行包 `legado-cross-macos-universal.zip`（`legado_cross.app`，关闭沙盒、Developer ID 签名并公证）；应用内下载校验后生成 `apply_update.sh` 替换 `.app`（替换前对新 `.app` 执行 `codesign --verify --deep --strict`，校验失败则替换终止并记录失败；系统无 `codesign` 时跳过并记录告警），失败回滚。
- **Linux**：新增发行包 `legado-cross-linux-x64.tar.gz`（保留可执行权限）；应用内下载校验后生成 `apply_update.sh` 替换可写安装目录；安装在系统包管理目录等不可写位置时替换失败并写入失败结果、界面提示更新失败，可手动解压新版覆盖更新。
- **iOS**：仅检查版本并打开官方发布页，不提供应用内安装。

已知限制：macOS 采用直发 Release（关闭沙盒，不走 App Store），需 Developer ID 签名并完成公证；未签名或未公证的包仅用于测试，不得作为正式发行。当前正式版（`v1.0.44` / 1.0.44）提供 Android APK、Windows x64 ZIP、Linux x64 tar.gz 与合并 `SHA256SUMS.txt` 四资产，另提供带版本号副本（`legado-cross-android-1.0.44.apk`、`legado-cross-windows-x64-1.0.44.zip`、`legado-cross-linux-x64-1.0.44.tar.gz`、`SHA256SUMS-1.0.44.txt`），旧名资产保留供 App 内更新；四端发行包（另含 macOS universal ZIP）由本分支（`feature/background-app-update`）引入的四端 CI 发布支持，详见 [background-app-update](docs/versions/background-app-update/README.md)。本机仅 Windows 可验证应用内更新流程，macOS/Linux/iOS 待验证，状态见 [platform-matrix.md](docs/platform-matrix.md)。

## 安装包与文档入口

- **开发者本机构建产物**，`build/legado-cross-android.apk`、`build/legado-cross-windows-x64.zip`、`build/legado-cross-macos-universal.zip`、`build/legado-cross-linux-x64.tar.gz` 是开发者在本机构建的产物路径，供开发与验证使用（打包脚本 `scripts/package_windows.py`、`scripts/package_macos.py`、`scripts/package_linux.py`，校验和合并 `scripts/merge_checksums.py`）。Android 使用说明见 [android-dsh.md](docs/android-dsh.md)，Windows x64 安装、卸载与数据位置见 [windows-install.md](docs/windows-install.md)，应用内自更新见 [background-app-update](docs/versions/background-app-update/README.md)。
- **运行时更新与回退**：Android 与 Windows 的发行源、基线和更新规则见 [dsh-updates.md](docs/dsh-updates.md)。
- **验收状态**：当前锁清单与依赖表以 `docs/evidence/wave-7/android-js-dependencies.md` 为权威。Android 单 APK 的 npm 安装/升级/回退已在 Windows 临时副本用 Android 安装/更新代码通过阶段 4（最终锁，见 `docs/evidence/wave-7/android-npm-install-smoke.md` 阶段 4；早期阶段 3 作为历史保留），非手机设备结果。Android 16 x86_64 模拟器（emulator-5556）已用专用 debug 入口通过真实 AppRuntime、内置 Node、官方 npm 干净安装、真实 MCP `list_sources`（本地模拟模型）、rc.3→rc.4→回退 rc.3 与退出释放 PID/端口（`docs/evidence/wave-7/android-single-app-smoke.md`）；正式入口 release APK 仅安装一次，在 Android 16 x86_64 干净 AVD（5558）通过首次安装、书架演示书离线阅读、内嵌 npm 准备、UI 独立更新 rc.3→rc.4→回退 rc.3、许可页、重开与模式切换（`docs/evidence/wave-7/android-release-ui.md`；重开为 force-stop 后重开，原生库映射未核验；debug 证书、仅本地验收、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证）；专用 debug 入口为模拟模型 + 真实 MCP `list_sources`。新版构建 v3 APK 已通过静态检查（`docs/evidence/wave-7/android-single-app-build.md` 第 12 节），仍为 debug 签名。现有 Android 设备实测证据（`docs/evidence/wave-6/android.md`、`android-current.md` 与 `docs/evidence/wave-7/android-node-smoke.md`）单列，不代表本路线正式验收。公开下载区提供的是试用版，上述验收状态与未验证部分保持不变。
- [墨读三端书源交互样稿与开发交接](docs/design/modu-ui-handoff/README.md) 可离线预览，附页面流程、Flutter 接入位置与验收用例。
- **UI 稿快速预览**：以下均为离线 HTML，双击即可在浏览器打开，无需构建。
  - [三端预览器](docs/design/modu-ui-handoff/index.html)：选手机、平板或桌面，按旁注操作查看三端样稿。
  - [离线交互原型](docs/design/modu-ui-handoff/prototype/discovery.html)：导入书源、发现、搜书、详情与阅读的完整交互稿。
  - [圆形主题揭示](docs/design/modu-ui-handoff/circular-theme-reveal/index.html)：昼夜主题切换的圆形揭示动效（[说明](docs/design/modu-ui-handoff/circular-theme-reveal/README.md)，同目录 `previews/` 附静态帧）。
  - [左右手侧边栏](docs/design/modu-ui-handoff/sidebar-navigation/index.html)：手机侧边栏与左右手模式（[说明](docs/design/modu-ui-handoff/sidebar-navigation/README.md)，同目录 `previews/` 附截图）。
  - [搜索框下联想](docs/design/modu-ui-handoff/search-suggest/index.html)：搜书框下联想交互设计稿（[说明](docs/design/modu-ui-handoff/search-suggest/README.md)，同目录 `previews/` 附截图）。

## 定位与目标

- 借鉴 Legado 的使用体验，以净室方式独立打造自己的跨平台阅读客户端：手机（Android / iOS）+ 桌面（Windows / macOS / Linux）+ HarmonyOS。
- 兼容 Legado 书源 JSON 格式（净室独立实现，不复制上游代码与界面资源）。
- 集成外置 dsh Agent，通过 MCP + 调试 WebSocket 辅助生成与调试书源。
- 自有代码默认 **MIT** 许可；不得引入 GPL/AGPL 代码（详见 `docs/licensing.md`）。

## 添加书源

书架「添加书源」窗口保留输入链接与粘贴 JSON 两种方式，同时支持『从文件导入』：用系统文件选择器选取 UTF-8（可含 BOM）的 `.json` 或包含 Legado 书源 JSON 结构的 `.txt` 文件，内容可为单个书源对象或数组，文件最大 64 MiB（按 UTF-8 编码字节数计算）。粘贴 JSON 上限保持 2 MiB；从链接下载的书源响应体按 64 MiB 限额、单次最多等待 300 秒。导入只解析本地书源数据，不请求文件中的 URL；重复地址按原有规则更新，部分成功时会提示结果。取消选择会保留窗口中已有输入。该功能计划随 Android `1.0.1+2`（Windows x64 一并打包）提供，当前验证进度与验收记录见 [source-file-import](docs/versions/source-file-import/README.md)；大书源导入上限提升与性能优化见 [book-source-large-import](docs/versions/book-source-large-import/README.md)。

## 协作规范与版本文档

- [AGENTS.md](AGENTS.md)：所有 Agent 与贡献者共用的任务入口、协作流程与项目专属工程规则。
- [CONTRIBUTING.md](CONTRIBUTING.md)：贡献者上手步骤、提交与评审要求。
- [规范索引](docs/standards/README.md)：工作区与信息保护、Git 工作流、配置与发布、外部系统接入、验证与交付等主题规范。
- [版本与功能分支规范](docs/versions/README.md) 与[需求文档模板](docs/versions/_template.md)：版本与功能分支绑定的需求文档组织、模板及需求索引。
- [.project-standards.yml](.project-standards.yml)：项目元数据、保护分支、对比基线、验证命令与验证预算配置。

## 目录结构

```
legado-cross/
├─ .agents/
│  └─ skills/git-commit/ # git-commit 协作技能与脚本
├─ .github/
│  └─ workflows/         # CI 构建矩阵与自动发布工作流
├─ apps/
│  └─ reader/            # Flutter 客户端工程（书源引擎、阅读器、MCP/调试 WS、Agent 接入）
├─ docs/
│  ├─ architecture.md    # 架构与模块边界
│  ├─ design/            # 交互设计（书架、阅读、书源调试、Agent 会话；Wave 2 设计稿）
│  ├─ agent-integration.md # 外置/内嵌 dsh Agent 接入（MCP / 调试 WS / 内嵌 runtime / 脚本）
│  ├─ evidence/          # 波次验证证据（wave-5：L1 离线 / L2 真实 dsh；wave-6：Android 模拟器 / Windows 构建与沙箱 GUI / 未构建平台核对 / 截图；wave-7：内嵌 dsh 探针、stub 自动验收 `acceptance-k.md`、真实模型验收 `acceptance-real-model.md`（`logs/real/`）、关闭后端口重绑离线补验 `embedded-shutdown.md`、模型可选项实测 `sdk-model-options.md`、许可清单、分发评估、Android 探测）
│  ├─ licensing.md       # 许可与净室实现规则
│  ├─ platform-matrix.md # 六端工具链与验证状态
│  ├─ dsh-updates.md     # 内嵌 runtime 更新、回退与手机伴侣（维护者指南）
│  ├─ android-dsh.md     # Android 单 APK 内嵌 dsh（内置 Node v24.24.0 + npm dsh sdk-minimal，rc.3 锁清单已落盘；模拟器专用 debug 入口已通过，正式入口 release APK 已通过模拟器 UI 验收，真实 API 模型与 ARM 真机待验收）
│  ├─ roadmap.md         # Wave 2–7 路线图
│  ├─ standards/         # 协作规范（工作区、Git、验证、配置与发布等）
│  └─ versions/          # 版本/功能分支需求文档与模板
├─ scripts/              # 六端构建入口、dsh 维护与 Android 探针脚本
├─ test/                 # 仓库级测试夹具（Agent Host 录制等）
├─ .gitignore
├─ .project-standards.yml # 项目元数据、保护分支与验证配置
├─ AGENTS.md             # 工程命令、文件归属与验收规则
├─ CLAUDE.md / CODEX.md / GEMINI.md / OPENCODE.md # 各 Agent 兼容入口
├─ CONTRIBUTING.md       # 贡献者上手、提交与评审要求
├─ THIRD_PARTY_NOTICES.md
├─ LICENSE               # MIT
└─ README.md
```

## 启动步骤

> Flutter 测试代码（`apps/reader/test`、`apps/reader/test_driver`）已于 2027-01-02 按用户要求删除，不再运行 `flutter test`；`flutter analyze` 保留为静态门禁。

```powershell
cd apps\reader
flutter pub get
flutter analyze
flutter run -d windows
```

> Android：在 `apps\reader` 下先运行 `flutter devices` 查看设备 ID，再运行 `flutter run -d <设备ID>`。构建 Android 内嵌 Node 运行器还需要 Python 3.10+（`LEGADO_PYTHON` 或 PATH 中 `python`）与 Android NDK（`ANDROID_NDK_HOME` / `ANDROID_NDK_ROOT` / `NDK_HOME`，或 SDK 的 `ndk/` 目录，优先 28.2.13676358），并首次联网下载 nodejs-mobile 归档（约 75 MB，之后复用缓存 `LEGADO_NODEJS_MOBILE_CACHE` 或默认 `%LOCALAPPDATA%\legado-cross\nodejs-mobile`）；详见 `AGENTS.md` 构建入口与 `docs/platform-matrix.md`。
>
> 本机 Flutter 位于 `%USERPROFILE%\sdk\flutter-3.50.1\bin\flutter.bat`（PowerShell 为 `$env:USERPROFILE\sdk\flutter-3.50.1\bin\flutter.bat`；默认使用 Flutter 3.50.1，PATH 已可用）。
>
> 当前为 Wave 7 功能集（书源引擎、阅读器、MCP/调试 WS、外置 dsh Agent 接入、内嵌 dsh Agent 宿主与三态模式）；平台构建/发布状态与证据见 `docs/platform-matrix.md`、`docs/roadmap.md` 与 `docs/evidence/`。内嵌模式首次使用说明见 `docs/agent-integration.md` §11，验收证据见 `docs/evidence/wave-7/acceptance-k.md`（本地模型 stub）与 `docs/evidence/wave-7/acceptance-real-model.md`（真实官方 DeepSeek 模型）；Windows x64 应用内独立更新/回退（已通过两版受管更新独立测试，见 `docs/evidence/wave-7/windows-update-smoke.md`）与 Android 单 APK 内嵌 dsh（rc.3 锁清单已落盘、`sdk-minimal`、凭据恢复、进程内会话切换；模拟器专用 debug 入口已通过，正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证），见 `docs/evidence/wave-7/android-single-app-smoke.md`）见 [dsh-updates.md](docs/dsh-updates.md)、[android-dsh.md](docs/android-dsh.md)、[android-js-dependencies.md](docs/evidence/wave-7/android-js-dependencies.md)。内嵌关闭后端口重绑的单独离线补验见 [embedded-shutdown.md](docs/evidence/wave-7/embedded-shutdown.md)（仅本次独立 AppRuntime 生命周期：两阶段实际 MCP/调试 WS 端口去重重绑、两代 dsh 退出；不能回填 7K/7M 旧结论，非 Windows GUI 关窗）。
>
> 可选验收 harness 均默认跳过，默认测试不联网、不调用模型，**不要在任何命令、文档或文件中写明文密钥**：stub 自动验收 `LEGADO_ACCEPTANCE=1`；真实模型验收（后续新版脚本）须显式 `LEGADO_REAL_ACCEPTANCE=1` 并由进程环境注入 `LEGADO_REAL_API_KEY`，缺失直接失败、不读取任何本机凭据文件；Windows 双版本验收 `LEGADO_RUNTIME_UPDATE_ACCEPTANCE=1`；旧伴侣互通（历史存档，非 Android 单 APK 路线，无需配对）`python3 scripts/dsh/mobile_interop_smoke.py --run-dart`（均见 `AGENTS.md` 工程命令及 `docs/dsh-updates.md` §7.1）。2026-12-23 的 7M 历史实测为旧版脚本行为（从 dsh 的 `~/.dsh/.credentials.yaml` 只读进测试进程内存），与后续运行方式不同。详见 `docs/agent-integration.md` §11.6。

## 当前完成范围与状态（Wave 1–5 完成，Wave 6 进行中，Wave 7 Windows 实现 + stub/真实模型验收完成，Android 单 APK 内嵌 dsh 模拟器专用 debug 入口已通过、正式入口 release APK 已通过模拟器 UI 验收，真实 API 模型与 ARM 真机待验收）

- Wave 1–4：项目骨架、跨平台可行性/兼容规范/交互设计、纯 Dart 书源引擎、阅读器、MCP Server（15 工具）、调试 WebSocket。
- Wave 5（外置 dsh Agent 闭环）：Agent 接入面板与草案生命周期、token 鉴权与 Host/Origin 门禁、`scripts/start-dsh-agent.ps1` 与 patch 模板、MCP 冒烟脚本、接入文档。
  - L1 离线集成：8/8 通过；全量测试 672 通过；`flutter analyze` 无问题（证据 `docs/evidence/wave-5/l1-offline.md`）。
  - L2 真实 dsh `0.3.0-rc.3`：headless 自动化闭环通过（构建草案→调试定位→修订验证→确认落库→搜索/目录/正文解析→重启持久化），证据 `docs/evidence/wave-5/l2-dsh-web.md`；桌面 GUI 人工点击路径并入 Wave 6 待办，三态订正版清单见 `docs/evidence/wave-6/windows.md` 第 4 节（沙箱脚本已部分覆盖，原版人工签字仍缺）。
- 已知限制：JS 规则为桩、`proxy`/`dnsIp` 不支持、Web API 1234 未实现、`/rssSourceDebug` 占位、MCP 无 SSE/Resources/notifications、本地服务仅回环监听。
- Wave 6 发布验收（进行中）：Android 在 WSL Android 16 无窗口模拟器上验证（旧版记录见 `docs/evidence/wave-6/android.md`：debug/release 构建、安装启动、UI 流程、MCP 15 工具握手与鉴权、调试 WS 101；现版三态面板与当前包见隔离验证 `docs/evidence/wave-6/android-current.md`：外接模式本地服务启停正常，当次内嵌 dsh 按设计提示不支持、仅提供 Windows x64；Android 既有实测为旧版阅读流程与独立探针，不代表后续 Android 单 APK 内嵌 dsh 已验收）；Windows 部分验证（构建与进程级启动；隔离沙箱脚本驱动的 GUI 流程、Flutter 渲染截图与正常关窗脚本验证已部分完成，但原版窗口人工签字与 OS 窗口截图仍缺，外接 dsh 启用步骤未验证，证据 `docs/evidence/wave-6/windows.md` 第 6 节）；iOS/macOS/Linux 待验证、HarmonyOS 条件可行（ohos 工程已随 main 入库；待 Flutter-OH/CLT 与真机验证）（`docs/evidence/wave-6/not-built-platforms.md`、`docs/platform-matrix.md`）；截图归档见 `docs/evidence/wave-6/screenshots/`。

- **Wave 7（内嵌 dsh Agent 宿主，Windows 实现 + 本地 stub 与真实模型自动验收）**：Agent 接入三态模式（`off` / `external` 外接 dsh / `embedded` 内嵌 dsh，`reader.agent.v2`）；内嵌宿主 `SdkAgentHost` 以 `--profile sdk --patch` 启动官方 runtime（`DSH_HOME` 隔离、遥测关闭）；runtime 首次进入时从官方 PyPI 下载发布基线 `deepseek-harness-runtime-bin 0.3.0rc2`（MIT）并校验 SHA-256/文件集合后安装；`agent_store/agent_host/` 保存配置、API Key、会话索引与事件、runtime；会话 UI（会话列表/对话/工具卡/审批卡/提问卡/模型配置对话框/停止并重启）与书架「AI 助手」入口（**均为旧自研界面，现已停用/无入口**）。**后续变更（2026-12-28）**：内嵌 dsh 改为在 App 内嵌 WebView 渲染 dsh 官方 Web UI——主导航新增第 4 个 tab「AI 助手」（书架 → 发现 → 书源 → AI 助手），`embedded` 模式下由 `AgentIntegrationController` 经统一 Web 宿主串行启停（单个 Web 进程，`dsh --profile web --patch <legado-mcp patch> --port 0 --no-open`，解析 stdout 的 `http://127.0.0.1:<port>/?token=…`），WebView 由 `webview_windows`（Windows / WebView2）、系统 WebView（Android，内置 Node 执行 `--profile web` + 兼容补丁）或 `webview_flutter`（iOS/macOS）加载，tab 只读控制器状态、不另起进程；生产不再创建 `SdkAgentHost`（旧 `--profile sdk` 自绘会话 UI 停用无入口）；依赖许可见 `THIRD_PARTY_NOTICES.md` 与 `docs/licensing.md` §7；实测证据仅 Linux 兼容树（Android Web 兼容树只在 Linux 环境启动验证，非真机），Android 真机与系统 WebView、真实模型、Windows 真机运行与 WebView2 实际渲染、正式签名均待验证。
  - 验收：7K 真实 runtime `0.3.0-rc.2` + 真实 App 内嵌接线 + 本地模型 stub（`scripts/dsh/stub-model-server.mjs`）自动验收 6 步主流程通过（冷安装→启动→MCP 草案/调试验证→App 确认落库后解析→重启持久化→关闭无残留/凭据不落 DSH_HOME），证据 `docs/evidence/wave-7/acceptance-k.md` 与 `docs/evidence/wave-7/logs/k/acceptance-report.json`。**端口证据校订**：7K 原步骤 6 的“调试 WS 端口释放”断言无效（`close()` 后才读取 `debugWsPort`，`null` 被当作 `true`），不能据此称“WS 释放已证”；仅 MCP 与 stub 端口重绑为真实探测。单独的离线补验见 [embedded-shutdown.md](docs/evidence/wave-7/embedded-shutdown.md)（不改变 7K 历史记录，也不回填 7M 结论；非 Windows GUI 关窗）。
  - 真实模型验收（7M，2026-12-23）：Windows x64 真运行时 `0.3.0-rc.2` + 官方 DeepSeek（provider `deepseek-official` / model `deepseek-v4-flash`）经真实 App 内嵌链路（**当次历史实测事实**：旧版脚本从 dsh 的 `~/.dsh/.credentials.yaml` 只读进测试进程内存 + dsh 子进程 env，不落 App 凭据文件/配置/日志；该凭据历史标签为 dsh 的该文件，未证明来自 CC Switch；后续新版脚本的运行方式见 §11.6 与上方说明）单次验收 6 步全过——两个会话的运行事件核实了实际模型（`context.resolved`：`deepseek-official` / `deepseek-v4-flash` / `contextWindow=1000000`，与配置输入一致）；对本地回环四页测试站 1 次 prompt 产出书源提示 → 草案 `verified` → 在 App 本地控制器确认 `applied` → `SourceParser` 搜索 2 本 / 目录 2 章 / 正文 190 字；重启宿主后 `openSession` 得 `contextState=active`、App 本地加载 16 条历史并在原会话完成 turn 2（旧 harness 未强制断言恢复成功，turn2 文本长度混入历史回合，见 Errata E4/E5）；关闭后 dsh 进程 0 残留、初始 MCP 端口 56358 经旧 harness 回环 bind 探测有效、Key 扫描（隔离根目录+证据目录）0 命中（原记录中重启后 MCP 端口记录 0 与调试 WS 端口释放检查无效，不作为实测结论）。证据 `docs/evidence/wave-7/acceptance-real-model.md`、`docs/evidence/wave-7/logs/real/`；模型可选项（推理强度 / Max Tokens）默认与显式取值见 `docs/evidence/wave-7/sdk-model-options.md`。独立的离线端口重绑补验见 [embedded-shutdown.md](docs/evidence/wave-7/embedded-shutdown.md)（仅独立 AppRuntime 正常关闭生命周期，未重跑真实模型、不能回填 7M 的调试 WS 端口释放结论，非 Windows GUI 关窗）。
  - 局限（区分 stub 与真实验收）：**仅针对 7K stub 验收**——模型为本地脚本 stub，不是真实 LLM，不代表模型质量与真实多轮；审批/提问 UI 逐步点击未自动化。**真实验收**——只验证 App 内嵌接线与控制器链路，非 GUI 人工点击；仅 1 次运行、1 次 prompt、单样本，多样本稳定性、真实网站与输出质量未系统验证；仅 Windows x64，下载依赖网络；iOS/macOS/Linux/HarmonyOS 内嵌未构建/未验证；Android 内置 PRoot 因合规阻塞（PRoot GPL-2.0 等）未采纳（`docs/evidence/wave-7/android-probe/report.md`）；Android 单 APK 内嵌 dsh 不在该历史验收范围内（见下条；模拟器专用 debug 入口已通过，正式入口 release APK 已通过模拟器 UI 验收，真实 API 模型与 ARM 真机待验收）；`--profile sdk` 无取消单个回合（停止=重启并丢上下文）与协议级版本协商。

- **运行时更新与手机路径（Wave 7 验收后的新工作，独立于上述历史验收）**：Windows x64 受管运行时支持应用内独立更新、激活与回退，保留旧版与数据；`LEGADO_DSH_PATH` 或 PATH 等未托管路径不更新、不回退。**已通过两版受管更新独立测试**：`docs/evidence/wave-7/windows-update-smoke.md` 以真实官方 `0.2.2rc2`→`0.3.0rc2` wheel 在夹具旧基线上覆盖 check/stage/损坏保护/activate/回退与两版真实运行，仓库基线仍为 `0.3.0rc2`，不代表 App 已发布更新。**Android 单 APK 内嵌 dsh（生产代码已走随包 Node + 官方 npm；模拟器专用 debug 入口已通过，正式入口 release APK 已通过模拟器 UI 验收，真实 API 模型与 ARM 真机待验收）**：APK 通过 Gradle 任务 `buildEmbeddedNode` 调用 `scripts/dsh/android_node/build_android_node.py` 内置 digidem/nodejs-mobile `v24.24.0-0`（Node v24.24.0；`libnode.so` + PIE 入口 `liblegado_node.so`），`@deepseek-ai/dsh` 不随 APK 分发；首次启用时 App 从官方 npm 获取纯 JS `dsh`（`sdk-minimal` profile）与锁定依赖（SHA-512 SRI 与目录树校验），在应用数据目录落位，支持独立检查更新与回退（旧版保留、回退一次）。rc.3 锁清单 `apps/reader/assets/dsh/android-dsh-lock.json` 已落盘（当前权威清单与依赖表见 `docs/evidence/wave-7/android-js-dependencies.md`，含 `sdk-minimal`、`undici`，`node-addon-*` 不安装）；阶段 4（最终锁）已在 Windows 临时副本通过 Android 安装/更新代码验证（非手机设备结果，见 `docs/evidence/wave-7/android-npm-install-smoke.md` 阶段 4；早期阶段 3 作为历史保留）。用户只需安装阅读一个 APK，不另装 Termux/Ubuntu/伴侣、无需配对；模型与 API Key 在应用内配置（可恢复默认 `DEEPSEEK_API_KEY` 凭据，不迁移/不删旧 Key）；进程内可切换会话继续上下文，重启/停止并重启/切换运行时后上下文不可恢复，本地聊天记录可看但需新建会话；SDK 仅接阅读 MCP。**Android 16 x86_64 模拟器（emulator-5556）已用专用 debug 入口通过真实 AppRuntime、内置 Node、官方 npm 干净安装、真实 MCP `list_sources`（本地模拟模型）、rc.3→rc.4→回退 rc.3 与退出释放 PID/端口（`docs/evidence/wave-7/android-single-app-smoke.md`）；正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、仅本地验收、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证）**，不构成官方 Android 支持，iOS 不承诺；以往真实 Android 模拟器证据（旧版阅读/三态面板 `docs/evidence/wave-6/android.md`、`android-current.md` 与独立 Node 探针 `docs/evidence/wave-7/android-node-smoke.md`，非产品 APK）和旧伴侣实验（`docs/evidence/wave-7/legacy-mobile-bridge.md`、`mobile-runtime-update-smoke.md`，WSL2 Linux x64）不等同本路线验收，原 Termux + 伴侣与 PRoot 探针不作验收依据（`android-probe/report.md`）。官方上游仅提供 Linux/Windows/macOS 等平台包；Windows 当前发布基线仍为 `0.3.0rc2` / `0.3.0-rc.2`，不代表用户机已完成升级。生产 PyPI 查询实测 6 组：win-x64、linux-x64、linux-arm64 最新均为 `0.3.0-rc.2`；实时请求曾中断，可重试。详见 [dsh-updates.md](docs/dsh-updates.md)、[android-dsh.md](docs/android-dsh.md)。

## 后续路线（摘要，详见 `docs/roadmap.md`）

- **Wave 2**：跨平台可行性 ‖ 兼容规范 ‖ 交互设计
- **Wave 3**：书源引擎与书籍解析
- **Wave 4**：阅读器 ‖ MCP Server ‖ 调试 WebSocket
- **Wave 5**：外置 dsh Agent 闭环（已完成；L1 已验证，L2 headless 自动化已验证，Windows GUI 人工签字并入 Wave 6 待办）
- **Wave 6**：六端发布验收（进行中：Android 模拟器已验证（现版三态面板见 `android-current.md`）、Windows 部分验证（沙箱脚本 GUI 与渲染截图部分完成，人工签字仍缺）、iOS/macOS/Linux 待验证、HarmonyOS 条件可行（ohos 工程已随 main 入库；待 Flutter-OH/CLT 与真机验证）；证据见 `docs/evidence/wave-6/`）
- **Wave 7**：内嵌 dsh Agent 宿主（Windows 实现 + 本地 stub 与真实模型自动验收已完成；Android 内置 PRoot 路线未采纳；Android 单 APK 内嵌 dsh 生产代码已走随包 Node v24.24.0 + npm `sdk-minimal`，rc.3 锁清单已落盘，模拟器专用 debug 入口已通过，正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证）；其他平台内嵌未验证）

## 发布前待办

- 将 org 占位 `dev.example` 替换为实际组织标识（影响 Android applicationId、iOS/macOS bundle id 等）。
- 图标已完成（「页窗」图标与「映想」显示名，见 [docs/versions/app-icon/README.md](docs/versions/app-icon/README.md) 与 [docs/design/app-icon/README.md](docs/design/app-icon/README.md)）；签名材料（不入库）与发布配置仍待补全。macOS 正式发行还需 Developer ID 签名与公证凭据（CI secrets/vars 名单见 [AGENTS.md](AGENTS.md) §试用版发布）；`ci.yml` 只产出未签名包（artifact 名带 `-unsigned`），签名/公证由 `release-auto` 的 `notarize-macos` 完成；凭据缺失时该 job 告警并跳过公证，产物保持 `unsigned`、仅用于测试，不得作为正式发行。

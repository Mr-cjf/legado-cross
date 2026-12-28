# Windows x64 安装与卸载（试用预发布）

本文面向使用 Windows x64 试用预发布压缩包 `legado-cross-windows-x64.zip` 的用户，说明安装、首次运行、内嵌 dsh 的联网与更新边界，以及哪些数据不会被删除。公开下载入口见 [README](../README.md) 顶部的「下载试用版」。Agent 接入协议见 [agent-integration.md](agent-integration.md)，内嵌运行时更新机制见 [dsh-updates.md](dsh-updates.md)，第三方许可见 [licensing.md](licensing.md)。

> 适用范围为公开试用预发布 `preview-f6e9a5c` 的 `legado-cross-windows-x64.zip`（Windows x64，未签名，代码基线 `f6e9a5c`）。下载入口见 [README](../README.md) 顶部，校验文件为 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/preview-f6e9a5c/SHA256SUMS.txt)，预发布页面见 [preview-f6e9a5c](https://github.com/Mr-cjf/legado-cross/releases/tag/preview-f6e9a5c)。开发者本机构建产物路径为 `build/legado-cross-windows-x64.zip`，与公开下载区分开。历史构建与校验记录见 [evidence/wave-7/windows-build.md](evidence/wave-7/windows-build.md)。旧版 `preview-9bfabb4` 的 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/preview-9bfabb4/SHA256SUMS.txt) 与 [预发布页面](https://github.com/Mr-cjf/legado-cross/releases/tag/preview-9bfabb4) 仅作历史记录保留。其它平台不在本文范围。
>
> **试用预发布与未签名提醒** 本压缩包为公开试用预发布版本，程序未签名，Windows 可能提示未知发布者。本版尚未完成 Windows 净环境验收。首次使用内嵌 dsh 需要联网，模型 API Key 会明文保存在本机，请只在可信设备上配置。

## 1. 发行包内容

zip 顶层目录为 `legado-cross-windows-x64/`，完整解压后包含：

- `legado_cross.exe`（主程序）、`flutter_windows.dll`、`dartjni.dll`、`native_assets.json`；
- `data/app.so`、`data/icudtl.dat`、`data/flutter_assets/`（含第三方许可汇总 `NOTICES.Z`、字体、着色器、`assets/dsh/runtime-manifest.json`、`assets/dsh/android-dsh-lock.json` 等）；
- `LICENSE`、`THIRD_PARTY_NOTICES.md`（与仓库根目录文件逐字节一致）。

发行包**不包含** dsh 运行时二进制：内嵌 dsh 的运行时由应用按内置清单 `assets/dsh/runtime-manifest.json` 在需要时从官方 PyPI 下载并校验，不随安装包分发。

## 2. 前置：外置 VC++ 2015–2022 x64 Redistributable

`legado_cross.exe` 与 `dartjni.dll` 依赖 Microsoft Visual C++ 运行库（导入 `VCRUNTIME140.dll`、`VCRUNTIME140_1.dll`、`MSVCP140.dll`），发行包内**不携带**这些 DLL，需要目标系统已安装 VC++ 2015–2022 x64 Redistributable。

请从微软官方文档页面下载并安装 x64 版本（本应用不提供第三方镜像或捆绑安装器）：

- [Latest supported Visual C++ Redistributable downloads](https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist?view=msvc-170)

## 3. 完整解压后运行

1. 将 zip 内的**全部文件**完整解压到同一个目录（保持 `legado-cross-windows-x64/` 目录结构与 `data/` 子目录原样）；不要只复制 `legado_cross.exe`，也不要在压缩包预览窗口中直接双击运行。
2. 运行解压目录中的 `legado_cross.exe`（例如 `legado-cross-windows-x64\legado_cross.exe`）。
3. 程序数据不会写入解压目录（见 §6），升级时替换解压目录即可，但请先按 §6 确认数据位置。

## 4. 首次运行与联网

- 「Agent 接入」默认是「关闭」模式（`关闭 / 外接 dsh / 内嵌 dsh` 三选一），此时不启动本地服务，也不会下载 dsh 运行时。
- **只有选择「内嵌 dsh」才需要下载 dsh 运行时**：当本机没有可用运行时（未设置 `LEGADO_DSH_PATH`、没有已校验的已下载运行时、`PATH` 中也没有 `dsh`）时，首次启用会联网从官方 PyPI（`https://pypi.org` 与 `https://files.pythonhosted.org`）下载 `deepseek-harness-runtime-bin` 的 Windows x64 wheel（基线 `0.3.0rc2` / `0.3.0-rc.2`，约 91 MB），校验 SHA-256 后安装到应用支持目录；下载期间界面显示「正在下载内嵌 Agent 运行时」。安装一次后可复用，不需要每次启动重新下载。
- 选择「关闭」或「外接 dsh」时**不会**下载 dsh 运行时；「外接 dsh」使用的是你自行安装并启动的 dsh。
- 内嵌 dsh 对话需要联网调用模型（**2026-12-27 注：内嵌 dsh 现改为 WebView 渲染 dsh 官方 Web UI，入口变为主导航第 4 个 tab「AI 助手」；下文「去配置」与自研「模型配置」对话框属于已停用/无入口的旧自绘会话 UI；`embedded` 模式下 SDK 宿主 `SdkAgentHost`（`--profile sdk`）仍会随内嵌启动流程启动（旧行为保留），与「AI 助手」tab 启动的 Web 宿主 `DshWebHost` 并存（双宿主现状，已知，待后续收敛）；Windows 真机与 WebView2 实际渲染待验证**）。未配置模型 API Key 时界面提示「尚未配置模型 API Key，可在「模型配置」中填写后直接对话。」，点击「去配置」（或「AI 助手」页的「模型配置」）填写；保存新模型后会关闭配置窗口，需要重新打开「模型配置」，选中该模型并点「设为当前」才会切换到它。Base URL 只能填写服务根地址（如 `https://…`），不支持带 `/v1` 的路径，也不承诺兼容任意模型接口，请按你实际使用的服务填写。API Key 仅保存在本机应用支持目录（明文，见 [agent-integration.md](agent-integration.md) §11），请只在可信设备上配置。

操作入口：书架页「Agent 接入」→「接入模式」选择「关闭 / 外接 dsh / 内嵌 dsh」。面板说明原文：

> 外接 dsh 使用你自行启动的 dsh；内嵌 dsh 由应用自动安装运行时并在本机对话。启用后仅在本机回环地址监听 MCP 与调试 WS，并校验访问令牌。

## 5. 内嵌 dsh 托管更新与其它来源的边界

- **来源唯一**：Windows x64 内嵌运行时只来自官方 PyPI `deepseek-harness-runtime-bin`；本项目不镜像、不重打包、不捆绑该运行时二进制。应用按清单核对 SHA-256 与文件大小，校验用于完整性核对，不等同于独立签名。
- **更新策略**（内嵌 dsh 的「更新策略」区）：
  - 「每日检查，仅提示」（默认）：每天检查一次新版本，有更新时只在面板提示，不自动下载；
  - 「手动检查」：不自动检查，只有点击「检查更新」时才查询新版本；
  - 「自动下载并更新」：发现新版本后自动下载并在空闲时切换（每次可能下载约 100 MB）。
  - 界面说明：「更新会在内嵌 dsh 空闲时切换运行时；正在回复时请先等回复结束，以免被打断。」「仅影响内嵌 dsh 的运行时更新。」
- **回退**：「回退到上一版本」（确认框「回退 DSH 运行时？」）只切回上一个已安装的运行时版本或打包基线，回退一次后不再保留更早的回退目标。
- **其它来源不受托管**：通过 `LEGADO_DSH_PATH` 指定的自定义运行时、`PATH` 中的 `dsh` 以及未通过校验的运行时，不参与应用内更新与回退；此时面板提示「当前使用的是用户自定义或未验证的运行时，已停用网络更新」，也不会联网检查更新。`LEGADO_DSH_PATH` 指向无效路径时直接报错，不回退到其它来源。
- 应用内许可页原文：「Windows 内嵌 dsh 运行时（deepseek-harness-runtime-bin）由官方 PyPI 发布，按清单校验后由应用独立更新 / 回退；应用不重新分发该运行时二进制。」

## 6. 数据位置与运行/卸载不会删除的数据

程序数据写在 Windows 应用支持目录 `%APPDATA%\dev.example\legado_cross`（由 `path_provider` 的应用支持目录确定，公司名/产品名取自 `windows/runner/Runner.rc`），**位于解压目录之外**：

- `reader_store\`：阅读侧本地存储，包括书架（`reader.shelf.v1`）、阅读进度（`reader.progress.v1`）、阅读设置（`reader.settings.v1`）等；
- `agent_store\`：书源 `sources.v1.json`、Cookie `cookies.v1.json`、书源草案 `drafts.v1.json`、访问令牌 `tokens.v1.json`；`agent_host\` 下的模型配置与凭证、会话记录、`dsh_home\`（内嵌 dsh 的 `DSH_HOME`，不读写用户目录下的 `~/.dsh`）、已安装运行时 `runtimes\win-x64\<版本>\`、下载缓存、`workspace\`、`resource_cache\` 等。

以下行为**不会删除**上述数据：

- 正常运行、退出应用；
- 内嵌 dsh 运行时更新或回退（只切换运行时版本，不删除已安装版本目录，不改动阅读数据、聊天记录与运行时数据）；
- 「卸载」：zip 发行包不附带卸载程序，删除解压目录只移除程序本体，不会删除 `%APPDATA%\dev.example\legado_cross` 下的数据。

如需彻底清除本机数据，请先退出应用，再自行删除 `%APPDATA%\dev.example\legado_cross` 目录（删除后不可恢复，请先自行备份）。

# background-app-update：后台更新、自动检查与失败自动重试

| 字段 | 内容 |
| --- | --- |
| 需求标识 | background-app-update |
| 需求名称 | 后台更新、自动检查与失败自动重试 |
| 绑定功能分支 | feature/background-app-update |
| 目标合并分支 | main |
| 需求状态 | 待验收 |
| 创建日期 | 2027-01-01 |
| 更新日期 | 2027-01-01 |

## 背景与目标

现有应用自更新（见 [app-self-update](../app-self-update/README.md)）只在书架「检查应用更新」由用户手动触发：必须先点按钮才知道有没有新版本；下载与安装过程必须停留在更新对话框中，关闭对话框或继续阅读会看不到进度；网络抖动、校验失败、安装调用失败等一次性失败只能由用户重新点一次；除 Android 外没有其他平台的更新闭环。下载按钮也只有静态文案，进度可见性弱。

本分支（`feature/background-app-update`）完成后：下载在应用内后台进行，关闭更新对话框或继续阅读不取消下载，书架入口显示进度且可重开面板安装；应用在启动后、回前台与每 24 小时到期时自动检查新版本，但发现新版本只提示，不自动下载、不静默安装；所有失败路径自动重试 3 次并显示次数与倒计时；下载支持 HTTP Range 断点续传，应用重启后自动继续未完成下载（保留 `.part` 分片、不重置重试预算）并恢复未完成重试与待确认操作；Android 之外的平台补上各自的更新链路（Windows/macOS/Linux 应用内下载、校验后由生成的替换脚本在退出后完成替换并重启，iOS 仅检查并打开官方发布页），发行与 CI 同步扩展；更新对话框的下载按钮升级为进度填充按钮。

## 交付范围

**本分支包含：**

- 需求文档（本文件）、版本索引登记与 [app-self-update](../app-self-update/README.md) 变更标注。
- 应用内后台下载：关闭更新对话框或继续阅读不取消下载；书架入口显示下载进度；可重开更新面板继续查看进度并完成安装。
- 自动检查：应用启动后、回到前台、每 24 小时到期执行检查；发现新版本只提示，不自动下载、不静默安装；同一版本仅主动提示一次。
- 失败自动重试：版本读取、检查、网络、协议、存储、校验、下载、安装调用、设置、外链等所有失败路径自动重试 3 次，退避 2s / 5s / 10s，显示第 n/3 次与倒计时，可取消，耗尽后转为手动重试；重试次数与下次时间持久化，应用重启后按剩余预算补算，不重置预算。
- 断点续传与恢复：HTTP Range 续传（206 校验起点与总长、200 截断重下、416 仅在完整校验通过时完成）；应用重启后保留 `.part` 分片并自动继续未完成下载（不重置重试预算；预算耗尽则转为失败等待手动重试），同时恢复未完成重试与待确认操作；状态持久化在 `<support>/app_updates/state.json`。
- 全平台更新链路：Android 复用系统安装器（原生复验包名/签名/版本/摘要，用户显式授权后）；Windows / macOS / Linux 应用内下载并校验后，由应用生成的替换脚本（Windows 为 `apply_update.ps1`，macOS/Linux 为 `apply_update.sh`）在应用退出后完成备份、替换、失败回滚与重启，结果经 `apply_result.json` 回传；macOS 直发 Release（关闭沙盒、Developer ID 签名并公证），替换前对新 `.app` 执行 `codesign --verify --deep --strict`（校验失败则替换终止并记录失败；系统无 `codesign` 时跳过校验并记录告警）；Linux 以 `tar.gz` 打包、替换可写安装目录；iOS 仅检查版本并打开官方发布页。
- 发行与 CI：发行资产新增 `legado-cross-macos-universal.zip`、`legado-cross-linux-x64.tar.gz`；CI 扩展为 `main` 变更或手动触发时构建四端 release 并执行签名与公证，PR 保持无密钥构建。
- 进度填充下载按钮（Progress Button）：仅用于更新对话框的下载按钮，行为与可用性要求见「功能与行为」。

**明确排除：**

- 不做静默安装或静默更新；发现新版本不自动下载、不自动安装（仅提示，下载与安装由用户确认触发）。
- iOS 不做应用内自安装，只检查版本并打开官方发布页。
- 不修改 `docs/design/modu-ui-handoff/**`。
- 不重构与更新无关的书源、阅读、MCP 与 dsh 运行时更新（`docs/dsh-updates.md`）链路；dsh 运行时更新与 App 自更新保持相互独立。
- 阶段 0 只交付需求文档与索引、关联文档标注（已完成）；实现、本地验证与实测证据见「阶段成果」。

## 功能与行为

- **后台下载**：用户确认下载后，下载任务在应用内后台执行；关闭更新对话框或继续阅读不会取消下载；书架「检查应用更新」入口显示下载进度；重开更新对话框可看到当前进度并继续完成安装。
- **自动检查**：应用启动后、回到前台、以及距上次检查超过 24 小时到期时执行检查。发现新版本只提示，不自动下载、不静默安装；同一版本只主动提示一次，之后由用户手动检查或打开面板再次查看。
- **失败自动重试**：版本读取、检查、网络、协议、存储、校验、下载、安装调用、设置、外链打开等失败统一走重试策略：自动重试 3 次，退避间隔 2s / 5s / 10s；界面显示当前为「第 n/3 次」与倒计时；等待与重试期间用户可取消；3 次耗尽后停止自动重试，改为手动重试。重试次数与下次重试时间持久化，应用重启后按已用次数与剩余时间补算，不重置重试预算。
- **断点续传**：下载请求使用 HTTP Range 续传；服务器返回 206 时校验起始偏移与文件总长度一致后才续写；返回 200 时截断后重新下载；返回 416 时只有在本地已下载数据通过完整校验的前提下才判定完成，否则重新下载。
- **重启恢复**：应用重启后恢复未完成的下载、未完成的自动重试与待确认操作（如待安装、待替换）；已下载的 `.part` 分片保留，未完成下载在重试预算内自动继续（不重置重试次数），预算已耗尽时转为失败等待手动重试，未获用户下载授权时回到可用状态等待用户确认；状态持久化在 `<support>/app_updates/state.json`（`<support>` 为平台支持目录，实际路径按现有数据目录约定确定）。
- **Android 更新链**：复用系统安装器完成安装；调起安装前由原生层复验包名、签名、版本与摘要（长度与 SHA-256），并在用户显式授权后才调起系统安装确认，不绕过系统安装界面。
- **Windows 更新链**：应用内下载 `legado-cross-windows-x64.zip` 并校验后，解压到暂存目录并校验目录布局，生成替换脚本 `apply_update.ps1`；应用退出后脚本等待当前进程退出（最多 60s，每 250ms 轮询），备份旧文件、替换为新版本并重启应用；替换失败自动回滚，结果写入 `apply_result.json`。
- **macOS 更新链**：发布包关闭沙盒；使用 Developer ID 签名并完成公证；应用内下载 `legado-cross-macos-universal.zip` 并校验后生成 `apply_update.sh`，替换前对新 `.app` 执行 `codesign --verify --deep --strict`（校验失败则替换终止并记录失败；系统无 `codesign` 时跳过校验并记录告警），备份旧 `.app` 后替换，失败回滚并重启应用。
- **Linux 更新链**：以 `tar.gz` 打包发行；应用内下载 `legado-cross-linux-x64.tar.gz` 并校验后生成 `apply_update.sh`，备份安装目录旧内容后替换为新版本，失败回滚并重启应用；仅能替换可写安装目录，写入失败时写入失败结果并由界面提示更新失败。
- **iOS**：仅检查版本并打开官方发布页，不提供应用内安装。
- **进度填充下载按钮（Progress Button）**：仅应用于更新对话框的下载按钮。宽度固定且随容器响应式变化，不因文案变化抖动；沿用原生 `FilledButton` 语义；背景按进度填充（`TweenAnimationBuilder`，180ms）；按钮中央显示百分比；校验阶段显示「校验中」；下载完成后显示同宽度的「✓ 下载完成」。可用性要求：可用键盘 Tab 聚焦、Enter/Space 触发；有清晰高对比的焦点样式；`Semantics` 暴露进度值；任务进行中防止重复提交；`MediaQuery.disableAnimationsOf(context)` 为真时进度立即更新、不播放动画，但仍显示对应状态。

## 实现范围与设计说明

实现代码位于 `apps/reader/lib/services/app_update/` 与 `apps/reader/lib/features/reader/presentation/`：

- **更新管理器** `app_update_manager.dart`：`AppUpdateManager`（`ChangeNotifier`，纯逻辑层）统一管理检查、下载、校验、安装、重试与持久化恢复；阶段枚举 `AppUpdateManagerPhase` 覆盖 `idle / checking / upToDate / available / downloading / verifying / readyToInstall / installing / permissionRequired / installerOpened / restarting / retryWaiting / failed / cancelled / openingReleasePage / releasePageOpened`；单任务互斥，安装必须由用户触发，不自动下载、不静默安装；重启后对持久化的未完成下载在重试预算内自动续传（不重置重试次数），预算耗尽则进入 `failed` 等待手动重试。
- **状态持久化** `app_update_store.dart`：`AppUpdateStore` 以 `AtomicJsonStore` 读写 `<support>/app_updates/state.json`，记录平台、版本、build、tag、资产名、长度、SHA-256、ETag、已收字节、阶段、操作、用户下载授权、重试次数、`nextRetryAt`、`lastCheckedAt`、`lastPromptedTag` 与错误码；状态切换立即写、进度节流写（500ms）；启动时校验主备与文件长度/当前版本；未知 schema 不覆盖；取消写终态并清理旧备份。
- **自动检查调度** `app_update_scheduler.dart`：首帧后（初始延迟 3s）、回到前台与定时到期（默认 24 小时，UTC 节流）触发检查，手动检查绕过节流；恢复中的任务优先；同一版本只主动提示一次，保留入口提示，不自动发起新下载。
- **下载与断点续传**：`app_update_transport.dart` 扩展 HTTP Range/If-Range/Content-Range/ETag 与取消接口；下载器按资产身份使用 `.part` 分片，处理 206/200/416，元数据 15s、单次下载 10min 超时，断网保留分片，显式取消中止请求并删除分片；长度与 SHA-256 通过后原子改名，安装前再次复验；重启后保留 `.part` 分片并自动继续未完成下载（不重置重试预算，预算耗尽转失败等待手动重试；未获用户下载授权时回到可用状态等待用户确认）。
- **失败自动重试** `app_update_retry.dart`：首次失败后最多自动重试 3 次，等待 2s / 5s / 10s，界面显示第 n/3 次与倒计时；重试次数与截止时间持久化，重启后按剩余预算补算，不重置预算；取消立即撤销计时器；`permissionRequired`、`installerOpened`、`releasePageOpened` 为独立状态，不计失败。
- **平台链路**：
  - Android：复用 `AppUpdateChannel`（`legado/app_update`），下载校验后由原生层复验包名、签名与版本，用户授权后调起系统安装器；
  - Windows / macOS / Linux：`app_update_desktop.dart` 负责解压已下载归档到 `<support>/app_updates/staging` 并校验目录布局（含路径穿越防护），再生成替换脚本（Windows 为 `apply_update.ps1`，macOS/Linux 为 `apply_update.sh`）；脚本等待应用退出（最多 60s、每 250ms 轮询）、备份到 `backup/`、替换、失败回滚、重启应用，结果写入 `apply_result.json`；macOS 替换前对新 `.app` 执行 `codesign --verify --deep --strict`（校验失败则替换终止并写入失败结果；系统无 `codesign` 时跳过校验并向 stderr 输出告警后继续）；
  - iOS：`AppDelegate.swift` 注册 `currentVersion` 与 `openReleasePage`，仅打开官方发布页，不要求 IPA 资产。
- **发行与 CI 改造**：`app_update_models.dart` / `app_update_transport.dart` 扩展五端平台、资产映射与 URL 白名单（`legado-cross-android.apk`、`legado-cross-windows-x64.zip`、`legado-cross-macos-universal.zip`、`legado-cross-linux-x64.tar.gz`、`SHA256SUMS.txt`）；新增 `scripts/package_macos.py`、`scripts/package_linux.py`、`scripts/merge_checksums.py`；`ci.yml` 与 `scripts/ci_changed_targets.py` 扩展四端 release 构建、macOS 签名/公证与结果汇总，PR 保持无密钥构建；macOS 凭据缺失时产物标记 `unsigned`，不得正式发行。
- **进度填充按钮**：`app_update_progress_button.dart` 新增 `AppUpdateProgressButton`（阶段 `ready / downloading / verifying / completed`），固定响应式宽度、原生 `FilledButton` 语义与键盘操作、背景按进度填充（`TweenAnimationBuilder`，180ms）、「校验中」与「下载完成」状态；`MediaQuery.disableAnimationsOf(context)` 为真时立即更新、不播放动画但仍显示对应状态。

## 平台矩阵（应用更新）

| 端 | 能力 | 验证状态 |
| --- | --- | --- |
| Android | 应用内下载 APK，校验后调起系统安装器（原生复验包名、签名、版本与摘要） | ⚠️ 部分验证（debug APK 构建成功、单测通过；真机安装器未验证） |
| Windows | 应用内下载 ZIP，退出后由 `apply_update.ps1` 替换并重启，失败回滚 | ⚠️ 部分验证（release 构建成功、单测通过、启动存活并检查到新版本；真实下载/替换/重启未验证） |
| macOS | 新增发行包（关闭沙盒、Developer ID 签名并公证），应用内下载后由 `apply_update.sh` 替换 `.app`（替换前 `codesign --verify --deep --strict`），失败回滚 | ⬜ 待验证（本机无 macOS 工具链，签名/公证/实机未验证） |
| Linux | 新增 `tar.gz` 发行包，应用内下载后由 `apply_update.sh` 替换可写安装目录 | ⬜ 待验证（本机无 Linux 工具链，实机未验证） |
| iOS | 仅检查版本并打开官方发布页 | ⬜ 待验证（本机无 Xcode/设备） |

本地验证证据见 [analyze-test.md](../../evidence/background-app-update/analyze-test.md)、[android-build.md](../../evidence/background-app-update/android-build.md)、[windows-release-build.md](../../evidence/background-app-update/windows-release-build.md) 与截图 [windows-release.png](../../evidence/background-app-update/windows-release.png)。发布证据见 [release.md](../../evidence/background-app-update/release.md)。

## 阶段成果

- **阶段 0（需求文档基线，已完成）**：建立本需求文档；在 [版本索引](../README.md) 登记一行；在 [app-self-update](../app-self-update/README.md) 追加变更记录并标注被本需求变更的条款。
- **阶段 1（实现，已完成）**：按「实现范围与设计说明」落地更新管理器、状态存储、自动检查调度、失败重试、下载与断点续传（含重启自动续传）、桌面替换脚本、五端平台适配、进度填充按钮、四端发行与 CI 改造。
- **阶段 2（验收，进行中）**：本地 `flutter analyze` 无问题、目标测试集 `test/services/app_update` + `test/features/reader` 全通过（+1297 ~2），Android debug APK 构建与 Windows release 构建/启动验证通过，证据见 [analyze-test.md](../../evidence/background-app-update/analyze-test.md)、[android-build.md](../../evidence/background-app-update/android-build.md)、[windows-release-build.md](../../evidence/background-app-update/windows-release-build.md)；各端真机实测与 GitHub Actions 实跑待补，验收项中未验证部分保留未勾选。
- **阶段 3（发布，已完成）**：已发布试用版 1.0.16+17，当前预发布 `preview-d0b1b26`（Release id `505825344`，prerelease；3 资产：`legado-cross-android.apk`、`legado-cross-windows-x64.zip`、`SHA256SUMS.txt`；PR #28 合并 `d0b1b26`；main CI run `53034589886` success）。前序发布 `preview-3356371`（Release id `505821074`，5 资产含 `legado-cross-macos-universal.zip` / `legado-cross-linux-x64.tar.gz`，PR #27 合并 `3356371`，main CI run `53034363454` success）与 `preview-b306b7d`（Release id `505814072`，4 资产，macOS unsigned 未上传，PR #26 合并 `b306b7d`，main CI run `53031899616` success，12 success / 2 skipped，关联提交 `451261f` / `cdf1c51` / `678a5dc` / `6cec3bf`；发布证据见 [release.md](../../evidence/background-app-update/release.md)）。验收项未勾选部分保持未勾选，真机验收待补。

## 验收标准

- [x] 下载在应用内后台进行：关闭更新对话框或继续阅读不取消下载；书架入口显示下载进度；可重开更新面板查看进度并完成安装。（组件/单元测试覆盖：`app_update_dialog_test`、`app_update_entry_test`、`app_update_manager_test`）
- [x] 自动检查在应用启动后、回到前台、每 24 小时到期时触发；发现新版本仅提示，不自动下载、不静默安装；同一版本只主动提示一次。（`app_update_scheduler_test`、`app_update_manager_test`）
- [x] 版本读取、检查、网络、协议、存储、校验、下载、安装调用、设置、外链等失败均自动重试 3 次，退避间隔为 2s / 5s / 10s；界面显示第 n/3 次与倒计时；重试期间可取消；耗尽后改为手动重试。（`app_update_retry_test`、`app_update_manager_test`、`app_update_dialog_test`）
- [x] 重试次数与下次重试时间持久化；应用重启后按剩余预算补算倒计时，不重置重试次数。（`app_update_retry_test`、`app_update_manager_test`）
- [x] HTTP Range 断点续传行为正确：206 校验起点与总长；200 截断后重下；416 仅在完整校验通过时判定完成。（`download_install_test`、`app_update_transport_test`）
- [x] 应用重启后恢复未完成的下载（保留 `.part` 分片并自动继续，不重置重试预算，预算耗尽转失败）、未完成的重试与待确认操作；状态持久化在 `<support>/app_updates/state.json`。（`app_update_manager_test`）
- [ ] Android 复用系统安装器：原生层复验包名、签名、版本与摘要，用户显式授权后才调起系统安装确认。（Flutter 侧安装参数与校验流程单测通过，原生 `AppUpdateChannel.verify` 已实现、debug APK 构建成功；**真机安装器未验证**）
- [ ] Windows 应用内下载并校验后生成 `apply_update.ps1`，退出后由脚本备份、替换、失败回滚并重启应用，结果写入 `apply_result.json`。（脚本生成与 `apply_result.json` 处理单测通过；**本机真实下载/替换/重启链路未验证**）
- [ ] macOS 发行包关闭沙盒，Developer ID 签名并公证；应用内下载后由 `apply_update.sh` 替换 `.app`（替换前 `codesign --verify --deep --strict` 校验，失败回滚）。（脚本生成单测通过；**本机无 macOS 工具链，签名/公证与实机替换未验证**）
- [ ] Linux 以 `tar.gz` 发行；应用内下载后由 `apply_update.sh` 替换可写的安装目录，失败回滚。（脚本生成单测通过；**本机无 Linux 工具链，实机替换未验证**）
- [ ] iOS 仅检查版本并打开官方发布页，不提供应用内安装。（平台服务与检查逻辑单测通过；**本机无 Xcode/设备，实机未验证**）
- [ ] 发行资产包含 `legado-cross-macos-universal.zip` 与 `legado-cross-linux-x64.tar.gz`，并与 `SHA256SUMS.txt` 一致。（**需 macOS/Linux 构建机产出实际产物并核对；本机未验证**）
- [ ] CI 在 `main` 变更或手动触发时完成四端 release 构建与签名/公证；PR 仍为无密钥构建。（**GitHub Actions 实跑未发生**）
- [x] 进度填充按钮只出现在更新对话框的下载按钮：宽度固定且响应式、原生 `FilledButton` 语义、背景按进度填充（`TweenAnimationBuilder` 180ms）、中央显示百分比、校验中显示「校验中」、完成后同宽显示「✓ 下载完成」。（`app_update_progress_button_test`、`app_update_dialog_test`）
- [x] 进度按钮支持键盘 Tab 聚焦与 Enter/Space 触发，焦点样式清晰高对比；`Semantics` 暴露进度值；忙时防重复提交。（`app_update_progress_button_test`、`app_update_dialog_test`）
- [x] `MediaQuery.disableAnimationsOf(context)` 为真时进度立即更新、无动画，但仍显示对应状态。（`app_update_progress_button_test`、`app_update_dialog_test`）
- [ ] 各端实现完成后的测试、构建与真机实测记录补齐并链入本文档。（本地 analyze/测试、Android debug APK、Windows release 构建/启动记录已链入；**各端真机实测待补**）

## 依赖与待确认事项

- 依赖既有 [app-self-update](../app-self-update/README.md) 的版本识别、`updates/preview.json` 兜底清单、资产名与发布约定；新需求在其上扩展，其历史事实与变更记录保留。
- 待确认：`<support>` 支持目录在各平台的实际路径；macOS 公证与 Windows 代码签名所需的账号、密钥与 CI 配置（未配置前，签名与公证相关验收无法完成）；Linux 可写安装目录的判定与不可写时的提示方式（当前实现无预检：替换脚本写入失败时记录 `apply_result.json` 失败结果，界面提示更新失败）。
- 依赖 GitHub 仓库的 Release 与 CI 权限；四端发行与签名公证记录须由实际 CI 运行产生，当前无记录。

## 关联文档

- [版本与功能分支规范](../README.md)
- [app-self-update 需求文档](../app-self-update/README.md)（既有更新入口、版本识别与发布约定）
- [仓库 README](../../../README.md)
- [Windows 安装与卸载](../../windows-install.md)（Windows 发行包与既有安装说明）

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-01 | 新需求立项（后台更新、自动检查、失败自动重试与进度按钮）；本分支阶段 0 建立需求文档基线 | 原 `app-self-update` 要求「仅手动触发，不自动检查或静默更新」，且「Windows x64 不承诺应用内自安装」；新需求改为启动后/回前台/每 24 小时到期自动检查（仅提示，不自动下载、不静默安装）、失败自动重试 3 次、应用内后台下载、断点续传与重启恢复、四端更新链路、发行与 CI 扩展及进度填充下载按钮 | 更新检查时机、下载与安装流程、状态持久化、四端打包与 CI、更新对话框下载按钮、`docs/versions/app-self-update/README.md` 相关条款与验收项、`docs/versions/README.md` 索引 | 新建本需求文档并登记索引；在 `app-self-update` 追加变更记录并标注被变更条款（历史原文保留）；实现与实测验收待后续阶段 |
| 2027-01-01 | oracle 第二轮复审 B2 / H8 与文档状态同步 | 原文档部分更新链描述与实现不一致（曾写外部辅助进程、独立更新器、唯一实例锁、macOS 签名身份 Team 标识校验），新要求改为实际实现：应用内下载 + 校验后由生成的 `apply_update.ps1` / `apply_update.sh` 在退出后备份、替换、失败回滚、重启并经 `apply_result.json` 回传结果；macOS 替换前对新 `.app` 执行 `codesign --verify --deep --strict`（校验失败终止并记录失败，系统无 `codesign` 时跳过并告警）；重启后自动继续未完成下载（不重置重试预算，耗尽转失败）；同步需求状态为待验收、验收项按本地验证勾选、平台矩阵与索引/相关文档一致 | 交付范围、功能与行为（Windows/macOS/Linux 更新链、重启恢复）、实现范围与设计说明、平台矩阵、阶段成果、验收标准、依赖与待确认、`docs/versions/README.md` 索引、`docs/platform-matrix.md`、`README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md` 变更标注 | 删除未实现的外部辅助进程/唯一实例锁/签名身份校验承诺，统一为实际实现；本地验证项已勾选，未验证端保留未勾选并注明原因；历史原文与立项记录保留 |
| 2027-01-01 | 用户授权发版后回写 1.0.16+17 发布信息与下载入口 | 原「阶段 2 验收进行中、GitHub Actions 实跑待补」→ 已发布试用版 1.0.16+17（当前预发布 `preview-d0b1b26`，Release id `505825344`，PR #28 合并 `d0b1b26`，CI run `53034589886` success，3 资产；前序 `preview-3356371`，Release id `505821074`，PR #27 合并 `3356371`，CI run `53034363454` success，5 资产含 macOS/Linux；前序 `preview-b306b7d`，Release id `505814072`，PR #26 合并 `b306b7d`，CI run `53031899616` success，4 资产、macOS unsigned 未上传），补发布证据链接与阶段 3 记录 | `updates/preview.json`、`README.md`、`docs/windows-install.md`、`docs/versions/README.md`、`docs/platform-matrix.md`、`docs/versions/background-app-update/README.md`、`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/evidence/background-app-update/release.md` | 同步下载入口与索引状态；验收项未勾选部分保持未勾选，真机验收待补；未改代码、版本号与 workflows |

# Android release APK UI 验收（Wave 7）

- 日期：2026-12-24
- 被测 APK：`apps/reader/build/app/outputs/flutter-apk/app-release.apk`
  - SHA-256：`D5FFFFF1289B715D3E07D69E46C3F417EB254073FD837889921B9E06A231E1C7`
  - 大小：99,510,839 字节（正常产品构建，非 `test_driver` / debug）
  - 签名：仍为 debug 证书（沿用 Wave 6 说明，仅本地验收，不可发布）
  - 权限：仅 `INTERNET`，无运行时权限弹窗；`usesCleartextTraffic=true`
- 运行环境：隔离专用 AVD `legado_release_ui`（Android 16 / API 36，`system-images;android-36;google_apis;x86_64`，pixel_2 1080×1920 420dpi，2 核 / 2048MB，data 分区 2G），WSL2 Ubuntu-24.04 + emulator 37.3.10，端口 5558，`-no-window -no-audio -no-boot-anim -no-snapshot -no-metrics -gpu host`。AVD 目录位于临时目录（未改动 `~/.android/avd`、未触碰 5554/5556）。
- 设备包名：`dev.example.legado_cross`（UID 10216）
- 结论：**通过**。正常 release APK 在全新 AVD 上完成首次安装与启动、离线阅读演示书、无密钥启用内嵌 dsh、检查更新、不重装 APK 的独立运行时更新与回退、许可页与全文阅读、force-stop 退出与重开恢复、模式切换关闭/重新启用、最终无残留进程退出。全程未使用用户密钥、未调用模型、未读真实配置或凭据。

## 操作方式

- 全程使用官方 `adb`（`adb.exe -s emulator-5558`）：`install -r`、`am start`、`am force-stop`、`exec-out uiautomator dump`、`exec-out screencap -p`、`ps -A`、`dumpsys`。
- 点击依据 UI dump 中可见文本 / content-desc 的精确匹配与 bounds 中心坐标；坐标来自 dump，截图仅用于目视确认界面状态（脱敏裁剪）。
- 临时探针脚本（未入库）：`%TEMP%\opencode\legado-release-ui-20261224\ui_probe.py`（副本，默认 serial 5558 / AVD `legado_release_ui`）；原始脚本 `%TEMP%\opencode\android-ui-probe\ui_probe.py` 未改动。

## 界面事实与步骤

| 步骤 | 观察到的界面事实 | 截图 / 证据 |
| --- | --- | --- |
| 首次安装与启动 | `adb install -r` 到全新 AVD 成功；冷启动进入「我的书架」空态，无崩溃/权限弹窗；可见「Agent 接入」入口 | `01-first-launch.png`、`evidence/first-launch.json` |
| 离线阅读 | 点「加入演示书籍」→ 书架 2 本演示书；点书进入阅读页《灯下拾页》第一章「旧书摊的黄昏」，离线可读（无需密钥） | `02-shelf-demo.png` |
| 打开接入面板 | 点书架「Agent 接入」→ 面板顶部：接入模式分段「关闭（选中）/ 外接 dsh / 内嵌 dsh」；MCP「已停止」、调试 WS「已停止」；MCP Token 掩码；无伴侣/配对入口（纯 Android 内嵌模式） | `03-panel-top.png`、`evidence/panel.json` |
| 启用内嵌 dsh | 点「内嵌 dsh」→ 首次自动从 npm 下载并校验运行时（进度文案「正在准备/下载/校验/解压…」）→ 状态卡片「内嵌 dsh 已就绪」；随后 MCP「运行中」、调试 WS「运行中」；未配置模型密钥、未调用模型 | `04-embedded-ready.png`、`evidence/embedded-final.json` |
| 检查更新 | 点「检查更新」→「发现新版本 0.3.0-rc.4（当前 0.3.0-rc.3），可手动更新」，运行时徽标「有新版本」「可更新至 0.3.0-rc.4」，出现「下载并更新」按钮；更新策略默认「每日检查，仅提示」（另有「手动检查」「自动下载并更新」） | `evidence/check-update.json`、`04-embedded-ready.png` |
| 独立更新（不重装 APK） | 点「下载并更新」→ 提示「已更新到运行时 0.3.0-rc.4」，当前 [0.3.0-rc.4](android-release-ui/evidence/update-done.json)、基线「—」，出现「回退到上一版本」按钮；更新策略保持默认；MCP/调试 WS 仍运行中 | `05-after-update.png`（滚动后截取，仅部分提示文字与按钮）、`evidence/update-done.json` |
| 回退运行时 | 点「回退到上一版本」→ 对话框标题「回退 DSH 运行时？」，正文「将切回上一个已安装的运行时版本；之后启动的内嵌 dsh 会使用该版本。」按钮「取消 / 回退」；点「回退」→「已回退到运行时 0.3.0-rc.3」，当前 [0.3.0-rc.3](android-release-ui/evidence/rollback-done.json)，回退按钮消失 | `06-after-rollback.png`（滚动后截取，仅部分提示文字与按钮）、`evidence/rollback-dialog.json`、`evidence/rollback-done.json` |
| 许可页与全文 | 点「查看来源与许可」→ 页「组件来源与开源许可」（分组「Android 内置组件 / 随 APK 打包的许可文本」）；三项逐项展开离线加载：Node.js / nodejs-mobile 许可（36 段 / 11,345 字，过滤 URL/敏感 6 条）、Android NDK libc++ 通知（39 段 / 14,253 字，过滤 5 条）、Android NDK sysroot 通知（26 段 / 8,250 字，过滤 2 条）；返回后回到 Agent 接入面板 | `07-licenses-list.png`（仅显示前两项，第三项 sysroot 仅见 `licenses-page.json`）、`08-license-nodejs-expanded.png`、`evidence/licenses-page.json`、`evidence/license-*.json`、`evidence/licenses-back.json` |
| 退出与重开 | `am force-stop` 后 step proc：UID 10216 无本应用进程；重新 `am start` → 自动恢复阅读页《灯下拾页》第一章；返回书架 2 本；面板中段显示 MCP「运行中」、调试 WS「运行中」；运行时 0.3.0-rc.3、基线「—」 | `10-relaunch-reading.png`、`11-shelf-after-restart.png`、`12-panel-after-restart-mid.png`、`evidence/proc-after-force-stop.json`、`evidence/proc-after-restart.json` |
| 模式切换关闭/重新启用 | 点分段「关闭」→ MCP「已停止」、调试 WS「已停止」；再点「内嵌 dsh」→ 状态卡片「内嵌 dsh 已停止」+「正在准备安装内嵌 Agent 运行时…」（启动中）；`force-stop` 后重开 → 自动恢复并 MCP/调试 WS「运行中」（`15-restart-after-mode-running.png` 为滚动后截取，显示访问令牌区 MCP/调试 WS Token 掩码，状态徽标位于图上缘被裁） | `13-mode-closed.png`、`14-mode-reenabled-starting.png`、`15-restart-after-mode-running.png` |
| 最终退出 | `am force-stop` → 本应用进程 []、`ps -A` 无 legado/node 进程、前台为桌面 launcher（`NexusLauncherActivity`） | `09-final-exit-launcher.png`、`evidence/proc-final-after-mode.json` |

## 截图与证据清单

截图位于 `docs/evidence/wave-7/android-release-ui/`（均 1080×1700，已裁剪状态栏/导航栏，已确认令牌仅掩码显示、无明文令牌或个人信息）：

`01-first-launch.png`、`02-shelf-demo.png`、`03-panel-top.png`、`04-embedded-ready.png`、`05-after-update.png`、`06-after-rollback.png`、`07-licenses-list.png`、`08-license-nodejs-expanded.png`、`09-final-exit-launcher.png`、`10-relaunch-reading.png`、`11-shelf-after-restart.png`、`12-panel-after-restart-mid.png`、`13-mode-closed.png`、`14-mode-reenabled-starting.png`、`15-restart-after-mode-running.png`

文本证据位于 `docs/evidence/wave-7/android-release-ui/evidence/`：

`first-launch.json`、`panel.json`、`embedded-final.json`、`check-update.json`、`update-done.json`、`rollback-dialog.json`、`rollback-done.json`、`licenses-page.json`、`license-nodejs-mobile.json`、`license-ndk-libcxx.json`、`license-ndk-sysroot.json`、`licenses-back.json`、`proc-running.json`、`proc-after-force-stop.json`、`proc-after-restart.json`、`proc-final-after-mode.json`

## 说明与局限

1. **原生库映射未能验证**：Android 16 上 shell 读取 `/proc/<pid>/maps` 被 SELinux 拒绝（`grep: /proc/<pid>/maps: Permission denied`），`step proc` 的 `liblegado_node.so` 加载检查结果为 `verified=False`（`proc-*.json` 已如实记录）；`ps -T` 未见可区分的 node 线程名。进程存在/消失与界面「内嵌 dsh 已就绪 / MCP 运行中」可相互印证，但无法直接读取 maps。
2. **回退对话框无截图**：仅保留 `rollback-dialog.json` 文本证据（标题、正文、按钮）。
3. **检查更新无独立截图**：`04-embedded-ready.png` 已包含更新提示与按钮（`check-update.json` 为文本证据）。
4. **模拟器 GPU**：`-gpu swiftshader_indirect` 在本机 WSL2 下出现 `RenderThread` 致命信号（SIGSEGV/SIGILL）；改用 `-gpu host` 后稳定完成全部流程（仅影响本轮隔离专用 AVD）。
5. 测试期间 AVD 随 shell 会话结束可能退出，未再操作；未触碰 5554/5556 及任何真实用户设备/数据。
6. **05/06 为滚动后截取**：两图只显示部分提示文字与按钮区，可对照「回退到上一版本」按钮在更新后出现、回退后消失；完整版本号见 `update-done.json`（当前 0.3.0-rc.4）与 `rollback-done.json`（当前 0.3.0-rc.3），不能只凭单张截图判断完整版本。

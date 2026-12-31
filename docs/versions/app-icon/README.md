# app-icon：应用图标与显示名

| 字段 | 内容 |
| --- | --- |
| 需求标识 | app-icon |
| 需求名称 | 应用图标与显示名 |
| 绑定功能分支 | feature/设计应用图标 |
| 目标合并分支 | main |
| 需求状态 | 已合并（PR #20 合并 `e231a17`）并随 `1.0.13+14` 发布 `preview-e231a17`（Release id `505259286`，CI run `52948161474` success）；五端实机验收待设备验证 |
| 创建日期 | 2026-12-31 |
| 更新日期 | 2026-12-31（含 1.0.13+14 发布记录回写） |

## 背景与目标

legado-cross 阅读器（`apps/reader`，Flutter 客户端）六个平台（Android、iOS、macOS、Windows、Linux 桌面、Linux 托盘）一直使用 Flutter 模板默认占位图标与占位启动图：Android 的 `mipmap-*/ic_launcher.png` 为绿色占位块，iOS `AppIcon.appiconset` 15 个槽位与 `LaunchImage.imageset` 为 1×1 占位，macOS `AppIcon.appiconset` 7 张为模板图，Windows `app_icon.ico` 为 Flutter 默认图（sha256 `c098d3fc…`），Linux 运行器无图标资源。同时应用在系统显示名与应用内名称仍是占位名「墨读」，需要与自有的「映想」品牌统一。

本分支（`feature/设计应用图标`）为「映想」落地自有的「页窗」图标：墨绿底、两片高低错落的米白书页与页缝中的赭金圆日，按六端资源目录逐一交付图像资源，并提供可重复、可校验的生成脚本与设计/需求文档；显示名「映想」在系统入口（Android label、iOS/macOS `Info.plist`、Windows 资源/窗口标题、Linux 桌面入口）与应用内同步替换。完成后，应用六端图标、启动图、单色图标与托盘资源统一为「页窗」，且不再出现「墨读」字样；本任务只交付图标图像/启动图图像/文档/生成脚本本身，平台配置文本与源码改动由同分支其他任务完成。

## 交付范围

**本次图标资源任务（task-9 / icons-assets）包含：**

- 需求文档 `docs/versions/app-icon/README.md`（本文件）与 `docs/versions/README.md` 索引表登记一行。
- 设计规范 `docs/design/app-icon/README.md`（色板、几何、各平台尺寸/密度/格式/命名、安全区、生成与校验命令、托盘接入说明、预览图说明、边界）。
- 生成与校验脚本 `scripts/generate_app_icons.py`（Pillow + 标准库，确定性输出，无时间戳/随机数；无参数生成全部产物，`--check` 校验并打印各档尺寸清单）。
- 设计母版与预览：`docs/design/app-icon/master-1024.png`、`docs/design/app-icon/preview/preview-sizes.png`。
- Android：`apps/reader/android/app/src/main/res/` 下 `mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/` 的 `ic_launcher.png`、`ic_launcher_round.png`、`ic_launcher_foreground.png`、`ic_launcher_background.png`、`ic_launcher_monochrome.png`；`mipmap-anydpi-v26/ic_launcher.xml`、`ic_launcher_round.xml`；`drawable-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/launch_image.png`。
- iOS：`apps/reader/ios/Runner/Assets.xcassets/AppIcon.appiconset/` 15 张 PNG（按现有 `Contents.json` 槽位文件名，全不透明 RGB 无 alpha，含 1024）；`LaunchImage.imageset/LaunchImage.png`、`@2x`、`@3x`（替换 1×1 占位，不透明）。
- macOS：`apps/reader/macos/Runner/Assets.xcassets/AppIcon.appiconset/` 7 张 RGBA PNG。
- Windows：`apps/reader/windows/runner/resources/app_icon.ico`（16/32/48/256）。
- Linux：`apps/reader/linux/runner/resources/app_icon.png`（256 RGBA，新建）；`docs/design/app-icon/exports/linux/icon-48.png`、`icon-128.png`、`icon-256.png`（供 Linux hicolor 安装引用）。
- 托盘资源（仅图像、不接代码）：`docs/design/app-icon/tray/tray-windows.ico`（16/32）、`tray-macos-template.png`（18×18）、`tray-macos-template@2x.png`（36×36）、`tray-linux.png`（32×32）。

**同分支其他任务负责、本任务不做：**

- 任何源码与配置文本：`AndroidManifest.xml`（label/roundIcon）、Android `styles.xml` / `launch_background.xml` / `values-v31`、iOS/macOS `Info.plist`、`Runner.rc`、`main.cpp`、`my_application.cc`、`CMakeLists.txt`、`linux/dev.example.legado_cross.desktop`、`lib/**`、`test/**`、`pubspec.yaml`（由对应任务修改，图标资源任务不触碰；视觉审阅修复任务例外：仅补 `values-v31/styles.xml`、`values-night-v31/styles.xml` 的 `android:windowSplashScreenIconBackgroundColor` 与 `LaunchScreen.storyboard` 窗口背景色）。
- 显示名「映想」的落地与「墨读」清理（Android label、iOS/macOS `Info.plist`、Windows `ProductName` / `FileDescription` / 窗口标题、Linux 桌面入口、应用内文案与测试断言）。
- 托盘功能与托盘库接入（不新增托盘依赖、不写代码，只交付资源与接入说明）。
- 不应用标识（applicationId `dev.example.legado_cross`、Apple Bundle ID、Linux `APPLICATION_ID`、Windows `BINARY_NAME` 与包名）保持原样。
- 不改 `docs/design/modu-ui-handoff/**` 历史稿正文与 `docs/design/interaction-design.md`；不引入外部素材、字体、`flutter_launcher_icons` 或任何新依赖；不改 `.plan-mode/**`；不 `git commit`。
- 证据记录（`docs/evidence/app-icon/`）、`docs/platform-matrix.md` 同步与顶层 `README.md` 更新由验证/文档任务负责，本任务只在回执中提供可核对的命令输出。

## 功能与行为

### 图标与启动图口径（写入设计规范，脚本与 `--check` 强制）

- 画布与渲染：Pillow 在 4096×4096（4× 画布）绘制后 Lanczos 缩小到目标尺寸；RGBA 缩放经 `RGBa` 预乘再还原，透明边无暗边；PNG 以 `optimize=True` 保存，无时间戳与随机数，同环境连续两次生成逐字节一致。
- 色板：墨绿 `#2A5142`、米白书页 `#F8F7F3`、赭金圆日 `#D6A475`；单色层用白色 `#FFFFFF` + alpha，macOS 托盘模板用黑色 `#000000` + alpha。
- 几何：两片圆角书页（常规档 32%×50%、圆角 4.5%、倾角 ±7°、中心偏移 22.6%/2.4%）形成向上打开的 V 形页缝，赭金圆日位于画布中线（半径 8.7%）；`size ≤ 24` 触发小尺寸档（页片 25%×50%、倾角 ±4°、偏移 27%/2%、圆日半径 11.5%（直径 23%）、日心上移 3.125%，页缝中点约 28.9%、圆日所在行约 29.4%，16px 时赭金页缝约 4.70px、圆日直径约 3.68px ≥ 3px、上移约 0.50px；24px 时约 5.52px / 7.05px / 0.75px）；Android 单色档用 `MONO` 几何（圆日半径 6.5%，独立于页缝中）；macOS 托盘模板用独立 `TRAY` 几何（页片 24%×50%、偏移 26.5%、圆日半径 7.0%，18px 时圆日约 2.67px、两侧各留约 1.42px 透明间隔，36px 时约 5.33px / 2.84px）。
- 母版：`master-1024.png` 为 1024×1024 RGBA 圆角方（圆角半径 22%，四角透明）。

### 各平台资源行为

- **Android 传统图标**：`ic_launcher.png` 48/72/96/144/192（mdpi–xxxhdpi），RGBA 圆角方透明角；`ic_launcher_round.png` 同五档，圆形裁切透明角，主体缩放 0.86。
- **Android 自适应图标**：`ic_launcher_foreground.png` 透明底、主体居中、外接宽 62/108（约 62dp，高约 43.5dp，最远点约 33dp，落于 66dp 安全区口径内）；`ic_launcher_background.png` RGB 满幅纯墨绿；`ic_launcher_monochrome.png` 白色主体 + 透明 alpha；三件均为 108/162/216/324/432 五档。`mipmap-anydpi-v26/ic_launcher.xml` 与 `ic_launcher_round.xml` 均为 `<adaptive-icon>`，`background`/`foreground`/`monochrome` 分别引用 `@mipmap/ic_launcher_background`、`@mipmap/ic_launcher_foreground`、`@mipmap/ic_launcher_monochrome`；由平台配置任务在清单接入。
- **Android 旧版启动图**：`drawable-*/launch_image.png` 128/192/256/384/512（128dp 基准），RGB 不透明，纸底 `#F8F7F3` 满幅 + 居中圆角页窗（圆角方边长 = 短边 58%，约 74dp），配合 `launch_background.xml` 居中显示。
- **iOS AppIcon**：15 张按 `Contents.json` 槽位（20/40/60、29/58/87、40/80/120、60×2=120、60×3=180、76、152、167、1024），全部 RGB 不透明满幅方形（无 alpha），由系统裁圆角。
- **iOS LaunchImage**：`Contents.json` 未声明尺寸，依据 `LaunchScreen.storyboard:35` 的 `<image name="LaunchImage" width="168" height="185"/>` 与 `contentMode="center"` 定为 168×185 / 336×370 / 504×555，RGB 不透明，纸底 + 居中页窗（短边 58%）。
- **macOS AppIcon**：7 张 RGBA（16/32/64/128/256/512/1024），圆角方占画布 80%（四边 10% 透明外边距）、圆角半径 = 圆角方边长 22%、主体缩放 0.80。
- **Windows**：`app_icon.ico` 含 16/32/48/256 四帧（各帧独立渲染，RGBA 圆角方透明角，PNG 压缩帧），sha256 不等于占位值 `c098d3fc85cacff98b8e69811b48e9f0d852fcee278132d794411d978869cbf8`。
- **Linux**：`linux/runner/resources/app_icon.png` 256 RGBA 圆角方（新建）；`exports/linux/icon-48.png`、`icon-128.png`、`icon-256.png` 供 hicolor 安装；运行器/CMake 接线与 `.desktop` 引用由平台配置任务负责。
- **托盘（仅资源不接代码）**：`tray-windows.ico` 16/32 两帧；`tray-macos-template.png` 18×18、`tray-macos-template@2x.png` 36×36（黑 + alpha，使用独立 `TRAY` 几何、页窗主体外接占画布 86%，必须作为 template image，系统随明暗反色）；`tray-linux.png` 32×32 RGBA 圆角方。后续接入须遵守设计规范中的说明并单独核对依赖许可。
- **校验**：`python scripts/generate_app_icons.py --check` 校验全部产物存在、尺寸与模式正确、无 1×1 占位、ICO 帧齐全且 sha256 非占位、iOS 1024 无 alpha、adaptive 三件五档与 anydpi XML 引用齐全、round 图标存在、托盘与导出资源符合规范、几何守卫校验小尺寸档与托盘模板档派生像素指标（16px 圆日直径 22–24% 且 ≥3px、日心行页缝 4.5–5px、日心上移约 0.5px；18px 托盘圆日 2.5–3px、两侧各 ≥1px，36px 两侧各 ≥2px）；通过打印 `GEOM ...` 指标摘要、各档清单与 `[check] PASS: 68 assets verified (...)` 并 exit 0，失败写 stderr 并 exit 1。

## 阶段成果

- **S1 资产与脚本（本任务完成）**：`scripts/generate_app_icons.py` 与 68 个生成文件（66 图像 + 2 XML）、设计规范 `docs/design/app-icon/README.md`、母版与预览图、托盘资源、Linux 导出图、本需求文档与索引行。已执行生成与 `--check`，连续两次生成逐字节一致，母版与 8 档预览已人工审阅；2026-12-31 视觉审阅修复后已重新生成全部 68 个文件并通过 `--check` 与确定性校验。
- **S2 平台配置接入（同分支其他任务）**：Android 清单 label/roundIcon、启动背景与 Android 12+ 启动屏；iOS/macOS `Info.plist`；Linux `.desktop` 与 CMake/`my_application.cc` 图标安装；Windows 资源与窗口标题。本任务不涉及。
- **S3 显示名「映想」（同分支其他任务）**：六端系统显示名与应用内文案由「墨读」改为「映想」，含测试断言调整与 Windows `ProductName` 对 `path_provider_windows` 数据目录影响的处理。本任务不涉及。
- **S4 验证与收尾（2026-12-31 完成，合并 origin/main 前）**：`flutter analyze --no-pub`（`No issues found!`）与 `flutter test --no-pub`（`+2550 ~9: All tests passed!`，合计 247.5s）、Windows debug 构建成功（35.6s，`apps/reader/build/windows/x64/runner/Debug/legado_cross.exe`，`FileDescription=映想`、`ProductName=legado_cross`）并启动取得窗口标题「映想」与截图 `docs/evidence/app-icon/windows-window.png`；六端验收口径登记到 `docs/platform-matrix.md`（Windows 已验证，其余端待验证）；Android APK 本机未构建（环境原因：worktree 路径非 ASCII、镜像缺 3.50.1 engine 制品、subst 盘 Kotlin 增量缓存关闭失败）；证据见 `docs/evidence/app-icon/README.md`。
- **S5 证据与文档收尾（2026-12-31 完成）**：验收证据 `docs/evidence/app-icon/README.md`（逐条验收表、未验证端清单、截图）与 `docs/evidence/app-icon/git-status.txt`；同步 `docs/platform-matrix.md` 图标/显示名状态与顶层 `README.md` 待办行；本需求文档状态更新为「待验收」并同步 `docs/versions/README.md` 索引。
- **S6 Android 资源修复与构建补验（2026-12-31 完成）**：`drawable/launch_background.xml` 与 `drawable-v21/launch_background.xml` 将颜色字面量误用于 `android:drawable`（aapt2 报错），改为 `<item><shape android:shape="rectangle"><solid android:color="#F8F7F3" /></shape></item>`（提交 `5449d2a`）；纯 ASCII 副本 + `FLUTTER_STORAGE_BASE_URL=https://storage.googleapis.com` 下 `flutter build apk --debug --no-pub` exit 0（64.3s），`app-debug.apk` 173,930,998 B（sha256 `CDBFD825AE5291C3EF56D81D5794208366E62F5177A301AA8A9292D611DBD385`），aapt2 校验 label=映想、roundIcon、五档图标与 anydpi-v26、v31 启动屏属性通过；实机与 Android 12+ 冷启动仍待验证；同名测试断言随显示名同步（提交 `78bef60`）。证据见 `docs/evidence/app-icon/README.md` 第 7 项补验。

### 2026-12-31 发布记录（1.0.13+14 / preview-e231a17）

- 预发布 [preview-e231a17](https://github.com/Mr-cjf/legado-cross/releases/tag/preview-e231a17)（`映想 1.0.13 试用版`，prerelease，Release id `505259286`）已创建，代码基线 `e231a17`（PR #20 合并 `e231a17ae4cdf624bdea14c9ecbf28f03fb2ff73`）；构建 CI run [`52948161474`](https://github.com/Mr-cjf/legado-cross/actions/runs/52948161474) 为 `success`（`main` push，head `e231a17ae4cdf624bdea14c9ecbf28f03fb2ff73`）。
- 三资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致）：
  - `legado-cross-android.apk`（105014532 B）：`8b67448003586bfb331189e81ccc7cda1721822b5c4465386d583fcc8df1adc7`
  - `legado-cross-windows-x64.zip`（16733593 B）：`ba2d73a0e042926c44345636a507bf92db642e833e58cb60abd842d2eea3cf5e`
  - `SHA256SUMS.txt`（186 B）：`bcbb44d4414f990f2d7fafbc9061a9ba19662f36ded717d3efb7427829375f11`
- 发版后回写已同步：`updates/preview.json`（仅保留 `preview-e231a17` 一条与三项资产，body 与 Release 一致）、`README.md`（下载入口 / 版本说明 / 校验和链接切到 `preview-e231a17`，当前试用版标注 1.0.13+14，补 `preview-8204dcb`（1.0.12+13）可直接覆盖升级）、`docs/windows-install.md`（适用范围、代码基线 `e231a17` 与 SHA256SUMS 链接）、`docs/versions/README.md` 本需求索引状态、本文档发布记录。
- 入口：下载见 [README](../../../README.md) 顶部；校验见 [SHA256SUMS.txt](https://github.com/Mr-cjf/legado-cross/releases/download/preview-e231a17/SHA256SUMS.txt)；Windows 说明见 [windows-install.md](../../windows-install.md)；证据入口见 [docs/evidence/app-icon/README.md](../../evidence/app-icon/README.md)。
- 五端实机验收仍未做（Android 实机图标/启动图与 Android 12+ 冷启动、iOS/macOS/Linux 实机待设备验证；Windows 已本机启动验证），未勾选验收项保持未勾选。

## 应用图标与显示名全量落地（1.0.13+14）

本轮把「页窗」图标与「映想」显示名落到六个平台与全部资源，并修复 Android 启动背景资源缺陷：

1. **六端图标/启动图资源**：Android 传统/圆形/自适应/单色图标与启动图（含 `mipmap-anydpi-v26` 与 v31 启动屏）、iOS AppIcon 15 槽位与 LaunchImage、macOS AppIcon 7 张、Windows `app_icon.ico`（16/32/48/256）、Linux 运行器图标与 `.desktop`；`scripts/generate_app_icons.py` 确定性生成并 `--check` 校验 68 项产物。
2. **显示名「映想」**：Android `android:label`、iOS/macOS `Info.plist`、Windows `FileDescription` 与窗口标题、Linux 桌面入口与应用内文案/测试断言统一由「墨读」改为「映想」；`ProductName`/包名等标识保持原样。
3. **Android 构建与资源修复**：`launch_background.xml` 与 `drawable-v21/launch_background.xml` 将颜色字面量误用于 `android:drawable`，aapt2 报错；改为 `<shape><solid android:color="#F8F7F3" /></shape>` 后在纯 ASCII 副本 + 官方制品源执行 `flutter build apk --debug --no-pub` exit 0（64.3s，`app-debug.apk` 173,930,998 B，sha256 `CDBFD825AE5291C3EF56D81D5794208366E62F5177A301AA8A9292D611DBD385`），aapt2 校验 label=映想、roundIcon、五档图标与 anydpi-v26、v31 启动屏属性通过。
4. **验证**：`python scripts/generate_app_icons.py --check` exit 0（68 项）；`flutter analyze --no-pub` `No issues found!`；`flutter test --no-pub` `+3200 ~11 -3`（3 项为正文前述既有 Windows/Node 环境基线失败，与本次改动无关，Linux CI 覆盖）；Windows debug 构建并启动验证窗口标题「映想」；Android 实机与 iOS/macOS/Linux 实机仍待验证。

## 验收标准

- [x] `git branch --show-current` 输出 `feature/设计应用图标`，且本文件元信息「绑定功能分支」与之一致（`grep` 命中 `feature/设计应用图标`）。
- [x] `python scripts/generate_app_icons.py --check` 退出码 0，打印 68 项 `OK …` 与 `[check] PASS: 68 assets verified (...)`，stderr 无 FAIL；实测 2026-12-31 通过（68 项：母版 1、预览 1、Android 32、iOS 18、macOS 7、Windows 1、Linux 1、Linux 导出 3、托盘 4、adaptive XML 2）。
- [x] 连续两次运行 `python scripts/generate_app_icons.py` 后全部 68 个生成文件 sha256 一致，`git status --porcelain` 与 `git diff` 无新增差异（确定性）。
- [x] `apps/reader/windows/runner/resources/app_icon.ico` 含 16/32/48/256 四帧，sha256 为 `8c1ff30c58befe167795c19c200801ad6b21dc0f08c64c47eb52e6b8763d483a`（视觉审阅修复后随 16px 小尺寸档几何更新），不等于占位值 `c098d3fc85cacff98b8e69811b48e9f0d852fcee278132d794411d978869cbf8`。
- [x] `apps/reader/ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png` 为 1024×1024 RGB、无 alpha 通道；`--check` 已验证全部 iOS AppIcon 与 LaunchImage 均为 RGB/不透明且非 1×1 占位。
- [x] Android adaptive 三件（foreground/background/monochrome）在 108/162/216/324/432 五档齐全，`mipmap-anydpi-v26/ic_launcher.xml` 与 `ic_launcher_round.xml` 含三个 `@mipmap/ic_launcher_{background,foreground,monochrome}` 引用；`ic_launcher_round.png` 五档存在。
- [x] macOS 7 张 RGBA、Linux `app_icon.png` 256 RGBA、`exports/linux/icon-{48,128,256}.png`、托盘 4 文件、`master-1024.png`、`preview/preview-sizes.png` 全部由脚本生成并通过 `--check`；预览已人工审阅（16/24px 可辨两页与赭金页缝）。
- [x] 视觉审阅修复（2026-12-31）：Android 12+ 日/夜 v31 LaunchTheme 均含 `android:windowSplashScreenIconBackgroundColor="#2A5142"`；iOS `LaunchScreen.storyboard:22` 窗口背景改为 `#F8F7F3`；小尺寸档 16px 圆日直径 22–24% 画布（3.68px ≥ 3px）、日心上移约 0.5px、日心行页缝 4.5–5px（4.70px）；macOS 托盘模板 18px 圆日 2.67px（2.5–3px）、两侧各留约 1.42px 透明间隔且 36px 三块可辨；重新生成全部 68 文件并通过 `--check` 与两次生成 sha256 一致性校验。Android 12+ 冷启动、iOS/macOS 实机观感待验证。
- [x] `pwsh -NoProfile -Command 'Set-Location -LiteralPath apps/reader && flutter analyze --no-pub && flutter test --no-pub'` 输出 `No issues found!` 且测试全部通过（300s 预算）——合并 origin/main 前已验证：exit 0，247.5s，`No issues found! (ran in 87.1s)`、`+2550 ~9: All tests passed!`；合并 origin/main 后复验（先 `flutter pub get`）：`No issues found! (ran in 22.1s)`、`+3200 ~11 -3`，3 项失败为 origin/main 既有 Windows/Node 环境基线用例（`dsh_web_host_test.dart:276/377` 路径分隔符、`android_web_flock_test.dart:15` Node 24 验证；见 `docs/versions/android-signing-release-cert/README.md:68`），与本次改动无关，由 Linux CI 覆盖。
- [x] Windows debug 构建成功并产出 `apps/reader/build/windows/x64/runner/Debug/legado_cross.exe`，且图标资源被 `Runner.rc` 正常打包——2026-12-31 已验证：exit 0，35.6s，exe 1,210,880 B，`FileDescription=映想`、`ProductName=legado_cross`，启动窗口标题「映想」，截图 `docs/evidence/app-icon/windows-window.png`。
- [x] Android debug APK 在纯 ASCII 副本 + 官方制品源构建成功（修复 `launch_background.xml` 颜色资源引用后；`flutter build apk --debug --no-pub` exit 0，64.3s，`app-debug.apk` 173,930,998 B，sha256 `CDBFD825AE5291C3EF56D81D5794208366E62F5177A301AA8A9292D611DBD385`），aapt2 校验 label=映想、roundIcon、五档图标与 anydpi-v26、v31 启动屏属性通过——2026-12-31 已验证（纯 ASCII 副本，非实机；`docs/evidence/app-icon/README.md` 第 7 项补验）。
- [ ] 其余五端（Android、iOS、macOS、Linux 桌面、Linux 托盘）在对应平台或构建环境完成图标/启动图/显示名实机验证——**待设备验证**（Android debug APK 已构建且 aapt2 校验通过，待实机/模拟器；本机 Windows 无 Xcode/Linux 工具链；`docs/platform-matrix.md` 已标部分验证/待验证；Android 12+ 冷启动、iOS/macOS/Linux 实机与 Linux CMake 安装路径待验证）。
- [x] `grep -rn "墨读" apps/reader/lib apps/reader/test` 无输出——2026-12-31 已验证：lib/test 0 命中，`apps/reader` 排除 `build/`、`.dart_tool/` 0 命中；历史证据 `docs/evidence/wave-6/android.md:59` 保留旧名（不改）。
- [x] `git diff --check` 退出码 0，验证记录归档至 `docs/evidence/app-icon/`——2026-12-31 已验证：exit 0；记录见 `docs/evidence/app-icon/README.md` 与 `docs/evidence/app-icon/git-status.txt`。

## 依赖与待确认事项

- **图像生成环境**：Python 3.12（实测 3.12.10）+ Pillow（实测 13.0.0），仅标准库，无需联网与外部素材/字体；`--check` 依赖 Pillow 读取 ICO 帧与 PNG 模式。
- **iOS LaunchImage 尺寸**：`Contents.json` 无显式像素尺寸，本任务按 `LaunchScreen.storyboard:35` 的 168×185pt 与 `contentMode="center"` 取 168×185 / 336×370 / 504×555；若后续调整 storyboard，需同步更新脚本常量与设计规范。
- **Android monochrome 使用 `MONO` 几何、macOS 托盘模板使用独立 `TRAY` 几何**：单色档圆日半径 6.5% 以保证缩放后仍为页缝中独立圆点；托盘模板档圆日半径 7.0%（18px 直径约 2.67px，两侧各留约 1.42px 透明间隔，避免 50% 不透明度下与页片连成一块）；模板图经 Lanczos 缩小、18px 圆日中心 alpha 实测 255、36px 实测 247（`--check` 阈值 ≥200），属缩放正常现象，不影响 template 渲染。
- **小尺寸档阈值**：定为 `size ≤ 24`（含 24px），因此 Windows ICO 16 帧、iOS 20×20 槽位、macOS 16×16 与托盘 16px 帧使用小尺寸档；32px 及以上为常规档。
- **并行任务依赖**：同 worktree 中显示名/平台配置/UI 任务并行修改 `AndroidManifest.xml`、`Info.plist`、`Runner.rc`、`main.cpp`、`my_application.cc`、`CMakeLists.txt`、`lib/**`、`test/**` 等；本任务不改这些文件，也不对其验证结果负责。托盘功能接入与托盘库选型属后续独立需求，须另行核对许可。
- **待确认**：无（用户已批准「页窗」图标与「映想」显示名方案）。

## 关联文档

- 设计规范：[`docs/design/app-icon/README.md`](../../design/app-icon/README.md)（含各平台尺寸/密度/格式/命名/安全区、生成与校验命令、托盘接入说明、预览说明）。
- 设计母版与预览：[`docs/design/app-icon/master-1024.png`](../../design/app-icon/master-1024.png)、[`docs/design/app-icon/preview/preview-sizes.png`](../../design/app-icon/preview/preview-sizes.png)。
- 生成与校验脚本：[`scripts/generate_app_icons.py`](../../../scripts/generate_app_icons.py)。
- 整体计划：`.plan-mode/plan.md`（图标「页窗」+ 显示名「映想」、六端全量、不引入新依赖）。
- 规范依据：[`docs/versions/README.md`](./README.md)、[`AGENTS.md`](../../../AGENTS.md) 六端验收口径（125–129 行）、`.project-standards.yml` 验证命令口径。
- 历史设计稿：[`docs/design/modu-ui-handoff/README.md`](../../design/modu-ui-handoff/README.md)（本需求不修改其正文，仅保持引用关系）。

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2026-12-31 | 初始创建（依据用户批准的图标「页窗」+ 显示名「映想」方案与 `.plan-mode/plan.md`） | 新增需求 `app-icon`：交付六端「页窗」图标/启动图/托盘资源、确定性生成脚本与设计规范；本文件记录范围、口径与验收标准 | `docs/versions/app-icon/README.md`、`docs/versions/README.md` 索引、`scripts/generate_app_icons.py`、`docs/design/app-icon/**`、Android/iOS/macOS/Windows/Linux 图标资源 | 已完成图标资源任务（task-9）：68 个生成文件 + `--check` 通过 + 确定性验证；平台配置与显示名由同分支其他任务承接 |
| 2026-12-31 | 视觉审阅反馈（Android 12+ 启动屏米白页与窗口同色、iOS 启动屏白底边界、16px 圆日辨识度、macOS 18px 托盘模板连通） | 新增 v31 启动屏墨绿图标衬底、storyboard 背景 `#F8F7F3`；小尺寸档几何改为页片 25%×50%/偏移 27%/圆日半径 11.5%/日心上移 3.125%（16px 圆日 3.68px、页缝 4.70px）；托盘模板改用独立 `TRAY` 几何（页片 24%×50%/偏移 26.5%/圆日半径 7.0%） | `scripts/generate_app_icons.py`、全部 68 个生成产物、`values-v31`/`values-night-v31` `styles.xml`、`LaunchScreen.storyboard`、两份 README | 已完成：`--check` exit 0、两次生成 sha256 一致；Android 12+ 冷启动与 iOS/macOS 实机观感待验证 |
| 2026-12-31 | 最终验证与证据收尾（S4/S5） | 状态「进行中」→「待验收」；验收标准勾选已完成项，未验证端保留 `[ ]` 并标「待设备验证」；补 S4/S5 证据引用 | 本文件、`docs/versions/README.md` 索引、`docs/evidence/app-icon/README.md`、`docs/evidence/app-icon/git-status.txt`、`docs/platform-matrix.md`、`README.md` | Windows 构建+启动+截图已验证；静态校验、幂等、标准验证命令与文本检查全部通过；Android APK 本机未构建（环境原因），其余端待设备验证 |
| 2026-12-31 | Android 补验发现真实资源缺陷（aapt2 颜色字面量误用于 `android:drawable`） | 启动背景颜色改为 `<shape><solid android:color="#F8F7F3" /></shape>`；Android 状态由「待验证（APK 未构建）」改为「部分验证（debug APK 构建 + aapt2 校验通过，实机待验证）」，实机项保持未勾 | 两个 `launch_background.xml`、`shelf_page_test.dart` 显示名断言、`docs/evidence/app-icon/README.md`、`docs/platform-matrix.md`、本文件 | 修复后纯 ASCII 副本构建 exit 0（64.3s，173,930,998 B），aapt2 校验通过；实机待验证 |
| 2026-12-31 | 用户授权发版后回写 1.0.13+14 发布信息与下载入口 | 原「1.0.13+14 升版完成、发布记录待发版后回写」 → `1.0.13+14` 已发布 `preview-e231a17`（Release id `505259286`，CI run `52948161474` success），补录三资产 sha256 与已同步清单 | `updates/preview.json`、`README.md`、`docs/windows-install.md`、本文档、[版本与功能分支规范](../README.md) 需求索引 | 同步下载入口 / 校验链接 / 索引状态并补发布记录；未改代码、版本号与 workflows；五端实机验收仍未做 |

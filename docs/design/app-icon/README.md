# 应用图标「页窗」设计规范

本目录保存 legado-cross 阅读器（显示名「映想」）的自有应用图标「页窗」的母版、设计规范、各平台导出资源与预览图。所有图像资源均由 [`scripts/generate_app_icons.py`](../../../scripts/generate_app_icons.py) 确定性生成，不允许手工修图；更改设计时先更新本规范与脚本，再重新生成并运行校验。

需求文档见 [`docs/versions/app-icon/README.md`](../../versions/app-icon/README.md)。

## 设计意象

- **墨绿底 #2A5142**：窗与夜色之间的沉静底色，也是阅读界面的主色来源。
- **两片米白书页 #F8F7F3**：圆角书页，左片略低、右片略高，均向外向上扬起；两片之间形成向下收拢、向上打开的 **V 形页缝**。
- **赭金圆日 #D6A475**：位于画布中线附近（小尺寸档上移约 0.5px 以露出更多圆弧），从页缝中露出，像书页之间升起的晨光。页片在圆日之上，挡住圆日两侧，只留页缝中的金色。

视觉层级自下而上固定为：**背景 → 圆日 → 左页 → 右页**（`scripts/generate_app_icons.py` 的 `draw_art`）。

## 色板

| 名称 | 色值 | 用途 |
| --- | --- | --- |
| 墨绿 | `#2A5142` | 圆角方/圆角底板、Android adaptive `background`、Linux/macOS/Windows 图标底、托盘彩色图标底 |
| 米白 | `#F8F7F3` | 两片书页；Android 旧版启动图与 iOS LaunchImage 的纸底 |
| 赭金 | `#D6A475` | 页缝中的圆日（前景/单色图标中与书页同色） |
| 模板黑 | `#000000` | 仅 macOS 托盘 template 图像（RGB 纯黑 + alpha，系统按模板着色） |
| 预览底（浅） | `#F3F1EC` | 仅 `preview/preview-sizes.png` 上半幅背景，不属于图标 |
| 预览底（深） | `#1E2422` | 仅 `preview/preview-sizes.png` 下半幅背景，不属于图标 |

## 几何规范（以 1024 设计画布为基准）

坐标与尺寸均为画布比例；页片中心位于 `(0.5 ± page_dx, 0.5 ∓ page_dy)`，左页下移、右页上移。角度为 Pillow 视觉逆时针为正：左页 `+angle`，右页 `-angle`。

| 参数 | 常规档（> 24px） | 小尺寸档（≤ 24px） | 单色档（Android monochrome） | 托盘模板档（macOS tray template） |
| --- | --- | --- | --- | --- |
| 页片尺寸（宽 × 高） | 32% × 50% | 25% × 50% | 30% × 50% | 24% × 50% |
| 页片圆角半径 | 4.5% | 4.5% | 4.5% | 4.5% |
| 页片倾角 `angle` | 7° | 4° | 5° | 5° |
| 页片中心偏移 `page_dx` | 22.6% | 27.0% | 23.5% | 26.5% |
| 上下错落 `page_dy` | 2.4% | 2.0% | 2.2% | 2.2% |
| 圆日半径 `sun_r` | 8.7%（直径 17.4%） | 11.5%（直径 23%） | 6.5%（直径 13%） | 7.0%（直径 14%） |
| 圆日中心 | 画布中心 (50%, 50%) | (50%, 46.875%)（上移 3.125%，16px 约 0.5px） | 画布中心 (50%, 50%) | 画布中心 (50%, 50%) |
| 页片外接包围盒（宽 × 高） | 约 83.1% × 58.3% | 约 82.4% × 55.6% | 约 81.2% × 56.8% | 约 81.3% × 56.3% |
| 页缝宽度（中点，y=50%） | 约 13.5% | 约 28.9%（日心行约 29.4%，16px 约 4.70px） | 约 17.2%（缩放前）/ 单色档缩放后约 13.0% | 约 28.9%（缩放前）/ 缩放后约 30.6%（18px 约 5.51px） |
| 底板圆角半径 | 画布 22% | 画布 22% | 无底板（透明） | 无底板（透明） |

补充口径：

- **V 形页缝**：常规档页缝在页片底部约 6.4%、画布中线约 13.5%、页片顶部约 19.5%，向下收拢、向上打开；圆日被页片遮住两侧，只从页缝露出。
- **小尺寸档（16/24px）**：按 `size ≤ 24` 触发。页片 25% × 50%、偏移 27%，页缝中点约 28.9%、圆日所在行约 29.4%（16px 时约 4.70px 宽）；圆日直径 23%（16px 时约 3.68px、24px 时约 5.52px，均 ≥ 3px），日心上移 3.125% 画布（16px 约 0.50px、24px 约 0.75px），使 16px 的赭金从页缝中多露出圆弧，而不是只留一条暖色接缝。
- **单色档（Android monochrome）**：使用 `MONO` 几何（圆日半径 6.5%，页缝比圆日宽），圆日作为独立圆点浮在页缝中，不与被页片裁切的常规档混用。
- **托盘模板档（macOS tray template）**：使用独立的 `TRAY` 几何（页片 24% × 50%、偏移 26.5%、圆日半径 7.0%），页窗主体外接占画布 86%（缩放系数 86% / 81.3% ≈ 1.058）。18px 下圆日直径约 2.67px、页缝约 5.51px（圆日两侧各留约 1.42px 透明间隔），36px 下圆日约 5.33px、间隔约 2.84px，圆日与两页保持三块可辨；不使用 `MONO` 几何（18px 下 6.5% 圆日会与页片连成一块）。
- **缩小链路**：全部图形在 4096×4096（4× 画布）上绘制，再用 Pillow Lanczos 缩小到目标尺寸；RGBA 缩放经 `RGBa` 预乘空间再还原，避免透明边缘出现暗边。PNG 以 `optimize=True` 保存，无时间戳、无随机数。

## 各平台尺寸、密度与文件口径

文件名与槽位严格沿用各平台现有配置（`Contents.json`、`Runner.rc`、`gradle` 约定等），不重命名、不新增替换槽位。所有 PNG 命名小写下划线，按资源目录约定放置。

### Android（`apps/reader/android/app/src/main/res/`）

| 资源 | 目录 | mdpi | hdpi | xhdpi | xxhdpi | xxxhdpi | 格式/口径 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 传统启动器图标 | `mipmap-<密度>/ic_launcher.png` | 48 | 72 | 96 | 144 | 192 | RGBA 圆角方（圆角 22%），四角透明 |
| 圆形启动器图标 | `mipmap-<密度>/ic_launcher_round.png` | 48 | 72 | 96 | 144 | 192 | RGBA 圆形裁切，四角透明，主体缩放 0.86 留边 |
| 自适应前景 | `mipmap-<密度>/ic_launcher_foreground.png` | 108 | 162 | 216 | 324 | 432 | RGBA 透明底，主体居中，外接宽 62/108（约 62dp），高约 43.5dp，最远点约 33dp，位于 66dp 安全区口径内 |
| 自适应背景 | `mipmap-<密度>/ic_launcher_background.png` | 108 | 162 | 216 | 324 | 432 | RGB 满幅纯墨绿 `#2A5142` |
| 自适应单色 | `mipmap-<密度>/ic_launcher_monochrome.png` | 108 | 162 | 216 | 324 | 432 | RGBA 透明底，主体为纯白 `#FFFFFF` + alpha（使用单色/模板档几何） |
| 旧版启动图 | `drawable-<密度>/launch_image.png` | 128 | 192 | 256 | 384 | 512 | RGB 不透明，纸底 `#F8F7F3` 满幅 + 居中圆角页窗（圆角方边长 = 短边 58%，约 74dp），由 `launch_background.xml` 居中显示 |

- 自适应图标描述文件（XML）：`mipmap-anydpi-v26/ic_launcher.xml` 与 `mipmap-anydpi-v26/ic_launcher_round.xml`，内容为 `<adaptive-icon>`，`background`/`foreground`/`monochrome` 分别引用 `@mipmap/ic_launcher_background`、`@mipmap/ic_launcher_foreground`、`@mipmap/ic_launcher_monochrome`。两文件内容一致（`monochrome` 属性由 Android 13+ 使用）。
- 自适应画布 108dp、中央可见区 72dp、安全区 66dp；前景与单色主体外接包围盒 62dp，居中于画布，水平两侧各留 23dp 余量，页片圆角最远点约 33dp。
- 旧版启动图资源名 `@drawable/launch_image`（按密度分目录），XML 引用与 Android 12+ 启动屏属性由同分支平台配置任务接入；视觉审阅修复已在 `values-v31/styles.xml` 与 `values-night-v31/styles.xml` 的 LaunchTheme 补 `android:windowSplashScreenIconBackgroundColor="#2A5142"`（墨绿图标衬底，恢复米白书页/赭金圆日与窗口米白底的对比）。本目录不改任何 XML 配置（除上述两个 adaptive 描述文件与两处 v31 启动屏属性）。

### iOS（`apps/reader/ios/Runner/Assets.xcassets/`）

`AppIcon.appiconset/` 共 15 张，按现有 `Contents.json` 槽位文件名与像素尺寸生成。全部为 **RGB 不透明满幅方形**（无 alpha 通道），由系统裁圆角；不使用透明角。

| 槽位 | 文件名 | 像素 |
| --- | --- | --- |
| 20pt @1x | `Icon-App-20x20@1x.png` | 20×20 |
| 20pt @2x | `Icon-App-20x20@2x.png` | 40×40 |
| 20pt @3x | `Icon-App-20x20@3x.png` | 60×60 |
| 29pt @1x | `Icon-App-29x29@1x.png` | 29×29 |
| 29pt @2x | `Icon-App-29x29@2x.png` | 58×58 |
| 29pt @3x | `Icon-App-29x29@3x.png` | 87×87 |
| 40pt @1x | `Icon-App-40x40@1x.png` | 40×40 |
| 40pt @2x | `Icon-App-40x40@2x.png` | 80×80 |
| 40pt @3x | `Icon-App-40x40@3x.png` | 120×120 |
| 60pt @2x | `Icon-App-60x60@2x.png` | 120×120 |
| 60pt @3x | `Icon-App-60x60@3x.png` | 180×180 |
| 76pt @1x | `Icon-App-76x76@1x.png` | 76×76 |
| 76pt @2x | `Icon-App-76x76@2x.png` | 152×152 |
| 83.5pt @2x | `Icon-App-83.5x83.5@2x.png` | 167×167 |
| 1024pt @1x | `Icon-App-1024x1024@1x.png` | 1024×1024 |

`LaunchImage.imageset/` 共 3 张，替换原 1×1 占位，全部 **RGB 不透明**，纸底 `#F8F7F3` 满幅 + 居中圆角页窗（圆角方边长 = 短边 58%）。`Contents.json` 未声明像素尺寸，画面尺寸依据 `LaunchScreen.storyboard:35` 的 `<image name="LaunchImage" width="168" height="185"/>` 与 `contentMode="center"` 定为；`LaunchScreen.storyboard:22` 的窗口背景色已由纯白改为 `#F8F7F3`（sRGB 248/255、247/255、243/255），与 LaunchImage 纸底一致，避免启动时出现浅色矩形边界（布局与 LaunchImage 引用未改）：

| 文件 | 像素 |
| --- | --- |
| `LaunchImage.png` | 168×185 |
| `LaunchImage@2x.png` | 336×370 |
| `LaunchImage@3x.png` | 504×555 |

### macOS（`apps/reader/macos/Runner/Assets.xcassets/AppIcon.appiconset/`）

7 张，全部 **RGBA**。圆角方占画布 80%（四边各 10% 透明外边距），圆角半径为圆角方边长的 22%（即画布 17.6%）；页窗主体相对画布缩放 0.80，即页片外接宽度约为圆角方宽度的 83%、高度约 58%。

| 文件 | 像素 |
| --- | --- |
| `app_icon_16.png` | 16×16 |
| `app_icon_32.png` | 32×32 |
| `app_icon_64.png` | 64×64 |
| `app_icon_128.png` | 128×128 |
| `app_icon_256.png` | 256×256 |
| `app_icon_512.png` | 512×512 |
| `app_icon_1024.png` | 1024×1024 |

小尺寸档规则同样适用：16×16 使用小尺寸档几何，32px 及以上使用常规档。

### Windows（`apps/reader/windows/runner/resources/app_icon.ico`）

- ICO 含 4 帧：**16、32、48、256**（RGBA 圆角方，透明角，各帧独立渲染后写入，帧内容为 PNG 压缩）。
- 16px 使用小尺寸档几何，32/48/256 使用常规档。
- 占位图标原 sha256 为 `c098d3fc85cacff98b8e69811b48e9f0d852fcee278132d794411d978869cbf8`；本版（2026-12-31，含小尺寸档几何调整）为 `8c1ff30c58befe167795c19c200801ad6b21dc0f08c64c47eb52e6b8763d483a`，`--check` 会校验不等于占位值。

### Linux

| 文件 | 尺寸 | 格式 | 说明 |
| --- | --- | --- | --- |
| `apps/reader/linux/runner/resources/app_icon.png` | 256×256 | RGBA 圆角方 | 运行器窗口图标（`CMakeLists.txt`/`my_application.cc` 接线由平台配置任务负责，本任务只交付文件） |
| `docs/design/app-icon/exports/linux/icon-48.png` | 48×48 | RGBA 圆角方 | hicolor 安装源（48px） |
| `docs/design/app-icon/exports/linux/icon-128.png` | 128×128 | RGBA 圆角方 | hicolor 安装源（128px） |
| `docs/design/app-icon/exports/linux/icon-256.png` | 256×256 | RGBA 圆角方 | hicolor 安装源（256px） |

`exports/linux/` 三张与 `app_icon.png` 为同一常规档圆角图标的不同尺寸，供 Linux hicolor 安装规则引用（安装路径与 `.desktop` 的 `Icon=` 由平台配置任务决定，使用应用 ID，不改变应用标识）。

### 母版与预览

| 文件 | 尺寸/格式 | 说明 |
| --- | --- | --- |
| `docs/design/app-icon/master-1024.png` | 1024×1024 RGBA | 圆角方母版（圆角 22%，四角透明），由 4096 画布 Lanczos 缩小 |
| `docs/design/app-icon/preview/preview-sizes.png` | 1312×1140 RGB | 人工审阅用：上半浅底 `#F3F1EC`、下半深底 `#1E2422`；16/24/32/48/64/128/256/512 自左至右底对齐排列，下方标注像素尺寸 |

预览图布局由脚本固定：左右内边距 32px、图标间距 24px、面板顶部留白 24px、底部标签区 34px；标签字体为 Pillow 默认字体（16px），仅用于预览，不进入任何图标资源。

### 托盘资源（`docs/design/app-icon/tray/`）

| 文件 | 尺寸/帧 | 格式 | 说明 |
| --- | --- | --- | --- |
| `tray-windows.ico` | 16、32 | RGBA | 彩色圆角图标；16px 用小尺寸档，32px 用常规档 |
| `tray-macos-template.png` | 18×18 | RGBA（黑 + alpha） | macOS 菜单栏 template 图（@1x，18pt）；纯黑 `#000000` 主体 + 透明底，使用独立的托盘模板档几何（`TRAY`：页片 24% × 50%、偏移 26.5%、圆日半径 7.0%），页窗主体外接占画布 86%；18px 圆日直径约 2.67px、两侧各留约 1.42px 透明间隔 |
| `tray-macos-template@2x.png` | 36×36 | RGBA（黑 + alpha） | 同上 @2x |
| `tray-linux.png` | 32×32 | RGBA 圆角方 | Linux 托盘彩色图标（常规档） |

## 安全区与裁切口径

- **Android adaptive**：108dp 画布，中央 72dp 为可见区，66dp 为安全区（半径 33dp）。前景/单色主体外接宽度 62dp、高度约 43.5dp，居中对齐，最远点约 33dp，满足 66dp 安全区口径；`background` 满幅，可被系统遮罩任意裁切。
- **Android 传统图标**：48dp 基准圆角方（圆角 22%）或圆形裁切；圆形版主体缩放 0.86，页片外接宽度约 71% 画布、最远点约 38% 半径，圆内留白充足，不被圆形裁切吃掉。
- **Android 旧版启动图**：纸底满幅，居中圆角页窗占短边 58%（约 74dp），由 `launch_background.xml` 居中；不同密度按 128dp 基准等比（128/192/256/384/512）。
- **iOS**：图标满幅方形不留透明边距，系统自行裁圆角；小尺寸（20px）使用小尺寸档。LaunchImage 纸底满幅，主体居中（短边 58%），与 `LaunchScreen.storyboard` 的 `contentMode="center"`、`168×185pt` 对齐。
- **macOS**：圆角方占画布 80%，四边 10% 透明外边距；圆角半径 = 圆角方边长 22%；主体缩放 0.80，完全位于圆角方内部。
- **Windows / Linux 托盘与图标**：透明圆角方；16px 用小尺寸档，24px 及以上用常规档（小尺寸档阈值为 `≤ 24`）。
- **单色层**：Android `ic_launcher_monochrome` 与 macOS 托盘模板均为透明底 + 单一实色（白/黑）+ alpha，作为遮罩/模板使用，不包含墨绿底与页片/圆日的色彩差异；圆日作为独立圆点可辨。

## 生成与校验

环境：Python 3.12（已验证 3.12.10）+ Pillow（已验证 13.0.0），仅使用标准库，无需联网、无需外部素材或字体。脚本路径：[`scripts/generate_app_icons.py`](../../../scripts/generate_app_icons.py)。

```bash
# 生成/覆盖全部资源（66 张图像 + 2 个 adaptive XML，共 68 个文件）
python scripts/generate_app_icons.py

# 校验全部资源并打印各档尺寸清单；通过 exit 0，失败 exit 1
python scripts/generate_app_icons.py --check
```

`--check` 校验项：全部产物存在且非空；PNG 尺寸、模式与各平台口径一致；不存在 1×1 占位；Windows `app_icon.ico` 含 16/32/48/256 帧且 sha256 不等于占位值；iOS 1024 AppIcon 为 RGB 无 alpha；Android adaptive 三件在 108/162/216/324/432 五档齐全、`mipmap-anydpi-v26/ic_launcher.xml` 与 `ic_launcher_round.xml` 含 `background`/`foreground`/`monochrome` 三个 `@mipmap/ic_launcher_*` 引用；`ic_launcher_round.png` 五档存在；托盘与导出资源尺寸/透明度/单色口径符合本规范；几何守卫按 `SMALL`/`TRAY` 参数派生校验小尺寸档与托盘模板档像素指标（16px 圆日直径 22–24% 画布且 ≥3px、日心行页缝 4.5–5px、日心上移约 0.5px；18px 托盘圆日 2.5–3px、圆日两侧各 ≥1px 透明间隔；36px 两侧各 ≥2px）；小尺寸图标（`min(宽,高) ≤ 24`）的圆日中心色校验取中心 3×3 邻域内任一不透明像素（因日心上移与缩小，正中心像素可能落在暖色抗锯齿边缘）。通过时在清单前打印一行 `GEOM ...` 指标摘要，再逐项输出 `OK <路径> <宽>x<高> <模式>`（行首两格缩进；ICO 列出帧与 sha256），最后一行输出 `[check] PASS: 68 assets verified (...)`（末尾含 `small-tier/tray geometry within spec`）。

确定性：绘制为 4× 超采样 + 固定几何常量 + Lanczos 缩小，PNG 无时间戳、无随机数据；同一环境下连续两次生成的全部 68 个文件逐字节一致（2026-12-31 已验证逐文件 sha256 相同，`git status --porcelain` 与 `git diff` 不变）。

## 托盘资源接入说明（仅资源，不接代码）

本分支只交付托盘图标资源，**不新增托盘功能、不接入任何托盘库（如 tray_manager 等）、不新增依赖、不改应用源码**。后续若接入托盘，按以下口径使用：

- **Windows**：使用 `docs/design/app-icon/tray/tray-windows.ico`（16/32 两帧），由托盘 API 选择合适尺寸；16px 帧为宽页缝/大圆日的小尺寸档，32px 为常规档。
- **macOS**：使用 `tray-macos-template.png`（18pt）与 `tray-macos-template@2x.png`（36pt），必须作为 **template image** 渲染（`NSImage.isTemplate = true` 或等效设置），由系统随菜单栏明暗自动反色；像素为纯黑 `#000000` + alpha，不要当作彩色图标直接使用。
- **Linux**：使用 `tray-linux.png`（32×32 RGBA 圆角彩色图标）。
- **Linux 应用图标/桌面入口**：`apps/reader/linux/runner/resources/app_icon.png`（256）与 `docs/design/app-icon/exports/linux/icon-{48,128,256}.png` 供 hicolor 安装与 `.desktop` 引用；具体安装规则、`Icon=` 与应用名配置由同分支平台配置任务修改，本目录只提供文件。
- 若未来引入托盘依赖，须先核对许可并登记 `THIRD_PARTY_NOTICES.md`，并补齐多平台验证；本分支不做该事项。

## 预览图说明

[`preview/preview-sizes.png`](preview/preview-sizes.png) 供人工审阅各尺寸在浅色/深色背景下的可读性：

- 上半幅浅底 `#F3F1EC`，下半幅深底 `#1E2422`，各 570px 高，总尺寸 1312×1140（RGB）。
- 图标按 16、24、32、48、64、128、256、512 自左至右底对齐排布，下方标注对应像素尺寸。
- 16/24px 为小尺寸档（页片 25% × 50%、偏移 27%，日心行页缝约 29.4%，圆日直径 23%、日心上移 3.125%：16px 时圆日直径约 3.68px、页缝约 4.70px、上移约 0.50px；24px 时约 5.52px / 7.05px / 0.75px）；32px 及以上为常规档。审阅时重点确认：16px 仍能辨认「两片页 + 中间金色圆弧」、256/512 页缝与圆日边缘干净无暗边、深浅背景均清晰。
- 预览图仅用于审阅，不属于运行时资源；每次运行生成脚本会一并刷新。

## 边界与不做事项

- 不修改 `docs/design/modu-ui-handoff/` 历史稿正文与 `docs/design/interaction-design.md`；本需求是独立的 `app-icon` 设计规范，与历史稿互不覆盖。
- 不引入外部素材、字体、SVG 栅格化工具、`flutter_launcher_icons` 或任何新依赖；图标全部由脚本以纯色几何绘制。
- 不改应用标识（`dev.example.legado_cross`、Apple Bundle ID、Linux `APPLICATION_ID`、Windows `BINARY_NAME` 与包名）；显示名统一为「映想」由同分支显示名任务完成，本规范只描述图标。
- 不改 `AndroidManifest.xml`、`Info.plist`、`launch_background.xml`、`Runner.rc`、`main.cpp`、`my_application.cc`、`CMakeLists.txt`、`lib/**`、`test/**`、`pubspec.yaml`；仅 `values-v31/styles.xml`、`values-night-v31/styles.xml` 的 `windowSplashScreenIconBackgroundColor` 与 `LaunchScreen.storyboard` 的窗口背景色随本规范同步。平台引用与显示名改动属于同分支其他任务。

# 第三方声明（THIRD_PARTY_NOTICES）

本文件只列出**实际引入**的第三方依赖与素材。仅作参考的项目（如上游 Legado、LegadoTeam api）不是依赖，不在此列。

## 运行时/开发依赖（来自 Flutter 模板，`apps/reader/pubspec.yaml`）

| 名称 | 版本约束 | 用途 | 许可 |
|---|---|---|---|
| Flutter SDK | 3.50.1 | 应用框架 | BSD-3-Clause |
| material_ui | ^1.1.0 | Material 组件库（Flutter 模板默认） | BSD-3-Clause |
| cupertino_icons | ^1.0.8 | iOS 风格图标字体 | MIT |
| crypto | ^3.0.6（解析 3.0.8） | SHA-256 校验（runtime 下载与解包文件校验、令牌比较）——Wave 7 起提升为直接依赖（此前为传递依赖） | BSD-3-Clause |
| flutter_lints | ^6.0.0 | 静态检查规则（开发依赖） | BSD-3-Clause |
| flutter_test | SDK | 测试框架（开发依赖） | BSD-3-Clause |

> 传递依赖（pubspec.lock 解析）：async、boolean_selector、characters、clock、collection、cupertino_ui、fake_async、flutter_localizations、intl、leak_tracker、leak_tracker_flutter_testing、leak_tracker_testing、lints、listen、matcher、material_color_utilities、meta、path、sky_engine、source_span、stack_trace、stream_channel、string_scanner、term_glyph、test_api、vector_math、vm_service。
> 这些包分别遵循 BSD-3-Clause / MIT / Apache-2.0 等宽松许可，具体以各包 pub.dev 页面与 LICENSE 为准。

## 书源引擎纯 Dart 依赖（Wave 3，`apps/reader/pubspec.yaml`）

| 名称 | 解析版本 | 用途 | 许可 |
|---|---|---|---|
| html | 0.15.8 | HTML 解析（XPath/CSS 选择器求值） | MIT |
| xml | 7.2.0 | XML 解析（XPath 求值） | MIT |
| charset | 2.0.1 | 字符集识别与解码 | Apache-2.0 |

> 传递依赖（pubspec.lock 解析，均为宽松许可，已核对各包 LICENSE 文件）：
> - csslib 1.0.2（html 依赖）：BSD-3-Clause
> - petitparser 7.3.0（xml 依赖）：MIT

## 书源引擎 JS 运行时依赖（js_interpreter，已 vendored 到 `apps/reader/third_party/js_interpreter`）

| 名称 | 解析版本 | 用途 | 许可 |
|---|---|---|---|
| js_interpreter | 0.0.5（上游 pub.dev 版本；本仓库改用 **vendored 补丁版**——`apps/reader/pubspec.yaml:47` 仍声明 `js_interpreter: ^0.0.5`，经 `dependency_overrides`（`apps/reader/pubspec.yaml:67-71`）指向 `apps/reader/third_party/js_interpreter`） | 纯 Dart JavaScript 解释器，作为 `JsInterpreterEvaluator` 的 JS 词法/语法/执行内核（书源 `@js:` / `<js>` / `{{}}` / `jsLib` 等脚本求值） | MIT（`Copyright (c) 2026 Moustapha Kodjo Amadou`） |

- 来源与出处：pub.dev https://pub.dev/packages/js_interpreter ，上游 GitHub https://github.com/kodjodevf/js_interpreter 。许可全文随 vendored 目录原样保留在 `apps/reader/third_party/js_interpreter/LICENSE`（MIT 条文与本仓库根 `LICENSE` 相同，版权人不同）。
- **本地修改声明（MIT 允许修改）**：本仓库把上游 0.0.5 复制到 `apps/reader/third_party/js_interpreter`（47 个文件，LICENSE / README / CHANGELOG 原样保留）并修改 `lib/src/lexer/lexer.dart` 与 `lib/src/parser/parser.dart`，使上下文关键字 `as` 可作普通标识符（`var as = {...}`、`as.size()`、`o.as`），同时保持 `import` / `export` 语句中 `as` 的原语义；其余文件为上游原样。`apps/reader/analysis_options.yaml:20-22` 把 `third_party/**` 排除在本项目 lint 之外。
- 登记说明：`js_interpreter` 长期为直接依赖但未在本文件登记（既有缺口，见 `docs/licensing.md` 第 7 节），本次随 vendored 补丁一并补登；`apps/reader/pubspec.lock` 的解析条目随 vendored 路径更新。

## 阅读器本地存储依赖（Wave 4，`apps/reader/pubspec.yaml`）

| 名称 | 解析版本 | 用途 | 许可 |
|---|---|---|---|
| path_provider | 2.1.7 | 定位应用文档/缓存目录（书架、进度、样式、章节缓存持久化；插件不可用时回退内存存储） | BSD-3-Clause |

> 传递依赖（pubspec.lock 解析，均为相对 Wave 3 新增项；已逐个核对 pub cache 中各包 LICENSE 文件）：
> - path_provider 平台实现：path_provider_android 2.3.2、path_provider_foundation 2.6.1、path_provider_linux 2.2.3、path_provider_windows 2.3.1、path_provider_platform_interface 2.1.3 —— BSD-3-Clause
> - 插件平台/工具链传递依赖：platform 3.2.0、plugin_platform_interface 2.1.8、xdg_directories 1.1.0、ffi 2.2.0、objective_c 9.6.4、jni 1.3.0、jni_flutter 1.1.1、jni_util 1.0.1、hooks 2.2.0、code_assets 2.2.0、record_use 1.1.1、package_config 3.0.0、pub_semver 2.2.1、args 2.7.0、cli_util 0.6.2、logging 1.3.0 —— BSD-3-Clause（crypto 3.0.8 同属 BSD-3-Clause，Wave 7 起已提升为直接依赖，见上表）
> - yaml 3.1.4（工具链传递依赖）—— MIT

## 系统文件选择依赖（file_picker，`apps/reader/pubspec.yaml`）

| 名称 | 解析版本 | 用途 | 许可 |
|---|---|---|---|
| file_picker | 13.4.1（pubspec 精确锁定） | 添加书源时调用系统文件选择器从本地选择文件（单一直接依赖）；插件另提供 `saveFile` 保存对话框接口（平台接口定义见 pub cache `file_picker_platform_interface-4.5.0/lib/src/file_picker_platform_interface.dart:212`），五端代码支持、运行待验证（macOS 受当前 read-only entitlements 阻断；HarmonyOS 无适配） | MIT |

> 平台声明（读 pub cache `file_picker-13.4.1/pubspec.yaml:39-51` 的 `flutter.plugin.platforms`）：android、ios、linux、macos、web、windows；**未声明 ohos**（HarmonyOS 无适配）。`path_provider` 2.1.7（`path_provider-2.1.7/pubspec.yaml:12-22`）声明 android、ios、linux、macos、windows，同样**无 ohos**。
> 传递依赖（pubspec.lock 解析，均为相对上一节新增项；已逐个核对 pub cache 中各包 LICENSE 文件）：
> - file_picker 平台实现（`apps/reader/pubspec.lock:4-11,156-195,668-675` 解析版本）：file_picker_platform_interface 4.5.0、android_file_picker 2.4.1、file_picker_darwin 2.7.1、file_picker_linux 2.1.0、windows_file_picker 2.2.0、file_picker_web 4.4.0 —— MIT（Copyright (c) 2018 Miguel Ruivo）
> - cross_file 0.3.5+5 —— BSD-3-Clause（Copyright 2013 The Flutter Authors）
> - win32 6.4.0、ffi_leak_tracker 0.1.2 —— BSD-3-Clause（Copyright (c) 2024 / 2026, Halil Durmus；windows_file_picker 经 win32 引入，win32 再引入 ffi_leak_tracker）
> - web 1.1.2 —— BSD-3-Clause（Copyright 2023, the Dart project authors；file_picker_web 引入）
> - flutter_web_plugins 0.0.0（Flutter SDK 内置，file_picker_web 引入）—— BSD-3-Clause
> - dbus 0.8.1（file_picker_linux 引入，仅 Linux 代码使用）—— **Mozilla Public License 2.0（MPL-2.0，弱著佐权/文件级 copyleft，非 GPL/AGPL/LGPL）**；源码原样未改，仅随 Linux 桌面构建编译；该版源码可从 https://pub.dev/api/archives/dbus-0.8.1.tar.gz 获得，上游 https://github.com/canonical/dbus.dart 。其 NOTICES.Z 可能含跨平台许可文本，不等于编译进对应平台代码。对外分发含 Linux 的二进制时需履行 MPL-2.0 对受覆盖源码的提供义务
> - 许可核查结论：直接依赖 file_picker 为 MIT；其 Dart 传递闭包未发现 GPL/AGPL/LGPL；唯一弱著佐权为 dbus 0.8.1（MPL-2.0，Linux 专用，已登记如上；分发含 Linux 的二进制须履行 MPL-2.0 义务）。

> 随产物编译的平台实现细节（与其它 AndroidX 条目同口径，非 Flutter 包）：
> - `android_file_picker` 2.4.1 的 `android/build.gradle.kts:90-94` 以 `implementation`（进 APK）声明 `androidx.core:core:1.18.0`、`androidx.core:core-ktx:1.18.0`、`androidx.annotation:annotation:1.11.0`、`androidx.lifecycle:lifecycle-runtime:2.10.0`（AndroidX，来源 Google Maven `https://dl.google.com/dl/android/maven2/`）；各包许可**预期 Apache-2.0，本机未查到/未逐条核对许可文本，标未证实**；本项目未单独归档 AndroidX 的 NOTICE 文本。同一文件 `:96-101` 的 `junit:junit:4.13.2`、`org.json:json:20260814`、`org.mockito:mockito-core:5.25.0` 仅 `testImplementation`，不进 APK。

## 内嵌 dsh Web UI 的 WebView 渲染依赖（`apps/reader/pubspec.yaml`）

用于在 App 内嵌渲染 dsh 官方 Web UI：Android/iOS/macOS 走 Flutter 官方 `webview_flutter`，Windows 走 `webview_windows`（WebView2）。Android 端官方网页资源（`@deepseek-ai/dsh-web`、`@deepseek-ai/dsh-web-app`、`@deepseek-ai/dsh-web-frontend` 等官方 npm 包内的 HTML/JS 静态文件）与 SDK 同源、按第 6 节受控安装，不镜像、不重打包、不改写上游文件；系统 WebView 仍由操作系统提供并更新，本仓库不随包分发。

| 名称 | 解析版本 | 用途 | 许可 |
|---|---|---|---|
| webview_flutter | 4.14.1（pubspec 约束 `^4.14.1`） | 内嵌 dsh Web UI 渲染的官方 Flutter WebView 插件；Android 由系统 `android.webkit.WebView` 承载，iOS/macOS 由系统 `WKWebView` 承载 | BSD-3-Clause（Copyright 2013 The Flutter Authors） |
| webview_windows | 0.4.0（pubspec 约束 `^0.4.0`） | Windows 平台内嵌 dsh Web UI 渲染（基于 Microsoft Edge WebView2） | BSD-3-Clause（Copyright (c) 2021 Niklas Schulze） |

> 传递依赖（pubspec.lock 解析，已逐个核对 pub cache 中各包 LICENSE 文件）：
> - webview_flutter 默认平台实现：webview_flutter_android 4.14.1（Android）、webview_flutter_wkwebview 3.27.2（iOS/macOS）—— BSD-3-Clause（Copyright 2013 The Flutter Authors）
> - webview_flutter_platform_interface 2.15.1（webview_flutter 及其两个平台实现共用）—— BSD-3-Clause（Copyright 2013 The Flutter Authors）
> - webview_windows 0.4.0 无第三方 Dart 传递依赖（其 pubspec 仅依赖 Flutter SDK）

> 随产物编译的平台实现细节（与上文 `androidx.core:core` 条目同口径，非 Flutter 包）：
> - `webview_flutter_android` 4.14.1 的 `android/build.gradle.kts` 声明 `implementation("androidx.annotation:annotation:1.10.0")` 与 `implementation("androidx.webkit:webkit:1.15.0")`（AndroidX，来源 Google Maven `https://dl.google.com/dl/android/maven2/`，Apache-2.0；`junit`、`mockito`、`androidx.test` 仅 `testImplementation`，不进 APK）。本项目未单独归档 AndroidX 的 NOTICE 文本。
> - `webview_windows` 0.4.0 在构建期由 `windows/CMakeLists.txt` 经 NuGet 拉取 `Microsoft.Windows.ImplementationLibrary` 1.0.220914.1（WIL，MIT）与 `Microsoft.Web.WebView2` 1.0.1210.39（WebView2 SDK，按其自带 Microsoft 许可条款，**未逐条法务核对**）用于编译链接；这些 NuGet 包不在本仓库源码中，也不由本项目再分发。

> 平台外部组件（**不随本仓库或安装包分发，本仓库不打包、不镜像、不重分发**）：Windows 端 `webview_windows` 依赖系统已安装的 **Microsoft Edge WebView2 Runtime**（Microsoft 专有许可，非开源许可；插件 README 要求 Windows 10 1809+，并需在初始化前调用 `getWebViewVersion()` 判断，返回 null 时应引导用户从 Microsoft 官方页面 https://developer.microsoft.com/en-us/microsoft-edge/webview2/ 安装）。Android 端使用系统 WebView、iOS/macOS 端使用系统 `WKWebView`，均由操作系统与系统更新提供，同样不随包分发。

## 统一 Dart 书源验证 WebView 依赖（flutter_inappwebview，`apps/reader/pubspec.yaml`）

用于统一 Android/iOS/macOS/Windows 的 Dart 书源验证宿主（内嵌 WebView + CookieManager）。来源：pub.dev https://pub.dev/packages/flutter_inappwebview ，上游 GitHub https://github.com/pichillilorenzo/flutter_inappwebview 。许可全文为 Apache License 2.0（https://www.apache.org/licenses/LICENSE-2.0 ），各包 pub cache `LICENSE` 附录版权行均为 `Copyright 2023 Lorenzo Pichilli`。

| 名称 | 解析版本 | 用途 | 许可 |
|---|---|---|---|
| flutter_inappwebview | 6.1.5（pubspec 精确锁定 `6.1.5`） | 统一 Dart 书源验证宿主（Android/iOS/macOS/Windows 内嵌 WebView + CookieManager） | Apache-2.0（Copyright 2023 Lorenzo Pichilli） |

> 传递依赖（pubspec.lock 解析，已逐个核对 pub cache 中各包 LICENSE 文件：均为 Apache License 2.0 全文，附录版权行为 `Copyright 2023 Lorenzo Pichilli`）：
> - flutter_inappwebview 平台实现：flutter_inappwebview_android 1.1.3、flutter_inappwebview_ios 1.1.2、flutter_inappwebview_macos 1.1.2、flutter_inappwebview_windows 0.6.0、flutter_inappwebview_web 1.1.2 —— Apache-2.0
> - 公共接口与注解：flutter_inappwebview_platform_interface 1.3.0+1、flutter_inappwebview_internal_annotations 1.3.0 —— Apache-2.0
> - 上述包引用的 `plugin_platform_interface` 2.1.8、`web` 1.1.2 与 `flutter_web_plugins` 0.0.0（Flutter SDK 内置）均已在「系统文件选择依赖」一节登记（`web` 1.1.2 同时由 `flutter_inappwebview_web` 引入，许可同前），无其它新增第三方 Dart 包

> 随产物编译的平台实现细节（与上文 `webview_flutter_android` 条目同口径，非 Flutter 包）：
> - `flutter_inappwebview_android` 1.1.3 的 `android/build.gradle` 以 `implementation`（进 APK）声明 `androidx.webkit:webkit:1.12.0`、`androidx.browser:browser:1.8.0`、`androidx.appcompat:appcompat:1.6.1`、`androidx.swiperefreshlayout:swiperefreshlayout:1.1.0`（AndroidX，来源 Google Maven `https://dl.google.com/dl/android/maven2/`，Apache-2.0）；本项目未单独归档 AndroidX 的 NOTICE 文本。
> - `flutter_inappwebview_windows` 0.6.0 的 `windows/CMakeLists.txt` 在构建期经 NuGet 拉取 `Microsoft.Windows.ImplementationLibrary` 1.0.231216.1（WIL，MIT）、`Microsoft.Web.WebView2` 1.0.2792.45（WebView2 SDK，按其自带 Microsoft 许可条款）与 `nlohmann.json` 3.11.2（MIT，JSON for Modern C++）用于编译链接；这些 NuGet 包不在本仓库源码中，也不由本项目再分发。
> - `flutter_inappwebview_ios` 1.1.2 与 `flutter_inappwebview_macos` 1.1.2 的 podspec 声明 CocoaPods 依赖 `OrderedSet ~>6.0.3`（构建期拉取）；本机无 CocoaPods 缓存，其许可**未在本地核实**。以上均**未逐条法务核对，不构成合规保证**。

> 平台外部组件（**不随本仓库或安装包分发**）：Windows 端 `flutter_inappwebview_windows` 依赖系统已安装的 **Microsoft Edge WebView2 Runtime**（Microsoft 专有许可，非开源许可）；Android 端使用系统 WebView、iOS/macOS 端使用系统 `WKWebView`，与上一节口径一致，均由操作系统与系统更新提供，不随包分发。

## 系统语音朗读依赖（flutter_tts，`apps/reader/pubspec.yaml`）

用于系统 TTS 多音色朗读（真实系统语音）：Android 走系统 `android.speech.tts.TextToSpeech`，iOS/macOS 走系统 `AVSpeechSynthesizer`，Windows 走 SAPI / WinRT `Windows.Media.SpeechSynthesis.SpeechSynthesizer`，Web 走浏览器 `SpeechSynthesis`。来源：pub.dev https://pub.dev/packages/flutter_tts ，上游 GitHub https://github.com/dlutton/flutter_tts 。许可全文为 MIT License（`Copyright (c) 2018 Daniel Lutton`）。

| 名称 | 解析版本 | 用途 | 许可 |
|---|---|---|---|
| flutter_tts | 4.2.5（pubspec 约束 `^4.2.5`） | 系统 TTS 多音色朗读插件（Android/iOS/macOS/Windows/Web） | MIT（Copyright (c) 2018 Daniel Lutton） |

> 平台支持（读 pub cache `flutter_tts-4.2.5/pubspec.yaml` 的 `flutter.plugin.platforms` 与 README）：Android、iOS、macOS、Windows（win32/uwp）、Web；**无 Linux 实现**（`plugin.platforms` 未声明 `linux`，Linux 桌面构建不包含该插件）。
> 传递依赖（pubspec.lock 解析）：flutter_tts 4.2.5 仅依赖 Flutter SDK 的 `flutter` 与 `flutter_web_plugins`（0.0.0，SDK 内置，已在「系统文件选择依赖」一节登记），**无其它新增第三方 Dart 包**。

> 随产物编译的平台实现细节（非 Flutter 包）：
> - `flutter_tts` 4.2.5 的 Android 实现（`android/src/main/kotlin/com/eyedeadevelopment/fluttertts/FlutterTtsPlugin.kt`）其 `android/build.gradle` 仅以 `implementation` 声明 `org.jetbrains.kotlin:kotlin-stdlib:2.2.20`（Kotlin 标准库，Apache-2.0），不引入其它第三方 Android 库；插件声明 `minSdkVersion 24`。
> - `flutter_tts` 4.2.5 的 Windows 实现在构建期由 `windows/CMakeLists.txt` 经 NuGet 拉取 `Microsoft.Windows.CppWinRT` 2.0.210503.1（微软 C++/WinRT 头文件，MIT）用于编译链接；该 NuGet 包不在本仓库源码中，也不由本项目再分发。
> - iOS/macOS 的 podspec 仅依赖 `Flutter`，无额外 CocoaPods 依赖。

> 平台外部组件（**不随本仓库或安装包分发**）：Android 端使用系统已安装的 TTS 引擎（用户可在系统设置中安装/切换，部分语音需要网络）；iOS/macOS 端使用系统 `AVSpeechSynthesizer` 与系统语音；Windows 端使用系统 SAPI/OneCore 语音；Web 端使用浏览器 `SpeechSynthesis` API。以上均由操作系统/浏览器提供，不随包分发。Android 11+ 使用系统 TTS 需在 `AndroidManifest.xml` 的 `<queries>` 声明 `android.intent.action.TTS_SERVICE`（插件 README 要求；本仓库 `apps/reader/android/app/src/main/AndroidManifest.xml` 的 `<queries>` 已加入该声明）。

## Android 应用内更新安装依赖（androidx.core:core，`apps/reader/android`）

| 名称 | 声明版本 | 用途 | 许可 |
|---|---|---|---|
| androidx.core:core | 1.13.1（Gradle 显式声明；依赖协调可能解析为更高的版本，未以构建产物固定声明前的实际解析版本） | 应用内更新时通过其 FileProvider 向 Android 系统安装器临时只读共享已校验的新版 APK | Apache-2.0 |

> 来源与出处：AndroidX（Google Maven `https://dl.google.com/dl/android/maven2/androidx/core/core/`；源码 https://android.googlesource.com/platform/frameworks/support；发布说明 https://developer.android.com/jetpack/androidx/releases/core）。许可全文 Apache License 2.0：https://www.apache.org/licenses/LICENSE-2.0 。上表版本为 Gradle 声明版本，未记录本次构建的实际解析版本。

## Android 单 APK 内置组件（随 APK 分发，Wave 7 起）

Android 单 APK 已改用 `digidem/nodejs-mobile` 内置 Node 运行时；下列二进制与许可证随 APK 分发，不是"不随包分发"组件。旧伴侣路径（用户自装 Termux + proot-distro Ubuntu）与内置 PRoot 实验仅作为历史，不包含在本 APK 中。

| 名称 | 版本 | 来源 | 许可 | 说明 |
|---|---|---|---|---|
| digidem/nodejs-mobile | v24.24.0-0（Node.js 24.24.0） | GitHub 发行包 `nodejs-mobile-android-24.24.0-0.zip`（78,653,788 B，sha256 `8d563b4b51c3308a5ae97553294c890725b0bd71d7a2d24a2ba77d74115dbbc7`） | Node.js 主许可为 MIT 式；随包 LICENSE 同时列出四十余个第三方组件（含 Apache-2.0 的 `swc`、`OpenSSL` 及 ICU、libuv、V8、zlib、nghttp2 等），**并非全部 MIT** | 构建脚本提取 `libnode.so`（默认请求 arm64-v8a、x86_64，发行包实际含 armeabi-v7a 时一并纳入）放入 `nativeLibraryDir`；上游 LICENSE 全文随 APK 置于 `assets/embedded_node/nodejs-mobile-LICENSE.txt` |
| liblegado_node.so | 与 App 同版本 | 本项目 `scripts/dsh/android_node/build_android_node.py` 中的 CLI 入口（MIT） | MIT（本项目自有代码） | Android NDK clang++ 编译的 PIE 入口，常规路径直接调用 `node::Start(argc, argv)`；另含短时固定入口：仅当 argv 恰为 `--legado-lock-fd`（argc == 2）时，对继承的 fd 3 做常规文件确认与 `flock(LOCK_EX \| LOCK_NB)` 非阻塞独占文件互斥后立即返回（成功 0、被占用 1、其余错误 2），不执行 shell、不是第二个常驻会话；链接 `libnode.so` 与 `libc++_shared.so`；作为可执行文件放入 `nativeLibraryDir` |
| libc++_shared.so | Android NDK 28.2.13676358 sysroot | Android NDK 工具链 | libc++ 为 MIT / Apache-2.0 WITH LLVM-exception（以 NDK NOTICE 为准，未逐项法务确认） | `libnode.so` 的 NEEDED 依赖；NDK 的 `NOTICE` 与 `sysroot/NOTICE` 由构建脚本复制为 `assets/embedded_node/ndk-llvm-libcxx-NOTICE.txt`、`ndk-sysroot-NOTICE.txt` |

- 放置位置：上述许可证与 `manifest.json`（记录 zip sha256、NDK 版本、ABI 与文件哈希）由 `build_android_node.py` 的 `stage_licenses()` 写入 `assets/embedded_node/`，随 APK 的 assets 打包。App 内已在 Android 内嵌模式的 Agent 接入面板滚动区底部提供「组件来源与开源许可」入口（`apps/reader/lib/features/reader/presentation/agent_integration_panel.dart:478, 997-1036`、`dsh_licenses_page.dart`）：经 `legado/embedded_node` 通道的 `licenseText` 方法按固定枚举离线读取 `nodejs-mobile-LICENSE.txt`、`ndk-llvm-libcxx-NOTICE.txt`、`ndk-sysroot-NOTICE.txt` 三份全文，不读取任意路径、不联网；Windows 桌面内嵌运行时入口仅展示 PyPI 来源与官方项目/声明地址。该入口未在构建 APK 或真机上验证，不构成合规保证。
- 声明义务与状态：随 APK 再分发 Node.js 二进制与 libc++ 属于再分发第三方代码，需保留版权声明、许可全文与第三方声明；当前随包保留上游 LICENSE 与 NDK NOTICE。Flutter SDK 3.50.1 沿用上表 BSD-3-Clause 条目，Flutter engine 内第三方声明未复核。Node 随包 LICENSE 文本中未检索到 GPL/LGPL/MPL 字样，但未逐组件法务确认；**不构成合规保证**。详见 `docs/evidence/wave-7/android-node-distribution.md`。

## 不随包分发的运行时组件（Wave 7，首次进入内嵌模式时由官方源下载）

以下组件**不随本仓库或安装包分发**：由 App 在用户首次启用内嵌 dsh 模式时从官方源下载、校验后安装到本机应用私有目录（Windows 为 `<应用支持目录>/agent_store/agent_host/runtimes/`，Android 为 App 私有目录）。本仓库未重打包、未镜像、未修改其内容。

| 名称 | 版本 | 来源 | 许可 | 说明 |
|---|---|---|---|---|
| deepseek-harness-runtime-bin | 0.3.0rc2 | PyPI 官方包（索引 `https://pypi.org/pypi/deepseek-harness-runtime-bin/json`；下载 URL `https://files.pythonhosted.org/packages/08/8b/14c50463b89eb3da57555e471ed0a1051a85d4bb48da967fe6538f5c1082/deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl`） | MIT（包内 `dist-info/licenses/LICENSE`）；包内附带上游 `THIRD_PARTY_NOTICES.md`（30,466 B） | 官方预编译 Windows x64 runtime（`deepseek-harness-sdk-runtime-win-x64.exe` 与 `-rg.exe` 等共 12 文件，解包 157,809,848 B）；wheel 91,234,085 B，sha256 `869fa6783aaf9034771276c6550729380be4cb2414c80a53f5443f076ee1884c`；由 App 以 `--profile sdk --patch` 启动 |
| @deepseek-ai/dsh 及其纯 JS 依赖（仅 Android） | 官方 npm `0.3.0-rc.3`；Android 官方网页资源与前端模块（`@deepseek-ai/dsh-web`、`@deepseek-ai/dsh-web-app`、`@deepseek-ai/dsh-web-frontend` 等）同源纳入受控安装。闭包白名单与预期规模以生成器 `scripts/dsh/android_js/closure.mjs`（`SELECTED_PACKAGES` / `EXPECTED_SELECTED_PACKAGES`）为准；`apps/reader/assets/dsh/android-dsh-lock.json` 已按 Web 闭包生成（schemaVersion 1；`packages` 468 个包，另加主包共 469 个，其中 `@deepseek-ai/dsh*` 298 个均为 0.3.0-rc.3；依赖解包 253,206,412 B，主包以 `baseline` 独立记录、不在 `packages` 内，其 `unpackedBytes` 10,885,572 B 另计），逐包版本、官方 tarball、SRI 与依赖声明以该锁为准 | 官方 `https://registry.npmjs.org`；逐包校验 npm `sha512` SRI | 主包 MIT；依赖以各包元数据及包内 LICENSE / NOTICE 为准，**并非全部 MIT，新增包未逐一完成法律审查**；生成器许可白名单见 `scripts/dsh/android_js/closure.mjs`，技术校验通过不等于法律审查通过 | 不再仅限 SDK：保留既有 SDK/代理所需包并扩充 Web 闭包；排除原生制品（原生排除项为 `@deepseek-ai/node-addon-system`、`node-addon-native-custom-loader`、`node-addon-require-builtin`，均不在闭包与锁内），不运行 npm 安装脚本、不调用 `npm`，受控解包到 App 私有目录 payload 的 `node_modules/<包名>/`，各包自带 LICENSE / NOTICE 原样保留（不删除、不改写）；不得凭上游完整 dependency map 推断全部安装 |
| @mixmark-io/domino | 锁内固定为 2.3.0（官方 tarball `https://registry.npmjs.org/@mixmark-io/domino/-/domino-2.3.0.tgz`；白名单与安装按锁内 `sha512` SRI 与包名校验） | 官方 npm `https://registry.npmjs.org/@mixmark-io/domino`；上游 https://github.com/mixmark-io/domino | **(BSD-2-Clause AND MIT)，两项均须遵守，不可任选其一** | 已核对包内 `package.json` 与 `LICENSE`：BSD 部分为 `Copyright (c) 2011 The Mozilla Foundation. All rights reserved.`；MIT 部分为 `Copyright (c) 2010-2026 Google LLC. https://angular.dev/license`；原许可文本保留位置为解包后包内 `LICENSE`（App 私有目录 payload 的 `node_modules/@mixmark-io/domino/LICENSE`），两段全文与免责声明须原样保留、不得删改 |

- domino 许可义务：BSD-2-Clause 要求源码再分发保留版权、条件与免责声明，二进制再分发在随附文档或其他材料中重现这些内容；MIT 要求在软件所有副本或实质部分保留其版权和许可声明。两者同时适用，须一并履行。白名单仅接受精确组合 `(BSD-2-Clause AND MIT)`，不代表任意 AND/OR 组合获准；作者字段不能替代 LICENSE 中的上述实际版权人。保留位置：包内 `node_modules/@mixmark-io/domino/LICENSE` 原样随解包保留，并在本文件登记；App 内「组件来源与开源许可」页面只按固定枚举读取 `assets/embedded_node/` 的三份文本，不含该文件。
- 锁统计与历史探针区别：旧 SDK 的 83/84 个依赖条目、加主包 84/85 包及 418 条声明、许可计数均为历史口径，不适用于扩充后的 Web 闭包。当前 Web 闭包锁已生成，`packages` 468 个包、另加主包共 469 个（`@deepseek-ai/dsh*` 298 个均为 0.3.0-rc.3；依赖解包 253,206,412 B，主包 `baseline.unpackedBytes` 10,885,572 B 另计）；当前安装集合以 `apps/reader/assets/dsh/android-dsh-lock.json` 为准，检测见 `scripts/dsh/android_node/check_apk.py` 的 `check_lock`；逐包法律审查与完整分发义务仍待核实，不能据生成器白名单宣称所有新增包已通过合规验收。

- 合规要点：仅从官方 PyPI 下载固定版本；下载后校验 wheel 大小 + SHA-256、解包文件集合与 entry/companions SHA-256；保留上游 LICENSE 与 THIRD_PARTY_NOTICES；遥测关闭（App 注入 `DSH_TELEMETRY_MODE=DISABLED`）；不重打包、不镜像、不修改上游文件。
- 上游 runtime 内含的弱 copyleft 第三方组件（以 `docs/evidence/wave-7/runtime-license-inventory.md` 为准；该清单口径为 dsh lock `0.2.2-rc.5` 代理，与实际下载的 `0.3.0rc2` 存在版本差，仅作风险披露，随包的上游 `THIRD_PARTY_NOTICES.md` 为最终依据）：MPL-2.0 ×6（`@deepseek-ai/libreoffice-kit*` 0.2.3）、LGPL-3.0-or-later ×10（`@img/sharp-libvips-*` 1.3.4 等）、`sharp` 组合包（Apache-2.0 AND LGPL-3.0-or-later）、`type-fest@4.41.0`（MIT OR CC0-1.0）；未发现 GPL/AGPL/SSPL 声明。完整清单、分发义务与待核实事项见 `docs/evidence/wave-7/runtime-license-inventory.md` 与 `docs/evidence/wave-7/distribution-review.md`。
- 本仓库与安装包**不含** DSH 包、Ubuntu rootfs、PRoot、Termux 等 Android 内置资源（APK 随附的是上一节的原生 Node 运行时；DSH 纯 JS 包在用户启用内嵌模式后才从官方 npm 下载）；原 Android 伴侣路径（用户自装 Termux + proot-distro Ubuntu）与内置 PRoot 实验仅作历史记录，不是官方 Android 支持。Android 单 APK 内置 Node 方案的分发核实与待核实项见 `docs/evidence/wave-7/android-node-distribution.md`；Android 端到端尚未验证。

## 素材
- OpenCC 繁简转换字典：`TSCharacters`/`TSPhrases`/`STCharacters`/`STPhrases`，来源 https://github.com/BYVoid/OpenCC ，许可 Apache-2.0；仅保留每行首个候选值后 gzip + base64 内嵌为 Dart 常量（`apps/reader/lib/core/engine/opencc_data_ts.dart`、`apps/reader/lib/core/engine/opencc_data_st.dart`），用于 `java.t2s` / `java.s2t`。
- Flutter 模板默认资源仅占位，无其它第三方素材。

## 项目规范模板（project-standards-template，实际引入的规范文本与脚本）

| 名称 | 来源 | 确切版本 | 用途 | 许可 |
|---|---|---|---|---|
| project-standards-template | https://github.com/Mr-cjf/project-standards-template | commit `0f2bfd4af16da76e1e5b2e7a7f9010756b905d91` | 生成并引入协作规范、版本与功能分支需求规范、Git 提交技能及项目配置等文件（`.agents/skills/git-commit/`、`docs/standards/`、`docs/versions/`、`CONTRIBUTING.md`、`.project-standards.yml`、`.editorconfig`、`.gitattributes` 及工具入口文件；根 `AGENTS.md`、`README.md`、`.gitignore` 为项目融合改写） | MIT（Copyright (c) 2026 Mr-cjf） |

模板许可全文（与根目录 `LICENSE` 的 MIT 条文相同，版权人不同）：

MIT License

Copyright (c) 2026 Mr-cjf

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## 仅作参考、非依赖
- Legado（Android 阅读 APP）：仅参考其公开的书源格式与外部行为，未复制代码或资源。
- LegadoTeam api：仅参考其外置接入约定（MCP 1236 `/mcp`、调试 WS 1235、Web 服务 1234），未引入其代码。

## 多角色朗读在线/离线发音依赖（`apps/reader/pubspec.yaml`）

| 包 | 版本 | 用途 | 许可 |
| --- | --- | --- | --- |
| audioplayers | ^6.8.1 | 播放朗读音频（MP3） | MIT |
| sherpa_onnx | ^2.0.4 | 离线音色包推理（sherpa-onnx） | Apache-2.0 |

> - audioplayers 6.8.1 及其传递项 audioplayers_platform_interface / audioplayers_android / audioplayers_darwin / audioplayers_linux / audioplayers_web / audioplayers_windows（pubspec.lock 解析版本）：MIT（Copyright (c) 2017 Blue Fire）。
> - sherpa_onnx 2.0.4 及平台实现包 sherpa_onnx_android / sherpa_onnx_android_armeabi / sherpa_onnx_android_x86 / sherpa_onnx_android_x86_64 / sherpa_onnx_ios / sherpa_onnx_linux / sherpa_onnx_macos / sherpa_onnx_web / sherpa_onnx_windows 2.0.4：Apache-2.0（k2-fsa / sherpa-onnx）。原生库体积与 ABI 影响待发布验证。
> - archive 3.6.1（已在 pubspec 中，为离线音色包解压复用）：MIT（Copyright (c) 2013-2024 Brendan Duncan）。
> - 传递项（pubspec.lock 解析）：synchronized 3.6.1+3（MIT）、uuid 4.7.0（MIT）、typed_data 1.4.0（BSD-3-Clause）、path 系列（BSD-3-Clause）、http 系列（BSD-3-Clause，sherpa_onnx 平台包可能使用）。以上许可**未逐条核对 LICENSE 文本**，发布前应以 pub cache 中各包 LICENSE 为准。

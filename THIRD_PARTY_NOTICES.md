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

## 阅读器本地存储依赖（Wave 4，`apps/reader/pubspec.yaml`）

| 名称 | 解析版本 | 用途 | 许可 |
|---|---|---|---|
| path_provider | 2.1.7 | 定位应用文档/缓存目录（书架、进度、样式、章节缓存持久化；插件不可用时回退内存存储） | BSD-3-Clause |

> 传递依赖（pubspec.lock 解析，均为相对 Wave 3 新增项；已逐个核对 pub cache 中各包 LICENSE 文件）：
> - path_provider 平台实现：path_provider_android 2.3.2、path_provider_foundation 2.6.1、path_provider_linux 2.2.3、path_provider_windows 2.3.1、path_provider_platform_interface 2.1.3 —— BSD-3-Clause
> - 插件平台/工具链传递依赖：platform 3.2.0、plugin_platform_interface 2.1.8、xdg_directories 1.1.0、ffi 2.2.0、objective_c 9.6.4、jni 1.3.0、jni_flutter 1.1.1、jni_util 1.0.1、hooks 2.2.0、code_assets 2.2.0、record_use 1.1.1、package_config 3.0.0、pub_semver 2.2.1、args 2.7.0、cli_util 0.6.2、logging 1.3.0 —— BSD-3-Clause（crypto 3.0.8 同属 BSD-3-Clause，Wave 7 起已提升为直接依赖，见上表）
> - yaml 3.1.4（工具链传递依赖）—— MIT

## 不随包分发的运行时组件（Wave 7，首次进入内嵌模式时由官方源下载）

以下组件**不随本仓库或安装包分发**：由 App 在用户首次启用内嵌 dsh 模式时从官方源下载、校验后安装到本机应用私有目录（`<应用支持目录>/agent_store/agent_host/runtimes/`）。本仓库未重打包、未镜像、未修改其内容。

| 名称 | 版本 | 来源 | 许可 | 说明 |
|---|---|---|---|---|
| deepseek-harness-runtime-bin | 0.3.0rc2 | PyPI 官方包（索引 `https://pypi.org/pypi/deepseek-harness-runtime-bin/json`；下载 URL `https://files.pythonhosted.org/packages/08/8b/14c50463b89eb3da57555e471ed0a1051a85d4bb48da967fe6538f5c1082/deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl`） | MIT（包内 `dist-info/licenses/LICENSE`）；包内附带上游 `THIRD_PARTY_NOTICES.md`（30,466 B） | 官方预编译 Windows x64 runtime（`deepseek-harness-sdk-runtime-win-x64.exe` 与 `-rg.exe` 等共 12 文件，解包 157,809,848 B）；wheel 91,234,085 B，sha256 `869fa6783aaf9034771276c6550729380be4cb2414c80a53f5443f076ee1884c`；由 App 以 `--profile sdk --patch` 启动 |

- 合规要点：仅从官方 PyPI 下载固定版本；下载后校验 wheel 大小 + SHA-256、解包文件集合与 entry/companions SHA-256；保留上游 LICENSE 与 THIRD_PARTY_NOTICES；遥测关闭（App 注入 `DSH_TELEMETRY_MODE=DISABLED`）；不重打包、不镜像、不修改上游文件。
- 上游 runtime 内含的弱 copyleft 第三方组件（以 `docs/evidence/wave-7/runtime-license-inventory.md` 为准；该清单口径为 dsh lock `0.2.2-rc.5` 代理，与实际下载的 `0.3.0rc2` 存在版本差，仅作风险披露，随包的上游 `THIRD_PARTY_NOTICES.md` 为最终依据）：MPL-2.0 ×6（`@deepseek-ai/libreoffice-kit*` 0.2.3）、LGPL-3.0-or-later ×10（`@img/sharp-libvips-*` 1.3.4 等）、`sharp` 组合包（Apache-2.0 AND LGPL-3.0-or-later）、`type-fest@4.41.0`（MIT OR CC0-1.0）；未发现 GPL/AGPL/SSPL 声明。完整清单、分发义务与待核实事项见 `docs/evidence/wave-7/runtime-license-inventory.md` 与 `docs/evidence/wave-7/distribution-review.md`。
- 本仓库与安装包**不含** PRoot、rootfs、Termux 等 Android 内置资源；Android 内置 PRoot 路线因合规阻塞待 owner/法务拍板（`docs/evidence/wave-7/android-probe/report.md`）。

## 素材
- 当前无第三方素材（Flutter 模板默认资源仅占位）。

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

/// 「组件来源与开源许可」轻量入口与页面。
///
/// 入口放在 Agent 接入面板滚动区底部：Android 单 APK 内嵌后端
/// （`controller.embeddedAndroid`）为真即可见，无需先安装 dsh；Windows 桌面
/// 内嵌运行时（`runtimeUpdatesSupported && !mobileRuntime`）显示 PyPI 来源与
/// 官方项目 / 许可地址。
///
/// Android 许可全文随 APK 打包为原生 assets（`embedded_node/…`），只能通过
/// 现有 `legado/embedded_node` 通道的固定枚举读取，不读取任意路径、不访问
/// 网络，离线可查看；通道原有 `nodePath` 行为保持不变。长文本按段拆分后由
/// `ListView.builder` 懒渲染，避免手机端一次性布局整份许可卡顿。
library;

import 'dart:async';

import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;
import 'package:material_ui/material_ui.dart';

import 'reader_theme.dart';

/// 现有 APK 内置 Node 通道（与 `AndroidNodeLauncher` 共用同一通道名）。
const MethodChannel kEmbeddedNodeLicenseChannel = MethodChannel(
  'legado/embedded_node',
);

/// 新增的固定枚举许可读取方法；参数为 `{'name': DshLicenseDocument.name}`。
const String kEmbeddedNodeLicenseMethod = 'licenseText';

/// Node.js 运行器官方来源（nodejs-mobile v24.24.0-0，Node.js 24.24.0）。
const String kDshNodejsMobileReleaseUrl =
    'https://github.com/digidem/nodejs-mobile/releases/tag/v24.24.0-0';

/// dsh 包官方 npm 源（`@deepseek-ai/dsh`）。
const String kDshNpmRegistryUrl =
    'https://registry.npmjs.org/@deepseek-ai/dsh';

/// Windows 运行时官方 PyPI 项目（`deepseek-harness-runtime-bin`）。
const String kDshPypiProjectUrl =
    'https://pypi.org/project/deepseek-harness-runtime-bin/';

/// dsh 官方项目地址。
const String kDshProjectUrl = 'https://github.com/deepseek-ai/deepseek-harness';

/// dsh 官方第三方声明地址。
const String kDshNoticesUrl =
    'https://github.com/deepseek-ai/deepseek-harness/blob/master/THIRD_PARTY_NOTICES.md';

/// 随 APK 打包的固定许可文档枚举；[name] 即通道参数，与 Android 白名单一一对应。
enum DshLicenseDocument {
  nodejsMobileLicense(
    title: 'Node.js / nodejs-mobile 许可',
    subtitle: 'APK 内置原生运行器（nodejs-mobile v24.24.0-0）的完整许可与第三方声明',
  ),
  ndkLlvmLibcxxNotice(
    title: 'Android NDK libc++ 通知',
    subtitle: 'APK 内置 libc++_shared.so 对应的 LLVM libc++ NOTICE',
  ),
  ndkSysrootNotice(
    title: 'Android NDK sysroot 通知',
    subtitle: 'APK 内置 NDK sysroot 对应的 NOTICE',
  );

  const DshLicenseDocument({required this.title, required this.subtitle});

  final String title;
  final String subtitle;
}

/// 通过现有通道按固定枚举读取 APK 原生 asset 中的许可全文。
Future<String> readDshLicenseText(DshLicenseDocument document) async {
  final text = await kEmbeddedNodeLicenseChannel.invokeMethod<String>(
    kEmbeddedNodeLicenseMethod,
    <String, Object>{'name': document.name},
  );
  if (text == null) {
    throw StateError('empty license text');
  }
  return text;
}

/// 是否显示 Android 内嵌组件许可入口（仅由 `controller.embeddedAndroid` 决定）。
bool showAndroidDshLicensesEntry({required bool embeddedAndroid}) =>
    embeddedAndroid;

/// 是否显示 Windows 桌面运行时来源入口。
///
/// 仅在支持独立更新的桌面内嵌运行时显示；Android 内嵌后端不叠加显示，
/// 旧手机伴侣运行时（[mobileRuntime]）也不显示。
bool showWindowsDshLicensesEntry({
  required bool embeddedAndroid,
  required bool runtimeUpdatesSupported,
  required bool mobileRuntime,
}) => !embeddedAndroid && runtimeUpdatesSupported && !mobileRuntime;

/// 将许可全文按空行拆成段落；超长段落再按行切分，便于懒渲染。
List<String> splitLicenseParagraphs(String text) {
  const int maxParagraphLength = 1200;
  final blocks = text
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split(RegExp(r'\n[ \t]*\n'));
  final result = <String>[];
  for (final raw in blocks) {
    final block = raw.trim();
    if (block.isEmpty) continue;
    if (block.length <= maxParagraphLength) {
      result.add(block);
      continue;
    }
    final buffer = StringBuffer();
    for (final line in block.split('\n')) {
      final trimmed = line.trimRight();
      if (trimmed.trim().isEmpty) continue;
      if (buffer.isNotEmpty) buffer.write('\n');
      buffer.write(trimmed);
      if (buffer.length >= maxParagraphLength) {
        result.add(buffer.toString());
        buffer.clear();
      }
    }
    if (buffer.isNotEmpty) result.add(buffer.toString());
  }
  return result;
}

/// 面板底部的「组件来源与开源许可」入口卡片。
class DshLicensesEntryCard extends StatelessWidget {
  const DshLicensesEntryCard({
    super.key,
    required this.androidEmbedded,
    required this.windowsDesktop,
    required this.onOpen,
  });

  /// 是否展示 Android 单 APK 内嵌组件（Node.js 运行器 / NDK libc++ / dsh npm 源）。
  final bool androidEmbedded;

  /// 是否展示 Windows 桌面运行时来源（PyPI 与官方项目 / 许可地址）。
  final bool windowsDesktop;

  /// 打开「组件来源与开源许可」页面。
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final summary = androidEmbedded
        ? '查看 APK 内置 Node.js 运行器（v24.24.0-0）、NDK libc++ 与 dsh 包的来源、官方地址和许可全文；文本随 APK 打包，可离线查看。'
        : '查看 dsh 运行时（官方 PyPI 发布）与官方项目、许可地址；不重新分发运行时二进制。';
    return Container(
      key: const ValueKey<String>('dsh-licenses-entry'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            '组件来源与开源许可',
            key: ValueKey<String>('dsh-licenses-entry-title'),
            style: TextStyle(
              color: ShelfPalette.text,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            summary,
            key: const ValueKey<String>('dsh-licenses-entry-summary'),
            style: const TextStyle(
              color: ShelfPalette.faint,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const ValueKey<String>('dsh-licenses-entry-button'),
              onPressed: onOpen,
              style: OutlinedButton.styleFrom(
                foregroundColor: ShelfPalette.text,
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                side: const BorderSide(color: ShelfPalette.line),
                textStyle: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const Icon(Icons.article_outlined, size: 16),
              label: const Text('查看来源与许可'),
            ),
          ),
        ],
      ),
    );
  }
}

/// 组件来源与开源许可页面：地址可选中，许可文本按需读取、按段懒渲染。
class DshLicensesPage extends StatefulWidget {
  const DshLicensesPage({
    super.key,
    this.androidEmbedded = false,
    this.windowsDesktop = false,
  });

  final bool androidEmbedded;
  final bool windowsDesktop;

  @override
  State<DshLicensesPage> createState() => _DshLicensesPageState();
}

class _DshLicensesPageState extends State<DshLicensesPage> {
  final Map<DshLicenseDocument, String> _texts = <DshLicenseDocument, String>{};
  final Map<DshLicenseDocument, String> _errors =
      <DshLicenseDocument, String>{};
  final Set<DshLicenseDocument> _expanded = <DshLicenseDocument>{};
  final Set<DshLicenseDocument> _loading = <DshLicenseDocument>{};

  Future<void> _toggle(DshLicenseDocument doc) async {
    if (_expanded.contains(doc)) {
      setState(() => _expanded.remove(doc));
      return;
    }
    setState(() {
      _expanded.add(doc);
      _errors.remove(doc);
    });
    if (_texts.containsKey(doc)) return;
    await _load(doc);
  }

  Future<void> _load(DshLicenseDocument doc) async {
    setState(() {
      _loading.add(doc);
      _errors.remove(doc);
    });
    try {
      final text = await readDshLicenseText(doc);
      if (!mounted) return;
      setState(() {
        _texts[doc] = text;
        _loading.remove(doc);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _errors[doc] = _describeLicenseError(error);
        _loading.remove(doc);
      });
    }
  }

  String _describeLicenseError(Object error) {
    if (error is MissingPluginException) {
      return '当前版本不支持读取 APK 内置许可文本，请更新应用后重试。';
    }
    if (error is PlatformException) {
      return '读取许可失败：${error.message ?? error.code}';
    }
    return '读取许可失败，请稍后重试。';
  }

  List<_Block> _buildBlocks() {
    final blocks = <_Block>[];
    if (widget.androidEmbedded) {
      blocks.add(const _Block.section('Android 内置组件'));
      blocks.add(
        const _Block.body(
          '阅读 APK 内置 digidem/nodejs-mobile v24.24.0-0 原生运行器（Node.js 24.24.0）；'
          'dsh（@deepseek-ai/dsh）为纯 JS 包，首次启用时仅从官方 npm 源获取并校验，不随 APK 分发。',
        ),
      );
      blocks.add(
        const _Block.address(
          id: 'android-node-release',
          label: 'Node.js 运行器来源（GitHub Releases v24.24.0-0）',
          url: kDshNodejsMobileReleaseUrl,
        ),
      );
      blocks.add(
        const _Block.address(
          id: 'android-npm',
          label: 'dsh 官方 npm 源（@deepseek-ai/dsh）',
          url: kDshNpmRegistryUrl,
        ),
      );
      blocks.add(
        const _Block.address(
          id: 'android-project',
          label: 'dsh 官方项目',
          url: kDshProjectUrl,
        ),
      );
      blocks.add(
        const _Block.address(
          id: 'android-notices',
          label: 'dsh 第三方声明',
          url: kDshNoticesUrl,
        ),
      );
      blocks.add(const _Block.section('随 APK 打包的许可文本'));
      blocks.add(
        const _Block.body(
          '以下全文取自 APK 原生 assets（embedded_node/），点开单项时才读取；不联网，可离线查看。',
        ),
      );
      for (final doc in DshLicenseDocument.values) {
        blocks.add(_Block.document(doc));
        if (!_expanded.contains(doc)) continue;
        final error = _errors[doc];
        final text = _texts[doc];
        if (_loading.contains(doc)) {
          blocks.add(_Block.loading(doc));
        } else if (error != null) {
          blocks.add(_Block.error(doc, error));
        } else if (text != null) {
          final paragraphs = splitLicenseParagraphs(text);
          if (paragraphs.isEmpty) {
            blocks.add(const _Block.body('（许可文本为空）'));
          } else {
            for (var i = 0; i < paragraphs.length; i++) {
              blocks.add(_Block.paragraph(doc, paragraphs[i], i));
            }
          }
        }
      }
    }
    if (widget.windowsDesktop) {
      blocks.add(const _Block.section('Windows 运行时组件'));
      blocks.add(
        const _Block.body(
          'Windows 内嵌 dsh 运行时（deepseek-harness-runtime-bin）由官方 PyPI 发布，'
          '按清单校验后由应用独立更新 / 回退；应用不重新分发该运行时二进制。',
        ),
      );
      blocks.add(
        const _Block.address(
          id: 'windows-pypi',
          label: 'PyPI 官方项目（deepseek-harness-runtime-bin）',
          url: kDshPypiProjectUrl,
        ),
      );
      blocks.add(
        const _Block.address(
          id: 'windows-project',
          label: 'dsh 官方项目',
          url: kDshProjectUrl,
        ),
      );
      blocks.add(
        const _Block.address(
          id: 'windows-notices',
          label: 'dsh 第三方声明',
          url: kDshNoticesUrl,
        ),
      );
      blocks.add(
        const _Block.body('运行时的许可文本见发行包内 dist-info/licenses/LICENSE 与官方项目声明。'),
      );
    }
    if (!widget.androidEmbedded && !widget.windowsDesktop) {
      blocks.add(const _Block.section('dsh 组件'));
      blocks.add(
        const _Block.body('未检测到内置运行时上下文；可查阅 dsh 官方项目与第三方声明。'),
      );
      blocks.add(
        const _Block.address(
          id: 'generic-project',
          label: 'dsh 官方项目',
          url: kDshProjectUrl,
        ),
      );
      blocks.add(
        const _Block.address(
          id: 'generic-notices',
          label: 'dsh 第三方声明',
          url: kDshNoticesUrl,
        ),
      );
    }
    return blocks;
  }

  @override
  Widget build(BuildContext context) {
    final blocks = _buildBlocks();
    return Scaffold(
      key: const ValueKey<String>('dsh-licenses-page'),
      backgroundColor: ShelfPalette.bgDeep,
      appBar: AppBar(
        backgroundColor: ShelfPalette.bgDeep,
        surfaceTintColor: ShelfPalette.bgDeep,
        elevation: 0,
        foregroundColor: ShelfPalette.text,
        title: const Text(
          '组件来源与开源许可',
          style: TextStyle(
            color: ShelfPalette.text,
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: ListView.builder(
          key: const ValueKey<String>('dsh-licenses-list'),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          itemCount: blocks.length,
          itemBuilder: (context, index) => _buildBlock(blocks[index]),
        ),
      ),
    );
  }

  Widget _buildBlock(_Block block) {
    switch (block.kind) {
      case _BlockKind.sectionTitle:
        return Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 8),
          child: Text(
            block.text,
            style: const TextStyle(
              color: ShelfPalette.faint,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.4,
            ),
          ),
        );
      case _BlockKind.body:
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(
            block.text,
            style: const TextStyle(
              color: ShelfPalette.muted,
              fontSize: 12.5,
              height: 1.55,
            ),
          ),
        );
      case _BlockKind.address:
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                block.label,
                style: const TextStyle(
                  color: ShelfPalette.muted,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 3),
              SelectableText(
                block.url,
                key: ValueKey<String>('dsh-licenses-address-${block.id}'),
                style: const TextStyle(
                  color: ShelfPalette.accent,
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
            ],
          ),
        );
      case _BlockKind.document:
        return _buildDocument(block.doc!);
      case _BlockKind.loading:
        final doc = block.doc!;
        return Padding(
          key: ValueKey<String>('dsh-license-loading-${doc.name}'),
          padding: const EdgeInsets.fromLTRB(2, 2, 2, 12),
          child: const Row(
            children: [
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  '正在读取许可文本…',
                  style: TextStyle(color: ShelfPalette.muted, fontSize: 12),
                ),
              ),
            ],
          ),
        );
      case _BlockKind.error:
        final doc = block.doc!;
        return Container(
          key: ValueKey<String>('dsh-license-error-${doc.name}'),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          decoration: BoxDecoration(
            color: ShelfPalette.bgDeep,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: ShelfPalette.line),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  block.text,
                  style: const TextStyle(
                    color: ShelfPalette.danger,
                    fontSize: 12,
                    height: 1.45,
                  ),
                ),
              ),
              TextButton(
                key: ValueKey<String>('dsh-license-retry-${doc.name}'),
                onPressed: () => unawaited(_load(doc)),
                style: TextButton.styleFrom(
                  foregroundColor: ShelfPalette.accent,
                  minimumSize: const Size(44, 44),
                ),
                child: const Text('重试'),
              ),
            ],
          ),
        );
      case _BlockKind.paragraph:
        final doc = block.doc!;
        return Padding(
          padding: const EdgeInsets.only(left: 2, right: 2, bottom: 10),
          child: Text(
            block.text,
            key: ValueKey<String>(
              'dsh-license-paragraph-${doc.name}-${block.index}',
            ),
            style: const TextStyle(
              color: ShelfPalette.muted,
              fontSize: 12,
              height: 1.55,
            ),
          ),
        );
    }
  }

  Widget _buildDocument(DshLicenseDocument doc) {
    final expanded = _expanded.contains(doc);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: ShelfPalette.surfaceHigh,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          key: ValueKey<String>('dsh-license-item-${doc.name}'),
          borderRadius: BorderRadius.circular(14),
          onTap: () => unawaited(_toggle(doc)),
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: expanded ? ShelfPalette.accent : ShelfPalette.line,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        doc.title,
                        style: const TextStyle(
                          color: ShelfPalette.text,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        doc.subtitle,
                        style: const TextStyle(
                          color: ShelfPalette.faint,
                          fontSize: 11.5,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  expanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 20,
                  color: ShelfPalette.muted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _BlockKind { sectionTitle, body, address, document, loading, error, paragraph }

class _Block {
  const _Block.section(this.text)
    : kind = _BlockKind.sectionTitle,
      id = '',
      label = '',
      url = '',
      doc = null,
      index = 0;

  const _Block.body(this.text)
    : kind = _BlockKind.body,
      id = '',
      label = '',
      url = '',
      doc = null,
      index = 0;

  const _Block.address({
    required this.id,
    required this.label,
    required this.url,
  }) : kind = _BlockKind.address,
       text = '',
       doc = null,
       index = 0;

  const _Block.document(this.doc)
    : kind = _BlockKind.document,
      text = '',
      id = '',
      label = '',
      url = '',
      index = 0;

  const _Block.loading(this.doc)
    : kind = _BlockKind.loading,
      text = '',
      id = '',
      label = '',
      url = '',
      index = 0;

  const _Block.error(this.doc, this.text)
    : kind = _BlockKind.error,
      id = '',
      label = '',
      url = '',
      index = 0;

  const _Block.paragraph(this.doc, this.text, this.index)
    : kind = _BlockKind.paragraph,
      id = '',
      label = '',
      url = '';

  final _BlockKind kind;
  final String text;
  final String id;
  final String label;
  final String url;
  final DshLicenseDocument? doc;
  final int index;
}

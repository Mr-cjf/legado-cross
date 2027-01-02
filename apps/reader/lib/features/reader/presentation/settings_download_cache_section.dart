/// 统一设置页「阅读下载与缓存」分组内容（M3 / U-46 设计稿已确认）。
///
/// 组内三组（顺序）：阅读预加载 → 下载 → 缓存与存储。
/// - 阅读预加载：预加载章节数（自「外观与阅读」迁入，原位置移除）、
///   预加载图片数（生效值 `min(图片, 章节)`，章节为 0 时禁用）、仅 WiFi 下预加载；
/// - 下载：整本下载包含图片、图片下载并发（1..8 步进，副文案「过高可能被源站限流」）；
/// - 缓存与存储：固定保留图片上限（选项）、可淘汰图片缓存上限（档位选项）、
///   缓存管理入口行（占用摘要 + 打开回调 + 可重读摘要 reader，由调用方注入；
///   打开管理页返回后重读摘要并刷新显示，清理后不再显示旧占用）。
///
/// 受控组件：只读入 [settings]，把修改通过 [onChanged] 交回调用方（走
/// `ReaderController.updateSettings` 持久化），自身不保存设置值。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../data/reader_settings.dart';
import 'reader_theme.dart';
import 'settings_page.dart';
import 'settings_preferences_section.dart' show SettingsAppearanceSection;

/// 固定保留图片上限档位：0 / 256 MiB / 512 MiB / 1 GiB / 2 GiB / 4 GiB / 8 GiB / 16 GiB。
const List<({int bytes, String label})> kPinnedImageLimitOptions =
    <({int bytes, String label})>[
      (bytes: 0, label: '0 B'),
      (bytes: 256 * 1024 * 1024, label: '256 MiB'),
      (bytes: 512 * 1024 * 1024, label: '512 MiB'),
      (bytes: 1024 * 1024 * 1024, label: '1 GiB'),
      (bytes: 2 * 1024 * 1024 * 1024, label: '2 GiB'),
      (bytes: 4 * 1024 * 1024 * 1024, label: '4 GiB'),
      (bytes: 8 * 1024 * 1024 * 1024, label: '8 GiB'),
      (bytes: 16 * 1024 * 1024 * 1024, label: '16 GiB'),
    ];

/// 可淘汰图片缓存上限档位：128 MiB / 256 MiB / 512 MiB（默认）/ 1 GiB / 2 GiB。
const List<({int bytes, String label})> kEvictableImageLimitOptions =
    <({int bytes, String label})>[
      (bytes: 128 * 1024 * 1024, label: '128 MiB'),
      (bytes: 256 * 1024 * 1024, label: '256 MiB'),
      (bytes: 512 * 1024 * 1024, label: '512 MiB'),
      (bytes: 1024 * 1024 * 1024, label: '1 GiB'),
      (bytes: 2 * 1024 * 1024 * 1024, label: '2 GiB'),
    ];

/// 「阅读下载与缓存」分组：三组设置项 + 缓存管理入口行。
class SettingsDownloadCacheSection extends StatelessWidget {
  const SettingsDownloadCacheSection({
    super.key,
    required this.settings,
    required this.onChanged,
    this.cacheLabel,
    this.cacheLabelReader,
    this.onOpenCache,
  });

  /// 当前持久化的阅读设置（由调用方持有并持久化）。
  final ReaderSettings settings;

  /// 用户修改后的新设置；调用方需持久化并重建组件。
  final ValueChanged<ReaderSettings> onChanged;

  /// 缓存占用摘要（如 `824 MiB`）；与 [onOpenCache] 同为 null 时不渲染入口行。
  final String? cacheLabel;

  /// 可重读的缓存占用摘要：打开缓存管理页返回后重读并刷新入口显示。
  final Future<String?> Function()? cacheLabelReader;

  /// 打开缓存管理页；返回的 Future 在管理页关闭后完成。为 null 时入口行
  /// 仍可显示但点击无动作。
  final Future<void> Function()? onOpenCache;

  static const ValueKey<String> sectionKey = ValueKey<String>(
    'settings-download-cache-section',
  );
  static const ValueKey<String> preloadGroupKey = ValueKey<String>(
    'settings-download-cache-preload-group',
  );
  static const ValueKey<String> preloadImagesRowKey = ValueKey<String>(
    'settings-download-cache-preload-images',
  );
  static const ValueKey<String> preloadImagesDecreaseKey = ValueKey<String>(
    'settings-download-cache-preload-images-decrease',
  );
  static const ValueKey<String> preloadImagesValueKey = ValueKey<String>(
    'settings-download-cache-preload-images-value',
  );
  static const ValueKey<String> preloadImagesIncreaseKey = ValueKey<String>(
    'settings-download-cache-preload-images-increase',
  );
  static const ValueKey<String> preloadImagesHintKey = ValueKey<String>(
    'settings-download-cache-preload-images-hint',
  );
  static const ValueKey<String> preloadWifiOnlyRowKey = ValueKey<String>(
    'settings-download-cache-preload-wifi-only',
  );
  static const ValueKey<String> preloadWifiOnlySwitchKey = ValueKey<String>(
    'settings-download-cache-preload-wifi-only-switch',
  );
  static const ValueKey<String> downloadGroupKey = ValueKey<String>(
    'settings-download-cache-download-group',
  );
  static const ValueKey<String> includeImagesRowKey = ValueKey<String>(
    'settings-download-cache-include-images',
  );
  static const ValueKey<String> includeImagesSwitchKey = ValueKey<String>(
    'settings-download-cache-include-images-switch',
  );
  static const ValueKey<String> concurrencyRowKey = ValueKey<String>(
    'settings-download-cache-concurrency',
  );
  static const ValueKey<String> concurrencyDecreaseKey = ValueKey<String>(
    'settings-download-cache-concurrency-decrease',
  );
  static const ValueKey<String> concurrencyValueKey = ValueKey<String>(
    'settings-download-cache-concurrency-value',
  );
  static const ValueKey<String> concurrencyIncreaseKey = ValueKey<String>(
    'settings-download-cache-concurrency-increase',
  );
  static const ValueKey<String> concurrencyHintKey = ValueKey<String>(
    'settings-download-cache-concurrency-hint',
  );
  static const ValueKey<String> cacheGroupKey = ValueKey<String>(
    'settings-download-cache-storage-group',
  );
  static const ValueKey<String> pinnedLimitRowKey = ValueKey<String>(
    'settings-download-cache-pinned-limit',
  );
  static const ValueKey<String> pinnedLimitDropdownKey = ValueKey<String>(
    'settings-download-cache-pinned-limit-dropdown',
  );
  static const ValueKey<String> evictableLimitRowKey = ValueKey<String>(
    'settings-download-cache-evictable-limit',
  );
  static const ValueKey<String> evictableLimitDropdownKey = ValueKey<String>(
    'settings-download-cache-evictable-limit-dropdown',
  );
  static const ValueKey<String> cacheRowKey = ValueKey<String>(
    'settings-download-cache-entry',
  );
  static const ValueKey<String> cacheLimitsHintKey = ValueKey<String>(
    'settings-download-cache-cache-limits-hint',
  );

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final chapterCount = settings.preloadChapterCount.clamp(
      ReaderSettings.minPreloadChapterCount,
      ReaderSettings.maxPreloadChapterCount,
    );
    final imageCount = settings.preloadImageCount.clamp(
      ReaderSettings.minPreloadImageCount,
      ReaderSettings.maxPreloadImageCount,
    );
    final imagePreloadEnabled = chapterCount > 0;
    final effectiveImageCount = math.min(imageCount, chapterCount);
    final showCache = cacheLabel != null || onOpenCache != null;

    return Column(
      key: sectionKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _GroupHeader(key: preloadGroupKey, title: '阅读预加载'),
        _StepperRow(
          key: SettingsAppearanceSection.preloadRowKey,
          icon: Icons.download_for_offline_outlined,
          title: '预加载章节数',
          subtitle: '读完当前章后后台预取后续章节正文；0 = 关闭',
          valueText: chapterCount == 0 ? '关闭' : '$chapterCount 章',
          decreaseKey: SettingsAppearanceSection.preloadDecreaseKey,
          valueKey: SettingsAppearanceSection.preloadValueKey,
          increaseKey: SettingsAppearanceSection.preloadIncreaseKey,
          decreaseTooltip: '减少预加载章节数',
          increaseTooltip: '增加预加载章节数',
          canDecrease: chapterCount > ReaderSettings.minPreloadChapterCount,
          canIncrease: chapterCount < ReaderSettings.maxPreloadChapterCount,
          palette: palette,
          onDecrease: () => onChanged(
            settings.copyWith(preloadChapterCount: chapterCount - 1),
          ),
          onIncrease: () => onChanged(
            settings.copyWith(preloadChapterCount: chapterCount + 1),
          ),
        ),
        _rowDivider(palette),
        _StepperRow(
          key: preloadImagesRowKey,
          icon: Icons.image_outlined,
          title: '预加载图片数',
          subtitle: '预取后续章节图片的数量；0 = 关闭',
          valueText: imageCount == 0 ? '关闭' : '$imageCount 章',
          decreaseKey: preloadImagesDecreaseKey,
          valueKey: preloadImagesValueKey,
          increaseKey: preloadImagesIncreaseKey,
          decreaseTooltip: '减少预加载图片数',
          increaseTooltip: '增加预加载图片数',
          canDecrease:
              imagePreloadEnabled &&
              imageCount > ReaderSettings.minPreloadImageCount,
          canIncrease:
              imagePreloadEnabled &&
              imageCount < ReaderSettings.maxPreloadImageCount,
          palette: palette,
          onDecrease: () => onChanged(
            settings.copyWith(preloadImageCount: imageCount - 1),
          ),
          onIncrease: () => onChanged(
            settings.copyWith(preloadImageCount: imageCount + 1),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
          child: Text(
            !imagePreloadEnabled
                ? '章节预取已关闭，图片预取随之关闭'
                : '生效：$effectiveImageCount 章'
                      '${effectiveImageCount < imageCount ? '（受章节预取章数限制）' : ''}',
            key: preloadImagesHintKey,
            style: _sans(palette, size: 12, color: palette.muted).copyWith(
              height: 1.5,
            ),
          ),
        ),
        _rowDivider(palette),
        _SwitchRow(
          key: preloadWifiOnlyRowKey,
          icon: Icons.wifi_outlined,
          title: '仅 WiFi 下预加载',
          subtitle: '移动网络下不后台预加载，连接 WiFi 后继续；手动阅读不受影响',
          value: settings.preloadWifiOnly,
          switchKey: preloadWifiOnlySwitchKey,
          palette: palette,
          onChanged: (next) =>
              onChanged(settings.copyWith(preloadWifiOnly: next)),
        ),
        const SizedBox(height: 10),
        _GroupHeader(key: downloadGroupKey, title: '下载'),
        _SwitchRow(
          key: includeImagesRowKey,
          icon: Icons.photo_library_outlined,
          title: '整本下载包含图片',
          subtitle: '整本下载时同时保存图片；关闭后仅下载正文，更快、更省空间',
          value: settings.downloadIncludeImages,
          switchKey: includeImagesSwitchKey,
          palette: palette,
          onChanged: (next) =>
              onChanged(settings.copyWith(downloadIncludeImages: next)),
        ),
        _rowDivider(palette),
        _StepperRow(
          key: concurrencyRowKey,
          icon: Icons.speed_outlined,
          title: '图片下载并发',
          subtitle: '整本下载时同时下载的图片数；过高可能被源站限流',
          valueText: '${settings.downloadImageConcurrency}',
          decreaseKey: concurrencyDecreaseKey,
          valueKey: concurrencyValueKey,
          increaseKey: concurrencyIncreaseKey,
          decreaseTooltip: '减少图片下载并发',
          increaseTooltip: '增加图片下载并发',
          canDecrease:
              settings.downloadImageConcurrency >
              ReaderSettings.minDownloadImageConcurrency,
          canIncrease:
              settings.downloadImageConcurrency <
              ReaderSettings.maxDownloadImageConcurrency,
          palette: palette,
          onDecrease: () => onChanged(
            settings.copyWith(
              downloadImageConcurrency: settings.downloadImageConcurrency - 1,
            ),
          ),
          onIncrease: () => onChanged(
            settings.copyWith(
              downloadImageConcurrency: settings.downloadImageConcurrency + 1,
            ),
          ),
        ),
        const _HintText('过高可能被源站限流', key: concurrencyHintKey),
        const SizedBox(height: 10),
        _GroupHeader(key: cacheGroupKey, title: '缓存与存储'),
        _OptionRow(
          key: pinnedLimitRowKey,
          icon: Icons.push_pin_outlined,
          title: '固定保留图片上限',
          subtitle: '整本下载固定的离线图片单独配额；0 = 不保存离线图片',
          dropdownKey: pinnedLimitDropdownKey,
          current: settings.imagePinnedMaxBytes,
          options: kPinnedImageLimitOptions,
          palette: palette,
          onChanged: (bytes) =>
              onChanged(settings.copyWith(imagePinnedMaxBytes: bytes)),
        ),
        _rowDivider(palette),
        _OptionRow(
          key: evictableLimitRowKey,
          icon: Icons.auto_delete_outlined,
          title: '可淘汰图片缓存上限',
          subtitle: '阅读时缓存的图片，超过上限按最久未使用自动淘汰',
          dropdownKey: evictableLimitDropdownKey,
          current: settings.imageCacheMaxBytes,
          options: kEvictableImageLimitOptions,
          palette: palette,
          onChanged: (bytes) =>
              onChanged(settings.copyWith(imageCacheMaxBytes: bytes)),
        ),
        if (showCache) ...<Widget>[
          _rowDivider(palette),
          _CacheEntryRow(
            key: cacheRowKey,
            icon: Icons.inventory_2_outlined,
            title: '缓存管理',
            subtitle: '按分类查看占用，清理需确认',
            cacheLabel: cacheLabel,
            cacheLabelReader: cacheLabelReader,
            palette: palette,
            onOpenCache: onOpenCache,
          ),
        ],
        const _HintText(
          '固定保留与可淘汰图片分开计配额；固定保留图片不因调低上限被删除，'
          '可淘汰图片会按最久未使用淘汰。',
          key: cacheLimitsHintKey,
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 行组件
// ---------------------------------------------------------------------------

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
      child: Text(
        title,
        style: _sans(
          palette,
          size: 12.5,
          weight: FontWeight.w700,
          color: palette.accent,
        ),
      ),
    );
  }
}

class _IconBadge extends StatelessWidget {
  const _IconBadge({required this.icon, required this.palette});

  final IconData icon;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: palette.greenSoft,
        border: Border.all(color: palette.line),
      ),
      child: Icon(icon, size: 18, color: palette.green),
    );
  }
}

class _TitleBlock extends StatelessWidget {
  const _TitleBlock({
    required this.title,
    required this.subtitle,
    required this.palette,
  });

  final String title;
  final String subtitle;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        Text(title, style: _serif(palette, size: 16, weight: FontWeight.w700)),
        const SizedBox(height: 3),
        Text(subtitle, style: _sans(palette, size: 12, color: palette.muted)),
      ],
    );
  }
}

class _StepperRow extends StatelessWidget {
  const _StepperRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.valueText,
    required this.decreaseKey,
    required this.valueKey,
    required this.increaseKey,
    required this.decreaseTooltip,
    required this.increaseTooltip,
    required this.canDecrease,
    required this.canIncrease,
    required this.palette,
    required this.onDecrease,
    required this.onIncrease,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String valueText;
  final Key decreaseKey;
  final Key valueKey;
  final Key increaseKey;
  final String decreaseTooltip;
  final String increaseTooltip;
  final bool canDecrease;
  final bool canIncrease;
  final ModuPalette palette;
  final VoidCallback onDecrease;
  final VoidCallback onIncrease;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
      child: Row(
        children: <Widget>[
          _IconBadge(icon: icon, palette: palette),
          const SizedBox(width: 12),
          Expanded(child: _TitleBlock(title: title, subtitle: subtitle, palette: palette)),
          const SizedBox(width: 10),
          _RoundStepButton(
            key: decreaseKey,
            icon: Icons.remove_circle_outline,
            tooltip: decreaseTooltip,
            palette: palette,
            onTap: canDecrease ? onDecrease : null,
          ),
          SizedBox(
            width: 52,
            child: Center(
              child: Text(
                valueText,
                key: valueKey,
                style: _sans(
                  palette,
                  size: 13,
                  weight: FontWeight.w600,
                  color: palette.green,
                ),
              ),
            ),
          ),
          _RoundStepButton(
            key: increaseKey,
            icon: Icons.add_circle_outline,
            tooltip: increaseTooltip,
            palette: palette,
            onTap: canIncrease ? onIncrease : null,
          ),
        ],
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.switchKey,
    required this.palette,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final Key switchKey;
  final ModuPalette palette;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
      child: Row(
        children: <Widget>[
          _IconBadge(icon: icon, palette: palette),
          const SizedBox(width: 12),
          Expanded(child: _TitleBlock(title: title, subtitle: subtitle, palette: palette)),
          const SizedBox(width: 10),
          Switch(key: switchKey, value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

class _OptionRow extends StatelessWidget {
  const _OptionRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.dropdownKey,
    required this.current,
    required this.options,
    required this.palette,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Key dropdownKey;
  final int current;
  final List<({int bytes, String label})> options;
  final ModuPalette palette;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final hasCurrent = options.any((option) => option.bytes == current);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
      child: Row(
        children: <Widget>[
          _IconBadge(icon: icon, palette: palette),
          const SizedBox(width: 12),
          Expanded(child: _TitleBlock(title: title, subtitle: subtitle, palette: palette)),
          const SizedBox(width: 10),
          DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              key: dropdownKey,
              value: hasCurrent ? current : null,
              hint: Text(
                hasCurrent ? '' : '自定义',
                style: _sans(palette, size: 13, color: palette.muted),
              ),
              isDense: true,
              borderRadius: BorderRadius.circular(12),
              style: _sans(
                palette,
                size: 13,
                weight: FontWeight.w600,
                color: palette.green,
              ),
              items: <DropdownMenuItem<int>>[
                for (final option in options)
                  DropdownMenuItem<int>(
                    value: option.bytes,
                    child: Text(option.label),
                  ),
              ],
              onChanged: (value) {
                if (value == null) return;
                onChanged(value);
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.status,
    required this.palette,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String status;
  final ModuPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ModuAction(
      label: '$title，$status',
      onPressed: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kSettingsRowHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
          child: Row(
            children: <Widget>[
              _IconBadge(icon: icon, palette: palette),
              const SizedBox(width: 12),
              Expanded(child: _TitleBlock(title: title, subtitle: subtitle, palette: palette)),
              const SizedBox(width: 10),
              Text(
                status,
                style: _sans(
                  palette,
                  size: 13,
                  weight: FontWeight.w600,
                  color: palette.green,
                ),
              ),
              const SizedBox(width: 6),
              Icon(Icons.chevron_right, size: 20, color: palette.muted),
            ],
          ),
        ),
      ),
    );
  }
}

/// 缓存管理入口行：持有当前占用摘要，打开管理页返回后重读摘要并刷新。
///
/// [cacheLabel] 是打开设置路由时的快照；[cacheLabelReader] 非空时，管理页
/// 关闭（清理完成）后重读占用，避免入口一直显示旧值。
class _CacheEntryRow extends StatefulWidget {
  const _CacheEntryRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.cacheLabel,
    required this.cacheLabelReader,
    required this.palette,
    required this.onOpenCache,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? cacheLabel;
  final Future<String?> Function()? cacheLabelReader;
  final ModuPalette palette;
  final Future<void> Function()? onOpenCache;

  @override
  State<_CacheEntryRow> createState() => _CacheEntryRowState();
}

class _CacheEntryRowState extends State<_CacheEntryRow> {
  String? _label;
  /// 正在打开缓存管理页（含返回后的摘要刷新）：期间忽略重复点击。
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    _label = widget.cacheLabel;
  }

  @override
  void didUpdateWidget(covariant _CacheEntryRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cacheLabel != widget.cacheLabel &&
        widget.cacheLabel != null) {
      _label = widget.cacheLabel;
    }
  }

  /// 重读缓存占用摘要并刷新显示；读取失败显示「读取失败」。
  Future<void> _refreshLabel() async {
    final reader = widget.cacheLabelReader;
    if (reader == null) return;
    String? next;
    try {
      next = await reader();
    } catch (_) {
      next = '读取失败';
    }
    if (!mounted) return;
    setState(() => _label = next);
  }

  /// 打开缓存管理页，返回后重读摘要：清理可淘汰缓存后入口占用同步更新。
  Future<void> _openCacheManagement() async {
    final open = widget.onOpenCache;
    if (open == null || _opening) return;
    setState(() => _opening = true);
    try {
      await open();
      if (!mounted) return;
      await _refreshLabel();
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = _label ?? widget.cacheLabel;
    return _EntryRow(
      icon: widget.icon,
      title: widget.title,
      subtitle: widget.subtitle,
      status: label ?? '查看',
      palette: widget.palette,
      onTap: widget.onOpenCache == null
          ? () {}
          : () => unawaited(_openCacheManagement()),
    );
  }
}

class _RoundStepButton extends StatelessWidget {
  const _RoundStepButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.palette,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final ModuPalette palette;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      icon: Icon(icon, size: 19, color: enabled ? palette.text : palette.line),
      style: IconButton.styleFrom(
        backgroundColor: palette.paper,
        disabledBackgroundColor: palette.paper.withValues(alpha: 0.5),
        side: BorderSide(color: palette.line),
        minimumSize: const Size.square(kModuMinTapTarget),
        padding: EdgeInsets.zero,
      ),
    );
  }
}

class _HintText extends StatelessWidget {
  const _HintText(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
      child: Text(
        text,
        style: _sans(
          palette,
          size: 12,
          color: palette.muted,
        ).copyWith(height: 1.5),
      ),
    );
  }
}

Widget _rowDivider(ModuPalette palette) {
  return Divider(height: 1, thickness: 1, color: palette.line);
}

TextStyle _sans(
  ModuPalette palette, {
  double size = 14,
  FontWeight weight = FontWeight.w400,
  Color? color,
}) {
  return TextStyle(
    fontFamily: kShelfSansFallback.first,
    fontFamilyFallback: kShelfSansFallback,
    fontSize: size,
    fontWeight: weight,
    color: color ?? palette.text,
    height: 1.4,
  );
}

TextStyle _serif(
  ModuPalette palette, {
  double size = 16,
  FontWeight weight = FontWeight.w700,
  Color? color,
}) {
  return TextStyle(
    fontFamily: kReaderSerifFallback.first,
    fontFamilyFallback: kReaderSerifFallback,
    fontSize: size,
    fontWeight: weight,
    color: color ?? palette.ink,
    height: 1.3,
  );
}

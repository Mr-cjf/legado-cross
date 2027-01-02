/// 缓存管理页（M3 / U-46）：三类占用展示 + 一键清理可淘汰缓存（带二次确认）。
///
/// 数据来源由调用方注入（[statsReader]）：
/// - 可淘汰图片缓存 / 固定保留图片 / 整本下载章节正文三类占用来自
///   `ReaderCacheStatsService`（经 `ReaderDownloadManager.cacheStats()` 或直接注入）；
/// - 上限取自设置 [settingsReader] 的 `imageCacheMaxBytes` 与 `imagePinnedMaxBytes`；
/// - 清理只清可淘汰层（[clearEvictable] → `ReaderImageCache.clear()`），固定保留层
///   与按书清理本期不做（后续）。
///
/// 页内状态：加载中 / 读取失败（可重试）/ 空态 / 有数据；清理中按钮禁用并显示
/// 「正在清理…」。二次确认默认焦点在「取消」，确认后清理并刷新占用。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../data/reader_cache_stats.dart';
import '../data/reader_settings.dart';
import 'reader_theme.dart';

/// 缓存占用读取回调（由调用方注入）。
typedef ReaderCacheStatsReader = Future<ReaderCacheStats> Function();

/// 字节数格式化：`0 B` / `1023 B` / `86.4 MiB` / `512 MiB` / `1 GiB`。
///
/// 1 位小数、整数时省略小数；设置页缓存占用摘要与页面展示共用同一口径。
String formatReaderCacheBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const int kib = 1024;
  const int mib = 1024 * 1024;
  const int gib = 1024 * 1024 * 1024;
  if (bytes < kib) return '$bytes B';
  if (bytes < mib) return '${_trim(bytes / kib)} KiB';
  if (bytes < gib) return '${_trim(bytes / mib)} MiB';
  return '${_trim(bytes / gib)} GiB';
}

String _trim(double value) {
  final fixed = value.toStringAsFixed(1);
  return fixed.endsWith('.0') ? fixed.substring(0, fixed.length - 2) : fixed;
}

/// 缓存管理页：返回 + 标题、占用总览、三类占用、清理操作与页脚说明。
class ReaderCacheManagementPage extends StatefulWidget {
  const ReaderCacheManagementPage({
    super.key,
    required this.statsReader,
    required this.settingsReader,
    this.clearEvictable,
  });

  /// 读取三类缓存占用（字节）。
  final ReaderCacheStatsReader statsReader;

  /// 读取最新设置（上限展示用）。
  final ReaderSettings Function() settingsReader;

  /// 清理可淘汰图片缓存；为 null 时「清理可淘汰缓存」按钮禁用。
  final Future<void> Function()? clearEvictable;

  static const ValueKey<String> pageKey = ValueKey<String>(
    'reader-cache-management-page',
  );
  static const ValueKey<String> loadingKey = ValueKey<String>(
    'reader-cache-management-loading',
  );
  static const ValueKey<String> errorKey = ValueKey<String>(
    'reader-cache-management-error',
  );
  static const ValueKey<String> retryKey = ValueKey<String>(
    'reader-cache-management-retry',
  );
  static const ValueKey<String> totalKey = ValueKey<String>(
    'reader-cache-management-total',
  );
  static const ValueKey<String> evictableRowKey = ValueKey<String>(
    'reader-cache-management-evictable',
  );
  static const ValueKey<String> evictableUsageKey = ValueKey<String>(
    'reader-cache-management-evictable-usage',
  );
  static const ValueKey<String> pinnedRowKey = ValueKey<String>(
    'reader-cache-management-pinned',
  );
  static const ValueKey<String> pinnedUsageKey = ValueKey<String>(
    'reader-cache-management-pinned-usage',
  );
  static const ValueKey<String> chaptersRowKey = ValueKey<String>(
    'reader-cache-management-chapters',
  );
  static const ValueKey<String> chaptersUsageKey = ValueKey<String>(
    'reader-cache-management-chapters-usage',
  );
  static const ValueKey<String> emptyKey = ValueKey<String>(
    'reader-cache-management-empty',
  );
  static const ValueKey<String> clearButtonKey = ValueKey<String>(
    'reader-cache-management-clear',
  );
  static const ValueKey<String> confirmDialogKey = ValueKey<String>(
    'reader-cache-management-confirm',
  );
  static const ValueKey<String> confirmCancelKey = ValueKey<String>(
    'reader-cache-management-confirm-cancel',
  );
  static const ValueKey<String> confirmOkKey = ValueKey<String>(
    'reader-cache-management-confirm-ok',
  );

  @override
  State<ReaderCacheManagementPage> createState() =>
      _ReaderCacheManagementPageState();
}

class _ReaderCacheManagementPageState extends State<ReaderCacheManagementPage> {
  ReaderCacheStats? _stats;
  bool _loading = true;
  bool _failed = false;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  /// 读取占用。[showSpinner] 为 false 时静默刷新：不把整页切回加载态，
  /// 清理期间仍保留占用卡片、「正在清理…」按钮态与页脚说明；静默失败保留
  /// 已有数据（下次打开页面再报读取失败）。返回是否读取成功，供调用方
  /// 判断刷新后能否据此计算释放量。
  Future<bool> _load({bool showSpinner = true}) async {
    if (!mounted) return false;
    if (showSpinner) {
      setState(() {
        _loading = true;
        _failed = false;
      });
    }
    try {
      final stats = await widget.statsReader();
      if (!mounted) return false;
      setState(() {
        _stats = stats;
        _loading = false;
        _failed = false;
      });
      return true;
    } catch (_) {
      if (!mounted) return false;
      if (!showSpinner) return false;
      setState(() {
        _loading = false;
        _failed = true;
      });
      return false;
    }
  }

  Future<void> _confirmClear() async {
    final stats = _stats;
    if (stats == null || widget.clearEvictable == null || _clearing) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: ReaderCacheManagementPage.confirmDialogKey,
        title: const Text('清理可淘汰图片缓存？'),
        content: Text(
          '将释放约 ${formatReaderCacheBytes(stats.evictableImageBytes)}。'
          '固定保留的离线图片与已缓存章节正文不受影响；再次阅读时这些图片需要重新下载。',
        ),
        actions: <Widget>[
          TextButton(
            key: ReaderCacheManagementPage.confirmCancelKey,
            autofocus: true,
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: ReaderCacheManagementPage.confirmOkKey,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清理'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _clear(stats.evictableImageBytes);
  }

  Future<void> _clear(int beforeBytes) async {
    final clear = widget.clearEvictable;
    if (clear == null || _clearing) return;
    setState(() => _clearing = true);
    try {
      await clear();
      if (!mounted) return;
      // 清理后静默刷新：保留页内数据与「正在清理…」按钮态，直到读取完成。
      final refreshed = await _load(showSpinner: false);
      if (!mounted) return;
      if (!refreshed) {
        // 刷新失败时旧占用仍是清理前的值，不能据此算出「释放 0 B」。
        _showSnack('已清理可淘汰缓存');
        return;
      }
      final afterBytes = _stats?.evictableImageBytes ?? 0;
      final released = math.max(0, beforeBytes - afterBytes);
      _showSnack('已清理可淘汰缓存，释放 ${formatReaderCacheBytes(released)}');
    } catch (_) {
      if (!mounted) return;
      _showSnack('清理失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  void _showSnack(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          message,
          key: const ValueKey<String>('reader-cache-management-snack'),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final settings = widget.settingsReader();
    return Scaffold(
      key: ReaderCacheManagementPage.pageKey,
      appBar: AppBar(title: const Text('缓存管理')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          children: <Widget>[
            if (_loading)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 48),
                child: Column(
                  key: ReaderCacheManagementPage.loadingKey,
                  children: const <Widget>[
                    CircularProgressIndicator(),
                    SizedBox(height: 12),
                    Text('正在读取缓存占用'),
                  ],
                ),
              )
            else if (_failed || _stats == null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 40),
                child: Column(
                  children: <Widget>[
                    Text(
                      '缓存占用读取失败',
                      key: ReaderCacheManagementPage.errorKey,
                      style: _sans(
                        palette,
                        size: 15,
                        weight: FontWeight.w600,
                        color: palette.errorInk,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      key: ReaderCacheManagementPage.retryKey,
                      onPressed: () => unawaited(_load()),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              )
            else
              ..._buildContent(palette, settings, _stats!),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildContent(
    ModuPalette palette,
    ReaderSettings settings,
    ReaderCacheStats stats,
  ) {
    final isEmpty = stats.totalBytes == 0;
    final canClear = stats.evictableImageBytes > 0 &&
        widget.clearEvictable != null &&
        !_clearing;
    return <Widget>[
      _TotalCard(stats: stats, palette: palette),
      const SizedBox(height: 14),
      _UsageRow(
        key: ReaderCacheManagementPage.evictableRowKey,
        icon: Icons.auto_delete_outlined,
        title: '可淘汰图片缓存',
        subtitle: '阅读时自动缓存，超限按最久未使用淘汰',
        usageKey: ReaderCacheManagementPage.evictableUsageKey,
        usage: '${formatReaderCacheBytes(stats.evictableImageBytes)} / '
            '${formatReaderCacheBytes(settings.imageCacheMaxBytes)}',
        palette: palette,
      ),
      const SizedBox(height: 10),
      _UsageRow(
        key: ReaderCacheManagementPage.pinnedRowKey,
        icon: Icons.push_pin_outlined,
        title: '固定保留图片',
        subtitle: settings.imagePinnedMaxBytes == 0
            ? '固定保留图片上限为 0，不会保存离线图片'
            : '整本下载固定的离线图片，不自动淘汰',
        usageKey: ReaderCacheManagementPage.pinnedUsageKey,
        usage: '${formatReaderCacheBytes(stats.pinnedImageBytes)} / '
            '${formatReaderCacheBytes(settings.imagePinnedMaxBytes)}',
        palette: palette,
      ),
      const SizedBox(height: 10),
      _UsageRow(
        key: ReaderCacheManagementPage.chaptersRowKey,
        icon: Icons.menu_book_outlined,
        title: '整本下载',
        subtitle: '整本下载缓存的章节正文；按书清理后续在书籍详情页处理',
        usageKey: ReaderCacheManagementPage.chaptersUsageKey,
        usage: formatReaderCacheBytes(stats.chapterBodyBytes),
        palette: palette,
      ),
      if (isEmpty)
        Padding(
          key: ReaderCacheManagementPage.emptyKey,
          padding: const EdgeInsets.only(top: 14),
          child: Text(
            '暂无离线图片或缓存内容：阅读或整本下载后，占用会显示在这里。',
            style: _sans(palette, size: 12, color: palette.muted),
          ),
        ),
      const SizedBox(height: 16),
      FilledButton(
        key: ReaderCacheManagementPage.clearButtonKey,
        onPressed: canClear
            ? () => unawaited(_confirmClear())
            : null,
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(46),
        ),
        child: Text(_clearing ? '正在清理…' : '清理可淘汰缓存'),
      ),
      const SizedBox(height: 8),
      Text(
        '清理只影响可淘汰的图片缓存，不删除固定保留的离线图片、已缓存的章节正文、书架与阅读进度。',
        style: _sans(palette, size: 12, color: palette.muted).copyWith(
          height: 1.5,
        ),
      ),
    ];
  }
}

class _TotalCard extends StatelessWidget {
  const _TotalCard({required this.stats, required this.palette});

  final ReaderCacheStats stats;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '缓存总占用',
            style: _sans(palette, size: 12, color: palette.muted),
          ),
          const SizedBox(height: 4),
          Text(
            formatReaderCacheBytes(stats.totalBytes),
            key: ReaderCacheManagementPage.totalKey,
            style: _serif(palette, size: 24, weight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class _UsageRow extends StatelessWidget {
  const _UsageRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.usageKey,
    required this.usage,
    required this.palette,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Key usageKey;
  final String usage;
  final ModuPalette palette;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.line),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 20, color: palette.green),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: _serif(palette, size: 14, weight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: _sans(palette, size: 12, color: palette.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(
            usage,
            key: usageKey,
            style: _sans(
              palette,
              size: 13,
              weight: FontWeight.w600,
              color: palette.green,
            ),
          ),
        ],
      ),
    );
  }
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

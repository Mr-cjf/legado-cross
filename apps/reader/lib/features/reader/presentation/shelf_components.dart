import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../application/agent_integration_controller.dart';
import '../data/reader_controller.dart';
import '../data/reader_models.dart';
import 'book_cover.dart';
import 'reader_theme.dart';

Iterable<String> splitBookSourceGroups(String? value) => (value ?? '')
    .split(RegExp(r'[,，;；\n]'))
    .map((group) => group.trim())
    .where((group) => group.isNotEmpty);

Future<bool> confirmShelfBookRemoval(BuildContext context, BookshelfBook book) async {
  final animation = MediaQuery.disableAnimationsOf(context)
      ? AnimationStyle.noAnimation
      : null;
  final title = '移除《${book.title}》？';
  final description = book.isDemo
      ? '会从书架移除这本书，同时清除它的阅读进度与本地缓存。'
      : '会从书架移除这本书，并清除阅读进度、书签和本地章节缓存。';
  List<Widget> actions(BuildContext dialogContext) => [
    TextButton(
      onPressed: () => Navigator.pop(dialogContext, false),
      child: const Text('取消'),
    ),
    TextButton(
      onPressed: () => Navigator.pop(dialogContext, true),
      style: TextButton.styleFrom(foregroundColor: Theme.of(dialogContext).colorScheme.error),
      child: const Text('移除'),
    ),
  ];

  final bool? confirmed;
  if (MediaQuery.sizeOf(context).width < 600) {
    confirmed = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      sheetAnimationStyle: animation,
      builder: (context) => SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(header: true, child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
                const SizedBox(height: 12),
                Text(description),
                const SizedBox(height: 12),
                Wrap(alignment: WrapAlignment.end, spacing: 8, children: actions(context)),
              ],
            ),
          ),
        ),
      ),
    );
  } else {
    confirmed = await showDialog<bool>(
      context: context,
      animationStyle: animation,
      builder: (context) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: Text(description),
        actions: actions(context),
      ),
    );
  }
  return confirmed == true;
}

/// 印章式品牌标识：琥珀渐变方块 + 衬线「墨」字。
class ShelfLogo extends StatelessWidget {
  const ShelfLogo({super.key, this.size = 36});

  final double size;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(size * 0.28),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color(0xFFF4BC7C),
              ShelfPalette.accent,
              ShelfPalette.accentDeep,
            ],
          ),
          boxShadow: [
            BoxShadow(
              color: ShelfPalette.accent.withValues(alpha: 0.30),
              blurRadius: size * 0.45,
              offset: Offset(0, size * 0.12),
            ),
          ],
        ),
        child: Text(
          '墨',
          style: TextStyle(
            color: ShelfPalette.onAccent,
            fontFamilyFallback: kReaderSerifFallback,
            fontSize: size * 0.52,
            fontWeight: FontWeight.w800,
            height: 1.0,
          ),
        ),
      ),
    );
  }
}

/// 品牌行：印章 + 「映想」+ 英文副标；trailing 可放页面级操作。
class ShelfBrandRow extends StatelessWidget {
  const ShelfBrandRow({
    super.key,
    this.subtitle = 'LEGADO-CROSS READER',
    this.trailing,
  });

  final String subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const ShelfLogo(size: 34),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '映想',
                style: TextStyle(
                  fontFamilyFallback: kReaderSerifFallback,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  height: 1.1,
                ),
              ),
              const SizedBox(height: 3),
              // 副标不在固定宽度里硬截断：放不下时自然换行，大字下仍完整可读。
              Text(
                subtitle,
                softWrap: true,
                style: TextStyle(
                  color: ModuPalette.of(context).muted,
                  fontSize: 9.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 2.0,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 8), trailing!],
      ],
    );
  }
}

/// 页面底图：深墨底 + 两团低饱和径向光晕，给纯色之外的氛围。
class ShelfBackdrop extends StatelessWidget {
  const ShelfBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: ShelfPalette.bgDeep),
        const IgnorePointer(child: _AmbientGlow()),
        child,
      ],
    );
  }
}

class _AmbientGlow extends StatelessWidget {
  const _AmbientGlow();

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned(
          top: -170,
          right: -130,
          child: _Glow(
            size: 460,
            color: ShelfPalette.accent.withValues(alpha: 0.10),
          ),
        ),
        Positioned(
          bottom: -220,
          left: -150,
          child: _Glow(
            size: 520,
            color: ShelfPalette.celadon.withValues(alpha: 0.07),
          ),
        ),
        Positioned(
          top: 220,
          left: -210,
          child: _Glow(
            size: 380,
            color: ShelfPalette.accentDeep.withValues(alpha: 0.06),
          ),
        ),
      ],
    );
  }
}

class _Glow extends StatelessWidget {
  const _Glow({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(colors: [color, color.withValues(alpha: 0)]),
      ),
    );
  }
}

/// 书架阅读进度。
class ShelfProgressBar extends StatelessWidget {
  const ShelfProgressBar({super.key, this.fraction, this.height = 3});

  final double? fraction;
  final double height;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final value = (fraction ?? 0).clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(99),
      child: LinearProgressIndicator(
        value: value,
        minHeight: height,
        color: palette.green,
        backgroundColor: palette.line,
      ),
    );
  }
}

/// 书架条目。封面和元信息打开阅读，菜单独立接受焦点。
class ShelfBookCard extends StatelessWidget {
  const ShelfBookCard({
    super.key,
    required this.book,
    required this.progress,
    required this.onTap,
    required this.onRemove,
    required this.formFactor,
    this.sourceName,
    this.listLayout = false,
    this.onDetail,
    this.onSwitchSource,
  });

  static const coverAspectRatio = 300 / 430;

  static const double _coverGap = 8;
  static const double _progressGap = 3;
  static const double _progressHeight = 3;
  static const double _titleFontSize = 14;
  static const double _titleFontSizeWide = 15;
  static const double _titleLineHeight = 1.25;
  static const double _metaFontSize = 12;
  static const double _metaLineHeight = 1.3;
  static const double _statusFontSize = 11.5;
  static const double _statusLineHeight = 1.3;

  /// 网格卡片完整显示封面与元信息所需的高度：封面按 [coverAspectRatio]，
  /// 元信息按 [build] 使用的同一组字号、行高与间距，随系统字体缩放增长。
  static double tileExtentFor(
    double width, {
    required bool compact,
    required TextScaler textScaler,
  }) {
    double line(double fontSize, double height) =>
        (textScaler.scale(fontSize) * height).ceilToDouble();
    final title = line(compact ? _titleFontSize : _titleFontSizeWide, _titleLineHeight);
    final meta = line(_metaFontSize, _metaLineHeight);
    final status = line(_statusFontSize, _statusLineHeight);
    return width / coverAspectRatio +
        _coverGap +
        title +
        meta * 2 +
        status +
        _progressGap +
        _progressHeight +
        1;
  }

  final BookshelfBook book;
  final ReadingProgress? progress;
  final VoidCallback onTap;
  final VoidCallback onRemove;
  final ReaderFormFactor formFactor;
  final String? sourceName;
  final bool listLayout;
  final VoidCallback? onDetail;
  final VoidCallback? onSwitchSource;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final fraction = progress?.bookFraction;
    final isFinished = progress?.isFinished ?? false;
    final hasStarted = progress?.hasStarted ?? false;
    final source = sourceName?.trim();
    final status = isFinished ? '已读完' : hasStarted ? percentLabel(fraction ?? 0) : '未读';
    final label = [
      '阅读《${book.title}》',
      if (book.author.isNotEmpty) book.author,
      if (book.isDemo) '演示书籍，离线可读',
      if (source != null && source.isNotEmpty) '来源 $source',
      status,
    ].join('，');

    final metadata = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(book.title, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: palette.ink,
            fontSize: formFactor.isCompact ? _titleFontSize : _titleFontSizeWide,
            fontWeight: FontWeight.w700, height: _titleLineHeight,
          ),
        ),
        if (book.author.isNotEmpty)
          Text(book.author, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(color: palette.muted, fontSize: _metaFontSize, height: _metaLineHeight),
          ),
        if (source != null && source.isNotEmpty)
          Text(source, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(color: palette.muted, fontSize: _metaFontSize, height: _metaLineHeight),
          ),
        Text(status, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: TextStyle(color: palette.green, fontSize: _statusFontSize, height: _statusLineHeight),
        ),
        if (hasStarted) ...[
          const SizedBox(height: _progressGap),
          ShelfProgressBar(fraction: fraction, height: _progressHeight),
        ],
      ],
    );
    final menu = PopupMenuButton<VoidCallback>(
      tooltip: '书籍操作',
      style: IconButton.styleFrom(
        minimumSize: const Size.square(kModuMinTapTarget),
      ),
      popUpAnimationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation : null,
      onSelected: (action) => action(),
      icon: DecoratedBox(
        decoration: BoxDecoration(color: palette.surface, shape: BoxShape.circle),
        child: Icon(Icons.more_horiz_rounded, color: palette.ink),
      ),
      itemBuilder: (context) => [
        if (onDetail case final action?)
          PopupMenuItem(value: action, height: kModuMinTapTarget, child: const Text('查看详情')),
        if (onSwitchSource case final action?)
          PopupMenuItem(value: action, height: kModuMinTapTarget, child: const Text('更换书源')),
        PopupMenuItem(value: onRemove, height: kModuMinTapTarget,
          child: Text('从书架移除', style: TextStyle(color: palette.errorInk)),
        ),
      ],
    );
    Widget cover(double width) => BookCover(
      title: book.title,
      subtitle: book.author,
      width: width,
      height: width / coverAspectRatio,
    );

    if (listLayout) {
      return DecoratedBox(
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: palette.line))),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(children: [
            Expanded(
              child: ModuAction(label: label, onPressed: onTap, child: Row(children: [
                cover(60),
                const SizedBox(width: 12),
                Expanded(child: metadata),
              ])),
            ),
            menu,
          ]),
        ),
      );
    }
    return Stack(
      children: [
        Positioned.fill(
          child: ModuAction(label: label, onPressed: onTap, child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(builder: (context, constraints) => cover(constraints.maxWidth)),
              const SizedBox(height: _coverGap),
              metadata,
            ],
          )),
        ),
        PositionedDirectional(top: 0, end: 0, child: menu),
      ],
    );
  }
}

/// 「继续阅读」宽卡：承接上次阅读的书、章节与全书进度。
class ShelfContinueCard extends StatelessWidget {
  const ShelfContinueCard({
    super.key,
    required this.book,
    required this.progress,
    required this.onContinue,
    required this.onRestart,
    required this.formFactor,
    this.minHeight = 0,
    this.showProgress = true,
  });

  final BookshelfBook book;
  final ReadingProgress progress;
  final VoidCallback onContinue;
  final VoidCallback onRestart;
  final ReaderFormFactor formFactor;
  final double minHeight;
  final bool showProgress;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final compact = formFactor.isCompact;
    final finished = progress.isFinished;
    final hasStarted = progress.hasStarted;
    final totalChapters = math.max(progress.chapterCount, 1);
    final chapterNo = (progress.chapterIndex + 1).clamp(1, totalChapters);
    final detail = finished
        ? '全书 $totalChapters 章 · 已读完'
        : '第 $chapterNo 章 · 全书 ${percentLabel(progress.bookFraction)}';
    final primaryLabel = finished ? '重新阅读' : hasStarted ? '继续阅读' : '开始阅读';

    final bookSummary = Row(
      children: [
        ExcludeSemantics(child: BookCover(
          title: book.title, subtitle: book.author,
          width: compact ? 50 : 60, height: compact ? 72 : 86,
        )),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('《${book.title}》', maxLines: 2, overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(color: palette.ink),
              ),
              const SizedBox(height: 4),
              Text(detail, style: TextStyle(color: palette.text)),
              if (showProgress) ...[
                const SizedBox(height: 8),
                ShelfProgressBar(fraction: progress.bookFraction, height: 4),
              ],
            ],
          ),
        ),
      ],
    );
    final primaryButton = FilledButton.icon(
      onPressed: finished ? onRestart : onContinue,
      icon: const Icon(Icons.play_arrow_rounded, size: 18),
      label: Text(primaryLabel),
      style: FilledButton.styleFrom(
        backgroundColor: palette.heroButton, foregroundColor: palette.onHeroButton,
        minimumSize: const Size(0, kModuMinTapTarget),
      ),
    );
    final restartButton = TextButton(
      onPressed: onRestart,
      style: TextButton.styleFrom(minimumSize: const Size(0, kModuMinTapTarget)),
      child: const Text('从头开始'),
    );

    return Container(
      constraints: BoxConstraints(minHeight: minHeight),
      alignment: Alignment.center,
      padding: EdgeInsets.all(compact || minHeight == 136 ? 12 : 20),
      decoration: BoxDecoration(
        color: palette.hero,
        borderRadius: BorderRadius.circular(compact ? 9 : 12),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final actions = [primaryButton, if (hasStarted && !finished) restartButton];
          if (compact || constraints.maxWidth < 426 || MediaQuery.textScalerOf(context).scale(14) > 20) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [bookSummary, const SizedBox(height: 8), Wrap(spacing: 8, children: actions)],
            );
          }
          return Row(
            children: [
              Expanded(child: bookSummary),
              const SizedBox(width: 16),
              Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end,
                children: actions,
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 书架筛选条（手机/平板）：全部 / 在读 / 已读完，带数量。
class ShelfFilterBar extends StatelessWidget {
  const ShelfFilterBar({
    super.key,
    required this.value,
    required this.countFor,
    required this.onChanged,
    this.showCounts = true,
  });

  final ShelfFilter value;
  final int Function(ShelfFilter filter) countFor;
  final ValueChanged<ShelfFilter> onChanged;
  final bool showCounts;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final filter in ShelfFilter.values)
          _FilterPill(
            label: filter.label,
            count: showCounts ? countFor(filter) : null,
            selected: filter == value,
            onTap: () => onChanged(filter),
          ),
      ],
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int? count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return Semantics(
      selected: selected,
      child: OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.square(kModuMinTapTarget),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          backgroundColor: selected ? palette.greenSoft : palette.surface,
          foregroundColor: selected ? palette.green : palette.text,
          side: BorderSide(color: palette.line),
          shape: const StadiumBorder(),
          animationDuration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : null,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(label),
          if (count != null) ...[const SizedBox(width: 6), Text('$count')],
        ]),
      ),
    );
  }
}

/// 带主导航和书架操作的桌面侧栏，平板用图标栏。
class ShelfSidebar extends StatelessWidget {
  const ShelfSidebar({
    super.key,
    required this.controller,
    required this.filter,
    required this.onFilterChanged,
    required this.onAddDemo,
    required this.onAddSource,
    required this.busy,
    required this.offlineChapters,
    this.agentController,
    this.onOpenAgent,
    this.onCheckAppUpdate,
    this.appUpdateBadge = false,
    this.appUpdateProgress,
    this.appUpdateStatus,
    this.rail = false,
    this.compactHeight = false,
    this.onOpenDiscover,
    this.onOpenSources,
    this.onOpenAssistant,
  });

  static const double width = 232;
  static const double railWidth = 80;

  final ReaderController controller;
  final ShelfFilter filter;
  final ValueChanged<ShelfFilter> onFilterChanged;
  final VoidCallback onAddDemo;
  final VoidCallback onAddSource;
  final bool busy;
  final int? offlineChapters;
  final bool rail;
  final bool compactHeight;
  final VoidCallback? onOpenDiscover;
  final VoidCallback? onOpenSources;
  final VoidCallback? onOpenAssistant;

  /// Agent 接入控制器；为 null 时不显示 AGENT 接入块。
  final AgentIntegrationController? agentController;
  final VoidCallback? onOpenAgent;

  /// 阅读 App 自身更新入口；为 null 时不显示（未注入更新管理器）。
  final VoidCallback? onCheckAppUpdate;

  /// 更新入口的角标（发现新版本、可安装或更新失败）。
  final bool appUpdateBadge;

  /// 更新入口的下载进度（0..1）；为 null 时不显示环形进度。
  final double? appUpdateProgress;

  /// 更新入口的状态文本（如「正在下载 45%」「第 1/3 次重试」）。
  final String? appUpdateStatus;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final legacyFilters = onOpenDiscover == null && onOpenSources == null;
    final padding = EdgeInsets.fromLTRB(
      rail ? 14 : 24,
      compactHeight ? 16 : rail ? 24 : 42,
      rail ? 14 : 24,
      compactHeight ? 12 : 24,
    );
    return Container(
      width: rail ? railWidth : width,
      decoration: BoxDecoration(
        color: palette.sidebar,
        border: Border(right: BorderSide(color: palette.line)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            key: const PageStorageKey('shelf-sidebar-scroll'),
            primary: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: constraints.hasBoundedHeight ? constraints.maxHeight : 0,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: padding,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (rail)
                          const Center(child: ShelfLogo(size: 32))
                        else
                          const ShelfBrandRow(),
                        SizedBox(height: compactHeight ? 12 : 24),
                        _SidebarNavItem(
                          icon: Icons.local_library_outlined,
                          label: legacyFilters && !rail ? '全部书籍' : '书架',
                          selected: !legacyFilters || filter == ShelfFilter.all,
                          rail: rail,
                          compactHeight: compactHeight,
                          onTap: () => onFilterChanged(ShelfFilter.all),
                        ),
                        if (legacyFilters && !rail)
                          for (final item in [ShelfFilter.reading, ShelfFilter.finished])
                            _SidebarNavItem(
                              icon: item == ShelfFilter.reading
                                  ? Icons.auto_stories_outlined : Icons.check_circle_outline,
                              label: item.label,
                              selected: filter == item,
                              rail: rail,
                              compactHeight: compactHeight,
                              onTap: () => onFilterChanged(item),
                            ),
                        if (onOpenDiscover case final open?)
                          _SidebarNavItem(
                            icon: Icons.explore_outlined,
                            label: '发现',
                            rail: rail,
                            compactHeight: compactHeight,
                            onTap: open,
                          ),
                        if (onOpenSources case final open?)
                          _SidebarNavItem(
                            icon: Icons.source_outlined,
                            label: '书源',
                            rail: rail,
                            compactHeight: compactHeight,
                            onTap: open,
                          ),
                        if (onOpenAssistant case final open?)
                          _SidebarNavItem(
                            icon: Icons.smart_toy_outlined,
                            label: 'AI 助手',
                            rail: rail,
                            compactHeight: compactHeight,
                            onTap: open,
                          ),
                        if (!rail && !compactHeight) ...[
                          const SizedBox(height: 12),
                          Divider(color: palette.line),
                          _StatRow(
                            label: '书架藏书',
                            value: '${controller.books.length} 本',
                          ),
                          _StatRow(
                            label: '本地缓存',
                            value: offlineChapters == null ? '…' : '$offlineChapters 章',
                          ),
                        ],
                        if (!rail && agentController != null) ...[
                          const SizedBox(height: 12),
                          Text('AGENT 接入', style: TextStyle(color: palette.muted, fontSize: 11)),
                          _AgentSidebarTile(controller: agentController!, onTap: onOpenAgent),
                        ],
                      ],
                    ),
                  ),
                  if (!rail)
                    Padding(
                      padding: EdgeInsets.fromLTRB(24, 0, 24, padding.bottom),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          OutlinedButton(
                            onPressed: busy ? null : onAddDemo,
                            child: Text(busy ? '正在添加…' : '加入演示书籍', textAlign: TextAlign.center),
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton(
                            onPressed: busy ? null : onAddSource,
                            child: const Text('添加书源', textAlign: TextAlign.center),
                          ),
                          if (onCheckAppUpdate case final check?) ...[
                            const SizedBox(height: 12),
                            AppUpdateEntryButton(
                              desktop: true,
                              onPressed: check,
                              badge: appUpdateBadge,
                              progress: appUpdateProgress,
                              status: appUpdateStatus,
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 数字徽标（待确认草案数量）。
class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      // 圆角胶囊：不固定高度，随文字缩放与「99+」等两位数自然加宽/加高。
      constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: ShelfPalette.accent,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        count > 99 ? '99+' : '$count',
        style: const TextStyle(
          color: ShelfPalette.onAccent,
          fontSize: 9.5,
          fontWeight: FontWeight.w800,
          height: 1.0,
        ),
      ),
    );
  }
}

/// 紧凑 / 平板档的「Agent 接入」入口按钮（带待确认草案数字徽标）。
class AgentEntryButton extends StatelessWidget {
  const AgentEntryButton({
    super.key,
    required this.controller,
    required this.onPressed,
  });

  final AgentIntegrationController controller;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final pending = controller.pendingCount;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            OutlinedButton.icon(
              key: const ValueKey<String>('agent-entry-button'),
              onPressed: onPressed,
              icon: const Icon(Icons.hub_rounded, size: 18),
              label: const Text('Agent 接入'),
            ),
            // 徽标包住整个按钮（悬在右上角外侧），避免压住图标与文字。
            if (pending > 0)
              Positioned(
                right: -6,
                top: -7,
                child: IgnorePointer(child: _CountBadge(count: pending)),
              ),
          ],
        );
      },
    );
  }
}

/// 平板档品牌行尾部的 Agent 状态点（点击打开面板）。
class AgentStatusDot extends StatelessWidget {
  const AgentStatusDot({
    super.key,
    required this.controller,
    required this.onTap,
  });

  final AgentIntegrationController controller;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final (Color color, String label) = _agentStatusOf(controller);
        final pending = controller.pendingCount;
        final semanticLabel = pending > 0
            ? 'Agent 接入：$label，待确认 $pending 个草案'
            : 'Agent 接入：$label';
        return Tooltip(
          message: semanticLabel,
          excludeFromSemantics: true,
          child: Semantics(
            button: true,
            label: semanticLabel,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: const ValueKey<String>('agent-status-dot'),
                onTap: onTap,
                borderRadius: BorderRadius.circular(999),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                          ),
                        ),
                        if (pending > 0) ...[
                          const SizedBox(width: 6),
                          _CountBadge(count: pending),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

(Color, String) _agentStatusOf(AgentIntegrationController controller) {
  if (!controller.enabled) return (ShelfPalette.faint, '已停止');
  if (controller.mcpRunning && controller.debugWsRunning) {
    return (ShelfPalette.celadon, '运行中');
  }
  if (controller.mcpError != null || controller.debugWsError != null) {
    return (ShelfPalette.danger, '错误');
  }
  if (controller.mcpRunning || controller.debugWsRunning) {
    return (ShelfPalette.celadon, '部分运行');
  }
  return (ShelfPalette.faint, '已停止');
}

/// 侧栏 AGENT 接入块的单行入口。
class _AgentSidebarTile extends StatelessWidget {
  const _AgentSidebarTile({required this.controller, required this.onTap});

  final AgentIntegrationController controller;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final (color, label) = _agentStatusOf(controller);
        final pending = controller.pendingCount;
        final semanticLabel = pending > 0
            ? 'Agent 接入：$label，待确认 $pending 个草案'
            : 'Agent 接入：$label';
        return Semantics(
          button: true,
          label: semanticLabel,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: const ValueKey<String>('agent-sidebar-tile'),
              onTap: onTap,
              borderRadius: BorderRadius.circular(12),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 11,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Agent 接入',
                          style: const TextStyle(
                            color: ShelfPalette.text,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (pending > 0) ...[
                        _CountBadge(count: pending),
                        const SizedBox(width: 6),
                      ],
                      Text(
                        label,
                        style: const TextStyle(
                          color: ShelfPalette.faint,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SidebarNavItem extends StatelessWidget {
  const _SidebarNavItem({
    required this.icon,
    required this.label,
    required this.onTap,
    required this.rail,
    required this.compactHeight,
    this.selected = false,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool rail;
  final bool compactHeight;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final color = selected ? palette.green : palette.text;
    final glyph = Icon(icon, color: color, size: 21);
    final item = ModuAction(
      label: label,
      onPressed: onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: selected ? palette.greenSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: compactHeight || !rail ? 44 : 52),
          child: Row(
            mainAxisAlignment: rail ? MainAxisAlignment.center : MainAxisAlignment.start,
            children: [
              if (selected)
                DecoratedBox(
                  decoration: BoxDecoration(color: palette.green, borderRadius: BorderRadius.circular(3)),
                  child: const SizedBox(width: 3, height: 20),
                ),
              SizedBox(width: rail ? 0 : selected ? 9 : 12),
              glyph,
              if (!rail) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w600)),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Semantics(
        selected: selected,
        child: rail ? Tooltip(message: label, excludeFromSemantics: true, child: item) : item,
      ),
    );
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(color: palette.muted, fontSize: 12.5),
          ),
        ),
        Text(
          value,
          style: TextStyle(
            color: palette.text,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

/// 空书架引导。
class ShelfEmptyState extends StatelessWidget {
  const ShelfEmptyState({
    super.key,
    required this.onAddDemo,
    required this.onAddSource,
    this.busy = false,
    this.onOpenSearch,
  });

  final VoidCallback onAddDemo;
  final VoidCallback onAddSource;
  final bool busy;
  final VoidCallback? onOpenSearch;

  @override
  Widget build(BuildContext context) {
    final palette = ModuPalette.of(context);
    final search = onOpenSearch;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 660),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 26),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: Icon(Icons.auto_stories_outlined, size: 44, color: palette.green),
              ),
              const SizedBox(height: 16),
              Semantics(
                header: true,
                child: Text(
                  '你的书架还是空的',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(color: palette.ink),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                search == null ? '加入演示书籍，或添加书源来找书。' : '从书源中找到想读的书，再放入书架。',
                textAlign: TextAlign.center,
                style: TextStyle(color: palette.muted),
              ),
              const SizedBox(height: 24),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                runSpacing: 12,
                children: [
                  if (search != null)
                    FilledButton(onPressed: search, child: const Text('去搜书')),
                  OutlinedButton(
                    onPressed: busy ? null : onAddDemo,
                    child: Text(busy ? '正在添加…' : '加入演示书籍'),
                  ),
                  OutlinedButton(
                    onPressed: busy ? null : onAddSource,
                    child: const Text('添加书源'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 某个分组下暂无书籍时的轻量提示。
class ShelfFilteredEmptyState extends StatelessWidget {
  const ShelfFilteredEmptyState({
    super.key,
    required this.filter,
    required this.onShowAll,
  });

  final ShelfFilter filter;
  final VoidCallback onShowAll;

  @override
  Widget build(BuildContext context) {
    final reading = filter == ShelfFilter.reading;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      decoration: BoxDecoration(
        color: ShelfPalette.surface.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            reading
                ? Icons.auto_stories_rounded
                : Icons.check_circle_outline_rounded,
            size: 34,
            color: ShelfPalette.faint,
          ),
          const SizedBox(height: 12),
          Text(
            '「${filter.label}」里还没有书',
            style: const TextStyle(
              color: ShelfPalette.text,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            reading ? '打开一本书开始阅读，进度会自动记在这里。' : '把一本书读到最后一章，它就会出现在这里。',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: ShelfPalette.muted,
              fontSize: 13,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 12),
          TextButton(onPressed: onShowAll, child: const Text('查看全部书籍')),
        ],
      ),
    );
  }
}

/// 启动画面：加载书架数据时的品牌过渡，以及加载失败时的重试入口。
class ShelfSplash extends StatelessWidget {
  const ShelfSplash({super.key, this.loadError, this.onRetry});

  final Object? loadError;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final failed = loadError != null;
    return ShelfBackdrop(
      child: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const ShelfLogo(size: 64),
                const SizedBox(height: 18),
                const Text(
                  '映想',
                  style: TextStyle(
                    color: ShelfPalette.text,
                    fontFamilyFallback: kReaderSerifFallback,
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    height: 1.1,
                  ),
                ),
                const SizedBox(height: 7),
                const Text(
                  'LEGADO-CROSS READER',
                  style: TextStyle(
                    color: ShelfPalette.faint,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 2.4,
                  ),
                ),
                const SizedBox(height: 32),
                if (!failed) ...[
                  const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: ShelfPalette.accent,
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    '正在打开你的书架…',
                    style: TextStyle(color: ShelfPalette.muted, fontSize: 13),
                  ),
                ] else ...[
                  Text(
                    '打开书架时出了点问题：$loadError',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: ShelfPalette.danger,
                      fontSize: 13.5,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (onRetry != null)
                    FilledButton.icon(
                      onPressed: onRetry,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('重试'),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 阅读 App 自身更新入口（与 AI 助手 dsh 的更新分开）。
///
/// 默认显示带字的「检查应用更新」；[iconOnly] 为 true 时收成一个 44×44 的
/// 系统更新图标，保留 tooltip 与语义标签，适合极窄屏或大字号品牌行。
///
/// [badge] 在图标/按钮上叠加提示圆点；[progress] 非空时用环形进度替换图标；
/// [status] 为非空时在文案下方显示一行状态说明（图标模式并入 tooltip 与语义）。
class AppUpdateEntryButton extends StatelessWidget {
  const AppUpdateEntryButton({
    super.key,
    required this.onPressed,
    this.iconOnly = false,
    this.desktop = false,
    this.badge = false,
    this.progress,
    this.status,
  });

  static const String label = '检查应用更新';
  static const String tooltip = '检查阅读 App 本身是否有新版本（与 AI 助手 dsh 的更新无关）';

  final VoidCallback onPressed;
  final bool iconOnly;

  /// 桌面侧栏底部使用：更宽松的按钮与 celadon 强调色。
  final bool desktop;

  /// 是否有需要提醒的状态（发现新版本、可安装、更新失败）。
  final bool badge;

  /// 下载进度（0..1）；非 null 时用环形进度替换图标。
  final double? progress;

  /// 状态文本（如「正在下载 45%」「第 1/3 次重试」）；非 null 时显示在文案下方。
  final String? status;

  @override
  Widget build(BuildContext context) {
    final statusText = status;
    final tooltipMessage = statusText == null
        ? tooltip
        : '$tooltip · $statusText';
    final semanticsLabel = statusText == null
        ? label
        : '$label · $statusText';
    final dot = Container(
      key: const ValueKey<String>('app-update-entry-badge'),
      width: 9,
      height: 9,
      decoration: BoxDecoration(
        color: ShelfPalette.accent,
        shape: BoxShape.circle,
        border: Border.all(color: ShelfPalette.surface, width: 1.5),
      ),
    );
    if (iconOnly) {
      return Tooltip(
        message: tooltipMessage,
        child: Semantics(
          button: true,
          label: semanticsLabel,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: const ValueKey<String>('app-update-entry'),
              onTap: onPressed,
              borderRadius: BorderRadius.circular(13),
              child: Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(13),
                  color: ShelfPalette.surface.withValues(alpha: 0.8),
                  border: Border.all(color: ShelfPalette.line),
                ),
                child: Stack(
                  alignment: Alignment.center,
                  clipBehavior: Clip.none,
                  children: [
                    if (progress != null)
                      SizedBox(
                        width: 30,
                        height: 30,
                        child: CircularProgressIndicator(
                          value: progress,
                          strokeWidth: 2.4,
                          color: ShelfPalette.accent,
                          backgroundColor: ShelfPalette.line,
                        ),
                      )
                    else
                      const Icon(
                        Icons.system_update_rounded,
                        size: 20,
                        color: ShelfPalette.accent,
                      ),
                    if (badge) Positioned(right: 5, top: 5, child: dot),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    final style = desktop
        ? OutlinedButton.styleFrom(
            foregroundColor: ShelfPalette.celadon,
            side: BorderSide(
              color: ShelfPalette.celadon.withValues(alpha: 0.42),
            ),
            minimumSize: const Size(44, 46),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(13),
            ),
            textStyle: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          )
        : OutlinedButton.styleFrom(
            minimumSize: const Size(44, 44),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            tapTargetSize: MaterialTapTargetSize.padded,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            textStyle: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          );
    final Widget icon = progress != null
        ? SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              value: progress,
              strokeWidth: 2,
              color: desktop ? ShelfPalette.celadon : null,
            ),
          )
        : const Icon(Icons.system_update_alt_rounded, size: 18);
    return Tooltip(
      message: tooltipMessage,
      child: OutlinedButton.icon(
        key: ValueKey<String>(
          desktop ? 'app-update-entry-desktop' : 'app-update-entry',
        ),
        onPressed: onPressed,
        style: style,
        icon: badge
            ? Stack(
                clipBehavior: Clip.none,
                children: [
                  icon,
                  Positioned(right: -3, top: -3, child: dot),
                ],
              )
            : icon,
        label: statusText == null
            ? const Text(label)
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(label),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 160),
                    child: Text(
                      statusText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        height: 1.2,
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

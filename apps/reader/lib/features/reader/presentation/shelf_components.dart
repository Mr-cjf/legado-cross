import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../application/agent_integration_controller.dart';
import '../data/reader_controller.dart';
import '../data/reader_models.dart';
import 'book_cover.dart';
import 'reader_theme.dart';

/// 书架视觉体系（“午夜书房”）：深墨绿底、琥珀强调、宋体标题。
/// 这里的组件不持有任何业务状态，全部通过回调与数据驱动，方便在阅读页/测试中复用。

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

/// 品牌行：印章 + 「墨读」+ 英文副标；trailing 可放页面级操作。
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
                '墨读',
                style: TextStyle(
                  color: ShelfPalette.text,
                  fontFamilyFallback: kReaderSerifFallback,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  height: 1.1,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: ShelfPalette.faint,
                  fontSize: 9.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 2.0,
                  height: 1.0,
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

/// 细进度条：琥珀渐变填充，未读时为暗轨。
class ShelfProgressBar extends StatelessWidget {
  const ShelfProgressBar({super.key, this.fraction, this.height = 3});

  final double? fraction;
  final double height;

  @override
  Widget build(BuildContext context) {
    final value = (fraction ?? 0).clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(99),
      child: LinearProgressIndicator(
        value: value,
        minHeight: height,
        color: ShelfPalette.accent,
        backgroundColor: ShelfPalette.line,
      ),
    );
  }
}

/// 书架网格卡片：封面 + 书名 + 作者 + 阅读进度；悬浮时封面轻抬、标题转琥珀。
class ShelfBookCard extends StatefulWidget {
  const ShelfBookCard({
    super.key,
    required this.book,
    required this.progress,
    required this.onTap,
    required this.onRemove,
    required this.formFactor,
  });

  final BookshelfBook book;
  final ReadingProgress? progress;
  final VoidCallback onTap;
  final VoidCallback onRemove;
  final ReaderFormFactor formFactor;

  @override
  State<ShelfBookCard> createState() => _ShelfBookCardState();
}

class _ShelfBookCardState extends State<ShelfBookCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final book = widget.book;
    final progress = widget.progress;
    final fraction = progress?.bookFraction;
    final isFinished = progress?.isFinished ?? false;
    final hasStarted = progress?.hasStarted ?? false;
    final compact = widget.formFactor.isCompact;
    final statusLabel = isFinished
        ? '已读完'
        : hasStarted
        ? percentLabel(fraction ?? 0)
        : '未读';
    final statusColor = isFinished
        ? ShelfPalette.celadon
        : hasStarted
        ? ShelfPalette.accent
        : ShelfPalette.faint;
    final coverRadius = compact ? 11.0 : 13.0;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Semantics(
        button: true,
        label: '《${book.title}》${book.author}，$statusLabel',
        child: Stack(
          children: [
            Positioned.fill(
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: widget.onTap,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AnimatedScale(
                        scale: _hovered ? 1.028 : 1.0,
                        duration: ReaderMotion.fast,
                        curve: ReaderMotion.emphasized,
                        child: AspectRatio(
                          aspectRatio: 3 / 4,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(coverRadius),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(
                                    alpha: _hovered ? 0.48 : 0.26,
                                  ),
                                  blurRadius: _hovered ? 24 : 11,
                                  offset: Offset(0, _hovered ? 10 : 6),
                                ),
                              ],
                            ),
                            child: BookCover(
                              title: book.title,
                              subtitle: book.author,
                              radius: coverRadius,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(height: compact ? 9 : 12),
                      Text(
                        book.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: _hovered
                              ? ShelfPalette.accent
                              : ShelfPalette.text,
                          fontSize: compact ? 14 : 15,
                          fontWeight: FontWeight.w700,
                          height: 1.25,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        book.author,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: ShelfPalette.muted,
                          fontSize: 12,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 7),
                      Row(
                        children: [
                          Expanded(child: ShelfProgressBar(fraction: fraction)),
                          const SizedBox(width: 7),
                          Text(
                            statusLabel,
                            style: TextStyle(
                              color: statusColor,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (book.isDemo)
              Positioned(
                top: 8,
                left: 8,
                child: Tooltip(
                  message: '内置演示书籍 · 离线可读',
                  child: Container(
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: ShelfPalette.bgDeep.withValues(alpha: 0.66),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: ShelfPalette.celadon.withValues(alpha: 0.5),
                      ),
                    ),
                    child: const Icon(
                      Icons.offline_pin_rounded,
                      size: 13,
                      color: ShelfPalette.celadon,
                    ),
                  ),
                ),
              ),
            Positioned(
              top: 6,
              right: 6,
              child: PopupMenuButton<String>(
                tooltip: '书籍操作',
                padding: EdgeInsets.zero,
                style: IconButton.styleFrom(
                  minimumSize: const Size(30, 30),
                  fixedSize: const Size(30, 30),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: const CircleBorder(),
                ),
                onSelected: (value) {
                  if (value == 'remove') {
                    widget.onRemove();
                  }
                },
                icon: Container(
                  width: 30,
                  height: 30,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: ShelfPalette.bgDeep.withValues(alpha: 0.62),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.16),
                    ),
                  ),
                  child: const Icon(
                    Icons.more_horiz_rounded,
                    size: 17,
                    color: ShelfPalette.text,
                  ),
                ),
                itemBuilder: (context) => const [
                  PopupMenuItem<String>(
                    value: 'remove',
                    height: 44,
                    child: Row(
                      children: [
                        Icon(
                          Icons.delete_outline_rounded,
                          size: 18,
                          color: ShelfPalette.danger,
                        ),
                        SizedBox(width: 8),
                        Text(
                          '从书架移除',
                          style: TextStyle(color: ShelfPalette.text),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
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
  });

  final BookshelfBook book;
  final ReadingProgress progress;
  final VoidCallback onContinue;
  final VoidCallback onRestart;
  final ReaderFormFactor formFactor;

  @override
  Widget build(BuildContext context) {
    final compact = formFactor.isCompact;
    final finished = progress.isFinished;
    final hasStarted = progress.hasStarted;
    final totalChapters = math.max(progress.chapterCount, 1);
    final chapterNo = (progress.chapterIndex + 1).clamp(1, totalChapters);
    final label = finished ? '已读完 · 可以再读一遍' : '继续阅读';
    final detail = finished
        ? '全书 $totalChapters 章 · 已读完'
        : '第 $chapterNo 章 · 全书 ${percentLabel(progress.bookFraction)}';
    final primaryLabel = finished ? '重新阅读' : (hasStarted ? '继续阅读' : '开始阅读');

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [ShelfPalette.surfaceHigh, ShelfPalette.surface],
          ),
          border: Border.all(
            color: ShelfPalette.accent.withValues(alpha: 0.30),
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onContinue,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: Stack(
              children: [
                Positioned(
                  top: -56,
                  right: -46,
                  child: IgnorePointer(
                    child: Container(
                      width: 170,
                      height: 170,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: ShelfPalette.accent.withValues(alpha: 0.10),
                          width: 24,
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.all(compact ? 16 : 20),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final narrow = constraints.maxWidth < 520;
                      final texts = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 6,
                                height: 6,
                                decoration: const BoxDecoration(
                                  color: ShelfPalette.accent,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 7),
                              Flexible(
                                child: Text(
                                  label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: ShelfPalette.accent,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 1.2,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '《${book.title}》',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: ShelfPalette.text,
                              fontFamilyFallback: kReaderSerifFallback,
                              fontSize: compact ? 18 : 21,
                              fontWeight: FontWeight.w700,
                              height: 1.3,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            detail,
                            style: const TextStyle(
                              color: ShelfPalette.muted,
                              fontSize: 12.5,
                              height: 1.4,
                            ),
                          ),
                          const SizedBox(height: 11),
                          ShelfProgressBar(
                            fraction: progress.bookFraction,
                            height: 4,
                          ),
                        ],
                      );

                      final primaryButton = FilledButton.icon(
                        onPressed: onContinue,
                        icon: const Icon(Icons.play_arrow_rounded, size: 20),
                        label: Text(primaryLabel),
                      );
                      final restartButton = TextButton(
                        onPressed: onRestart,
                        child: const Text('从头开始'),
                      );

                      if (narrow) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                BookCover(
                                  title: book.title,
                                  subtitle: book.author,
                                  width: 56,
                                  height: 76,
                                  radius: 9,
                                ),
                                const SizedBox(width: 14),
                                Expanded(child: texts),
                              ],
                            ),
                            const SizedBox(height: 14),
                            Row(
                              children: [
                                Expanded(child: primaryButton),
                                if (hasStarted && !finished) ...[
                                  const SizedBox(width: 8),
                                  restartButton,
                                ],
                              ],
                            ),
                          ],
                        );
                      }

                      return Row(
                        children: [
                          BookCover(
                            title: book.title,
                            subtitle: book.author,
                            width: 60,
                            height: 82,
                            radius: 10,
                          ),
                          const SizedBox(width: 18),
                          Expanded(child: texts),
                          const SizedBox(width: 18),
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              primaryButton,
                              if (hasStarted && !finished) ...[
                                const SizedBox(height: 2),
                                restartButton,
                              ],
                            ],
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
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
  });

  final ShelfFilter value;
  final int Function(ShelfFilter filter) countFor;
  final ValueChanged<ShelfFilter> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final filter in ShelfFilter.values)
          _FilterPill(
            label: filter.label,
            count: countFor(filter),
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
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(99),
          onTap: onTap,
          child: AnimatedContainer(
            duration: ReaderMotion.fast,
            curve: ReaderMotion.enter,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              color: selected
                  ? ShelfPalette.accent.withValues(alpha: 0.16)
                  : ShelfPalette.surface.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(99),
              border: Border.all(
                color: selected
                    ? ShelfPalette.accent.withValues(alpha: 0.65)
                    : ShelfPalette.line,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: selected ? ShelfPalette.accent : ShelfPalette.muted,
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '$count',
                  style: TextStyle(
                    color: selected ? ShelfPalette.accent : ShelfPalette.faint,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 桌面端侧栏：品牌、分组导航、本机统计与书架动作。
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
  });

  static const double width = 268;

  final ReaderController controller;
  final ShelfFilter filter;
  final ValueChanged<ShelfFilter> onFilterChanged;
  final VoidCallback onAddDemo;
  final VoidCallback onAddSource;
  final bool busy;
  final int? offlineChapters;

  /// Agent 接入控制器；为 null 时不显示 AGENT 接入块。
  final AgentIntegrationController? agentController;
  final VoidCallback? onOpenAgent;

  /// 阅读 App 自身更新入口；为 null 时不显示（非 Android / Windows）。
  final VoidCallback? onCheckAppUpdate;

  IconData _iconFor(ShelfFilter filter) {
    return switch (filter) {
      ShelfFilter.all => Icons.local_library_rounded,
      ShelfFilter.reading => Icons.auto_stories_rounded,
      ShelfFilter.finished => Icons.check_circle_rounded,
    };
  }

  String _labelFor(ShelfFilter filter) {
    return filter == ShelfFilter.all ? '全部书籍' : filter.label;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF0B120F), Color(0xFF070C0A)],
        ),
        border: Border(right: BorderSide(color: ShelfPalette.line)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final minHeight = constraints.hasBoundedHeight
              ? constraints.maxHeight
              : 0.0;
          // 整栏可滚动：窗口足够高时品牌/导航与动作/页脚分居两端；
          // 窄高或大字号时整栏滚动，底部入口变多也不会溢出。
          return SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: minHeight),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Padding(
                        padding: EdgeInsets.fromLTRB(24, 28, 24, 24),
                        child: ShelfBrandRow(),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 24),
                            child: Text(
                              '书架',
                              style: TextStyle(
                                color: ShelfPalette.faint,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.8,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Column(
                              children: [
                                for (final item in ShelfFilter.values)
                                  _SidebarNavItem(
                                    icon: _iconFor(item),
                                    label: _labelFor(item),
                                    count: controller.countFor(item),
                                    selected: item == filter,
                                    onTap: () => onFilterChanged(item),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 20),
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 24),
                            child: Divider(
                              height: 1,
                              thickness: 1,
                              color: ShelfPalette.line,
                            ),
                          ),
                          const SizedBox(height: 18),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  '本机数据',
                                  style: TextStyle(
                                    color: ShelfPalette.faint,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 1.8,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                _StatRow(
                                  icon: Icons.menu_book_rounded,
                                  label: '书架藏书',
                                  value: '${controller.books.length} 本',
                                ),
                                const SizedBox(height: 9),
                                _StatRow(
                                  icon: Icons.cloud_off_rounded,
                                  label: '本地缓存',
                                  value: offlineChapters == null
                                      ? '…'
                                      : '$offlineChapters 章',
                                ),
                              ],
                            ),
                          ),
                          if (agentController != null) ...[
                            const SizedBox(height: 20),
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 24),
                              child: Divider(
                                height: 1,
                                thickness: 1,
                                color: ShelfPalette.line,
                              ),
                            ),
                            const SizedBox(height: 18),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Padding(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    child: Text(
                                      'AGENT 接入',
                                      style: TextStyle(
                                        color: ShelfPalette.faint,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 1.8,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  _AgentSidebarTile(
                                    controller: agentController!,
                                    onTap: onOpenAgent,
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: 18),
                        ],
                      ),
                    ],
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            FilledButton.icon(
                              onPressed: busy ? null : onAddDemo,
                              icon: busy
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: ShelfPalette.onAccent,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.auto_stories_rounded,
                                      size: 18,
                                    ),
                              label: Text(busy ? '正在添加…' : '加入演示书籍'),
                            ),
                            const SizedBox(height: 10),
                            OutlinedButton.icon(
                              onPressed: onAddSource,
                              icon: const Icon(
                                Icons.add_link_rounded,
                                size: 18,
                              ),
                              label: const Text('添加书源'),
                            ),
                            if (onCheckAppUpdate != null) ...[
                              const SizedBox(height: 14),
                              const Divider(
                                height: 1,
                                thickness: 1,
                                color: ShelfPalette.line,
                              ),
                              const SizedBox(height: 12),
                              AppUpdateEntryButton(
                                desktop: true,
                                onPressed: onCheckAppUpdate!,
                              ),
                              const SizedBox(height: 8),
                              const Text(
                                '仅更新阅读 App 本身，与 AI 助手（dsh）分开。',
                                style: TextStyle(
                                  color: ShelfPalette.faint,
                                  fontSize: 10.5,
                                  height: 1.5,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const Padding(
                        padding: EdgeInsets.fromLTRB(24, 0, 24, 20),
                        child: Text(
                          '所有数据仅保存在本机，离线可读\nlegado-cross · Wave 4A',
                          style: TextStyle(
                            color: ShelfPalette.faint,
                            fontSize: 10.5,
                            height: 1.7,
                          ),
                        ),
                      ),
                    ],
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
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          color: Colors.transparent,
          child: Ink(
            decoration: BoxDecoration(
              color: selected ? ShelfPalette.surface : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected ? ShelfPalette.line : Colors.transparent,
              ),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: onTap,
              child: SizedBox(
                height: 44,
                child: Row(
                  children: [
                    const SizedBox(width: 9),
                    AnimatedContainer(
                      duration: ReaderMotion.fast,
                      width: 3,
                      height: 20,
                      decoration: BoxDecoration(
                        color: selected
                            ? ShelfPalette.accent
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Icon(
                      icon,
                      size: 18,
                      color: selected
                          ? ShelfPalette.accent
                          : ShelfPalette.muted,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: selected
                              ? ShelfPalette.text
                              : ShelfPalette.muted,
                          fontSize: 14,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                    Text(
                      '$count',
                      style: TextStyle(
                        color: selected
                            ? ShelfPalette.accent
                            : ShelfPalette.faint,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 14),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 15, color: ShelfPalette.faint),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            style: const TextStyle(color: ShelfPalette.muted, fontSize: 12.5),
          ),
        ),
        Text(
          value,
          style: const TextStyle(
            color: ShelfPalette.text,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

/// 空书架引导：主操作 + 三条卖点。
class ShelfEmptyState extends StatelessWidget {
  const ShelfEmptyState({
    super.key,
    required this.onAddDemo,
    required this.onAddSource,
    this.busy = false,
  });

  final VoidCallback onAddDemo;
  final VoidCallback onAddSource;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 660),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 26),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(17),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: ShelfPalette.accent.withValues(alpha: 0.24),
                    width: 1.2,
                  ),
                ),
                child: const ShelfLogo(size: 56),
              ),
              const SizedBox(height: 22),
              const Text(
                '你的书架还是空的',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: ShelfPalette.text,
                  fontFamilyFallback: kReaderSerifFallback,
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  height: 1.25,
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                '先放一本内置的演示书籍，离线也能读起来；\n也可以粘贴 Legado 书源，联网搜索你想看的书。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: ShelfPalette.muted,
                  fontSize: 14,
                  height: 1.7,
                ),
              ),
              const SizedBox(height: 24),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                runSpacing: 12,
                children: [
                  FilledButton.icon(
                    onPressed: busy ? null : onAddDemo,
                    icon: busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: ShelfPalette.onAccent,
                            ),
                          )
                        : const Icon(Icons.auto_stories_rounded, size: 19),
                    label: Text(busy ? '正在添加…' : '加入演示书籍'),
                  ),
                  OutlinedButton.icon(
                    onPressed: onAddSource,
                    icon: const Icon(Icons.add_link_rounded, size: 19),
                    label: const Text('添加书源'),
                  ),
                ],
              ),
              const SizedBox(height: 34),
              const Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                runSpacing: 12,
                children: [
                  _FeaturePill(
                    icon: Icons.cloud_off_rounded,
                    title: '离线可读',
                    detail: '内置样书与章节缓存，断网也能翻页',
                  ),
                  _FeaturePill(
                    icon: Icons.link_rounded,
                    title: '书源兼容',
                    detail: '导入 Legado 书源 JSON 或链接即可搜书',
                  ),
                  _FeaturePill(
                    icon: Icons.style_rounded,
                    title: '沉浸排版',
                    detail: '四套主题，翻页与滚动随心切换',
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

class _FeaturePill extends StatelessWidget {
  const _FeaturePill({
    required this.icon,
    required this.title,
    required this.detail,
  });

  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 14, 10),
      decoration: BoxDecoration(
        color: ShelfPalette.surface.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ShelfPalette.line),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 216),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 19, color: ShelfPalette.accent),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      color: ShelfPalette.text,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    style: const TextStyle(
                      color: ShelfPalette.muted,
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                ],
              ),
            ),
          ],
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
                  '墨读',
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
class AppUpdateEntryButton extends StatelessWidget {
  const AppUpdateEntryButton({
    super.key,
    required this.onPressed,
    this.iconOnly = false,
    this.desktop = false,
  });

  static const String label = '检查应用更新';
  static const String tooltip = '检查阅读 App 本身是否有新版本（与 AI 助手 dsh 的更新无关）';

  final VoidCallback onPressed;
  final bool iconOnly;

  /// 桌面侧栏底部使用：更宽松的按钮与 celadon 强调色。
  final bool desktop;

  @override
  Widget build(BuildContext context) {
    if (iconOnly) {
      return Tooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          label: label,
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
                child: const Icon(
                  Icons.system_update_rounded,
                  size: 20,
                  color: ShelfPalette.accent,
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
    return Tooltip(
      message: tooltip,
      child: OutlinedButton.icon(
        key: ValueKey<String>(
          desktop ? 'app-update-entry-desktop' : 'app-update-entry',
        ),
        onPressed: onPressed,
        style: style,
        icon: const Icon(Icons.system_update_alt_rounded, size: 18),
        label: const Text(label),
      ),
    );
  }
}

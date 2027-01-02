/// 多角色朗读面板（底部弹层 / 桌面右侧栏共用）：播放控制、语速与自动下一章、
/// 角色与音色管理、当前句改派。
///
/// 只做展示与事件转发：状态全部来自 [controller]（[ListenableBuilder] 监听），
/// 设置变更通过 [onSettingsChanged] 交给页面持久化；idle 状态点「播放」由页面
/// 的 [onStartFromCurrent] 按当前章与阅读位置启动。正文高亮与自动翻页由阅读页
/// 监听控制器的当前句变化完成，本面板不直接操作正文。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/reader_settings.dart';
import '../speech/cast_models.dart';
import '../speech/speech_controller.dart';
import '../speech/tts_settings.dart';
import '../speech/voice_catalog.dart';
import 'reader_theme.dart';

/// 朗读语速滑块步进（与设置页一致：0.5–2.0，步进 0.05）。
const double _kSpeechRateStep = 0.05;

/// 角色名 / 单个别名允许的最大字数（按 Unicode 字符计）。
const int _kCharacterFieldMaxLength = 12;

/// 单个角色最多可配置的别名数量。
const int _kMaxCharacterAliases = 3;

/// 角色可选的声线类型（旁白只用于旁白行，不作为角色类型）。
const List<VoiceKind> _kCharacterKinds = <VoiceKind>[
  VoiceKind.maleAdult,
  VoiceKind.femaleAdult,
  VoiceKind.child,
  VoiceKind.elder,
];

/// 多角色朗读面板。
class SpeechPanel extends StatelessWidget {
  const SpeechPanel({
    super.key,
    required this.controller,
    required this.settings,
    required this.onSettingsChanged,
    required this.onStartFromCurrent,
    this.onInterruptSpeech,
    this.onClose,
    this.palette,
    this.serviceSettings,
    this.onOpenVoiceServices,
  });

  /// 朗读控制器（面板通过 [ListenableBuilder] 订阅其状态与角色名册）。
  final SpeechController controller;

  /// 页面当前设置：改语速 / 自动下一章时用 [settings.copyWith] 生成新设置。
  final ReaderSettings settings;

  /// 设置变更回调（由页面应用并持久化）。
  final ValueChanged<ReaderSettings> onSettingsChanged;

  /// 从当前阅读位置开始朗读（idle / 已停止状态点主按钮时调用，由页面提供）。
  final VoidCallback onStartFromCurrent;

  /// 用户主动打断朗读（停止 / 上一句 / 下一句 / 试听）前的回调；阅读页用它
  /// 使进行中的自动下一章请求失效，避免打断后仍自动续播。为 null 时不通知。
  final VoidCallback? onInterruptSpeech;

  /// 关闭面板（底部弹层或桌面侧栏收起）；为 null 时不显示关闭按钮。
  final VoidCallback? onClose;

  /// 调色板；省略时按 [settings] 的主题取。
  final ReaderThemePalette? palette;

  /// 当前 TTS 服务设置（用于展示当前服务名与提供 Edge 在线音色列表）；
  /// 省略时按默认 Edge 设置展示。
  final TtsServiceSettings? serviceSettings;

  /// 打开「语音服务」设置面板；为 null 时入口行不可点。
  final VoidCallback? onOpenVoiceServices;

  @override
  Widget build(BuildContext context) {
    final colors = palette ?? settings.palette;
    return Material(
      color: colors.surface,
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          return SingleChildScrollView(
            key: const ValueKey<String>('speech-panel'),
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 26),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _header(colors),
                const SizedBox(height: 6),
                _serviceRow(colors),
                const SizedBox(height: 8),
                _engineStatus(colors),
                const SizedBox(height: 12),
                _playbackControls(context, colors),
                const SizedBox(height: 14),
                _rateSlider(colors),
                const SizedBox(height: 6),
                _autoNextSwitch(colors),
                const SizedBox(height: 18),
                _castHeader(context, colors),
                _narratorRow(colors),
                ..._characterRows(context, colors),
                const SizedBox(height: 18),
                _sectionLabel('当前句', colors),
                _currentSentenceCard(colors),
              ],
            ),
          );
        },
      ),
    );
  }

  // -------------------------------------------------------------------------
  // 标题与引擎状态
  // -------------------------------------------------------------------------

  Widget _header(ReaderThemePalette palette) {
    return Row(
      children: <Widget>[
        Container(
          width: 4,
          height: 18,
          decoration: BoxDecoration(
            color: palette.accent,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '多角色朗读',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: palette.text,
            fontFamilyFallback: kShelfSansFallback,
            letterSpacing: 0.4,
          ),
        ),
        const Spacer(),
        if (onClose != null)
          IconButton(
            key: const ValueKey<String>('speech-close-button'),
            tooltip: '关闭朗读面板',
            onPressed: onClose,
            icon: Icon(
              Icons.close_rounded,
              size: 20,
              color: palette.secondaryText,
            ),
            style: IconButton.styleFrom(
              backgroundColor: palette.background,
              minimumSize: const Size.square(kModuMinTapTarget),
              padding: EdgeInsets.zero,
            ),
          ),
      ],
    );
  }

  /// 引擎状态行：静音跟读（无可用中文语音）或系统语音，附控制器的状态说明。
  Widget _engineStatus(ReaderThemePalette palette) {
    final kind = controller.engineKind.name;
    final silent = kind == 'silentFollow';
    final label = switch (kind) {
      'online' => '在线语音',
      'offline' => '离线语音',
      'systemVoice' => '系统语音',
      _ => silent ? '静音跟读 · 本机无可用中文语音' : '系统语音',
    };
    final message = controller.statusMessage;
    final hintStyle = TextStyle(
      fontSize: 12.5,
      height: 1.45,
      color: palette.secondaryText,
      fontFamilyFallback: kShelfSansFallback,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: silent
                    ? palette.accent
                    : palette.accent.withValues(alpha: 0.55),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                label,
                key: const ValueKey<String>('speech-engine-label'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: hintStyle.copyWith(
                  fontWeight: FontWeight.w600,
                  color: silent ? palette.accent : palette.text,
                ),
              ),
            ),
          ],
        ),
        if (message != null && message.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 14),
            child: Text(
              message,
              key: const ValueKey<String>('speech-status-message'),
              style: hintStyle,
            ),
          ),
      ],
    );
  }

  /// 顶部「语音服务」入口行：展示当前服务名，点击打开服务设置面板。
  Widget _serviceRow(ReaderThemePalette palette) {
    final provider =
        (serviceSettings ?? const TtsServiceSettings()).provider;
    final label = switch (provider) {
      TtsProvider.edge => 'Edge 在线',
      TtsProvider.openaiCompatible => 'OpenAI 兼容',
      TtsProvider.offline => '离线语音包',
      TtsProvider.system => '系统 TTS',
    };
    final hintStyle = TextStyle(
      fontSize: 12.5,
      color: palette.secondaryText,
      fontFamilyFallback: kShelfSansFallback,
    );
    return Material(
      color: palette.background,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        key: const ValueKey<String>('speech-service-entry'),
        borderRadius: BorderRadius.circular(10),
        onTap: onOpenVoiceServices,
        child: Container(
          constraints: const BoxConstraints(minHeight: kModuMinTapTarget),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: palette.divider),
          ),
          child: Row(
            children: <Widget>[
              Icon(Icons.tune_rounded, size: 18, color: palette.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '语音服务',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: palette.text,
                        fontFamilyFallback: kShelfSansFallback,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      label,
                      key: const ValueKey<String>('speech-service-name'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: hintStyle,
                    ),
                  ],
                ),
              ),
              if (onOpenVoiceServices != null) ...<Widget>[
                Text('设置', style: hintStyle),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: palette.secondaryText,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // 播放控制
  // -------------------------------------------------------------------------

  Widget _playbackControls(BuildContext context, ReaderThemePalette palette) {
    final state = controller.state;
    final total = controller.segments.length;
    final hasContent = total > 0;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    final Widget primary;
    switch (state) {
      case SpeechPlaybackState.playing:
        primary = IconButton(
          key: const ValueKey<String>('speech-pause-button'),
          tooltip: '暂停',
          onPressed: () => unawaited(controller.pause()),
          icon: const Icon(Icons.pause_rounded, size: 26),
          style: _primaryIconStyle(palette),
        );
      case SpeechPlaybackState.paused:
        primary = IconButton(
          key: const ValueKey<String>('speech-resume-button'),
          tooltip: '继续',
          onPressed: () => unawaited(controller.resume()),
          icon: const Icon(Icons.play_arrow_rounded, size: 26),
          style: _primaryIconStyle(palette),
        );
      case SpeechPlaybackState.buffering:
        primary = IconButton(
          key: const ValueKey<String>('speech-buffering-button'),
          tooltip: '加载中…',
          onPressed: null,
          icon: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: palette.onAccent,
              value: reduceMotion ? 0.72 : null,
            ),
          ),
          style: _primaryIconStyle(palette),
        );
      case SpeechPlaybackState.idle:
        primary = IconButton(
          key: const ValueKey<String>('speech-play-button'),
          tooltip: '播放',
          onPressed: onStartFromCurrent,
          icon: const Icon(Icons.play_arrow_rounded, size: 26),
          style: _primaryIconStyle(palette),
        );
    }

    final String progressText;
    if (state == SpeechPlaybackState.buffering) {
      progressText = '加载中…';
    } else if (!hasContent) {
      progressText = '未开始';
    } else {
      progressText = '${controller.currentIndex + 1}/$total';
    }

    return Row(
      children: <Widget>[
        _PanelIconButton(
          key: const ValueKey<String>('speech-prev-button'),
          icon: Icons.skip_previous_rounded,
          tooltip: '上一句',
          palette: palette,
          onPressed: hasContent && controller.currentIndex > 0
              ? () {
                  onInterruptSpeech?.call();
                  unawaited(controller.previousSentence());
                }
              : null,
        ),
        const SizedBox(width: 6),
        primary,
        const SizedBox(width: 6),
        _PanelIconButton(
          key: const ValueKey<String>('speech-next-button'),
          icon: Icons.skip_next_rounded,
          tooltip: '下一句',
          palette: palette,
          onPressed: hasContent && controller.currentIndex < total - 1
              ? () {
                  onInterruptSpeech?.call();
                  unawaited(controller.nextSentence());
                }
              : null,
        ),
        const SizedBox(width: 6),
        _PanelIconButton(
          key: const ValueKey<String>('speech-stop-button'),
          icon: Icons.stop_rounded,
          tooltip: '停止',
          palette: palette,
          onPressed: state == SpeechPlaybackState.idle
              ? null
              : () {
                  onInterruptSpeech?.call();
                  unawaited(controller.stop());
                },
        ),
        const Spacer(),
        Text(
          progressText,
          key: const ValueKey<String>('speech-progress-label'),
          maxLines: 1,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: palette.text,
            fontFamilyFallback: kShelfSansFallback,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // 语速与自动下一章
  // -------------------------------------------------------------------------

  Widget _rateSlider(ReaderThemePalette palette) {
    final min = ReaderSettings.minSpeechRate;
    final max = ReaderSettings.maxSpeechRate;
    final rate = controller.rate.clamp(min, max).toDouble();
    final labelStyle = TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w600,
      color: palette.text,
      fontFamilyFallback: kShelfSansFallback,
    );
    final valueStyle = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: palette.secondaryText,
      fontFamilyFallback: kShelfSansFallback,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    final valueText = '${rate.toStringAsFixed(2)}×';
    return Row(
      children: <Widget>[
        SizedBox(width: 56, child: Text('语速', style: labelStyle)),
        Expanded(
          child: SliderTheme(
            data: SliderThemeData(
              trackHeight: 3,
              activeTrackColor: palette.accent,
              inactiveTrackColor: palette.divider,
              thumbColor: palette.accent,
              overlayColor: palette.accent.withValues(alpha: 0.12),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 15),
              trackShape: const RoundedRectSliderTrackShape(),
            ),
            child: SizedBox(
              height: kModuMinTapTarget,
              child: Slider(
                key: const ValueKey<String>('speech-rate-slider'),
                value: rate,
                min: min,
                max: max,
                divisions: ((max - min) / _kSpeechRateStep).round(),
                label: valueText,
                semanticFormatterCallback: (value) =>
                    '朗读语速 ${_snapSpeechRate(value).toStringAsFixed(2)} 倍',
                onChanged: (value) =>
                    controller.setRate(_snapSpeechRate(value)),
                onChangeEnd: (value) {
                  // 拖动过程只实时改控制器；松手时才写回页面设置，避免频繁写盘。
                  final next = _snapSpeechRate(value);
                  controller.setRate(next);
                  if (settings.speechRate != next) {
                    onSettingsChanged(settings.copyWith(speechRate: next));
                  }
                },
              ),
            ),
          ),
        ),
        SizedBox(
          width: 52,
          child: Text(
            valueText,
            key: const ValueKey<String>('speech-rate-value'),
            textAlign: TextAlign.end,
            maxLines: 1,
            style: valueStyle,
          ),
        ),
      ],
    );
  }

  Widget _autoNextSwitch(ReaderThemePalette palette) {
    final value = controller.autoNextChapter;
    return Row(
      children: <Widget>[
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '自动下一章',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                  fontFamilyFallback: kShelfSansFallback,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                value ? '读完本章后自动接着朗读下一章' : '读完本章后停在末句，等待手动操作',
                key: const ValueKey<String>('speech-auto-next-hint'),
                style: TextStyle(
                  fontSize: 12,
                  color: palette.secondaryText,
                  fontFamilyFallback: kShelfSansFallback,
                ),
              ),
            ],
          ),
        ),
        SwitchTheme(
          data: SwitchThemeData(
            thumbColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? palette.accent
                  : palette.secondaryText,
            ),
            trackColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? palette.accent.withValues(alpha: 0.38)
                  : palette.divider,
            ),
            trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
          ),
          child: Switch(
            key: const ValueKey<String>('speech-auto-next-switch'),
            value: value,
            onChanged: (next) {
              controller.setAutoNextChapter(next);
              if (settings.speechAutoNextChapter != next) {
                onSettingsChanged(
                  settings.copyWith(speechAutoNextChapter: next),
                );
              }
            },
          ),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // 角色与音色
  // -------------------------------------------------------------------------

  Widget _castHeader(BuildContext context, ReaderThemePalette palette) {
    return Row(
      children: <Widget>[
        Expanded(child: _sectionLabel('角色与音色', palette)),
        TextButton(
          key: const ValueKey<String>('speech-add-character'),
          onPressed: () => unawaited(_openCharacterDialog(context)),
          style: TextButton.styleFrom(
            foregroundColor: palette.accent,
            minimumSize: const Size(44, kModuMinTapTarget),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              fontFamilyFallback: kShelfSansFallback,
            ),
          ),
          child: const Text('＋ 添加角色'),
        ),
      ],
    );
  }

  Widget _narratorRow(ReaderThemePalette palette) {
    final nameStyle = TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w700,
      color: palette.text,
      fontFamilyFallback: kReaderSerifFallback,
    );
    return Container(
      key: const ValueKey<String>('speech-narrator-row'),
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.divider),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text('旁白', style: nameStyle),
                    _badge('旁白', palette),
                    _badge('固定音色', palette, muted: true),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '旁白使用固定音色，不可修改',
                  style: TextStyle(
                    fontSize: 12,
                    color: palette.secondaryText,
                    fontFamilyFallback: kShelfSansFallback,
                  ),
                ),
              ],
            ),
          ),
          _PanelIconButton(
            key: const ValueKey<String>('speech-preview-narrator'),
            icon: Icons.volume_up_rounded,
            tooltip: '试听旁白',
            palette: palette,
            onPressed: () {
              onInterruptSpeech?.call();
              unawaited(controller.previewVoice(null));
            },
          ),
        ],
      ),
    );
  }

  List<Widget> _characterRows(
    BuildContext context,
    ReaderThemePalette palette,
  ) {
    final characters = controller.cast.characters;
    if (characters.isEmpty) {
      return <Widget>[
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(
            '还没有识别到角色。点「＋ 添加角色」手动补充，再用「改派这句」指定说话人。',
            key: const ValueKey<String>('speech-cast-empty'),
            style: TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: palette.secondaryText,
              fontFamilyFallback: kShelfSansFallback,
            ),
          ),
        ),
      ];
    }
    return <Widget>[
      for (final character in characters)
        _characterRow(context, palette, character),
    ];
  }

  Widget _characterRow(
    BuildContext context,
    ReaderThemePalette palette,
    CharacterProfile character,
  ) {
    final nameStyle = TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w700,
      color: palette.text,
      fontFamilyFallback: kReaderSerifFallback,
    );
    final hintStyle = TextStyle(
      fontSize: 12,
      color: palette.secondaryText,
      fontFamilyFallback: kShelfSansFallback,
    );
    return Container(
      key: ValueKey<String>('speech-character-${character.id}'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      character.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: nameStyle,
                    ),
                    _badge(_kindLabel(character.kind), palette),
                    _badge(
                      _genderLabel(character.gender),
                      palette,
                      muted: true,
                    ),
                  ],
                ),
              ),
              _PanelIconButton(
                key: ValueKey<String>('speech-preview-${character.id}'),
                icon: Icons.volume_up_rounded,
                tooltip: '试听${character.name}',
                palette: palette,
                onPressed: () {
                  onInterruptSpeech?.call();
                  unawaited(controller.previewVoice(character.id));
                },
              ),
              const SizedBox(width: 4),
              _PanelIconButton(
                key: ValueKey<String>('speech-edit-${character.id}'),
                icon: Icons.edit_rounded,
                tooltip: '编辑${character.name}',
                palette: palette,
                onPressed: () => unawaited(
                  _openCharacterDialog(context, character: character),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: <Widget>[
              Text('音色', style: hintStyle),
              const SizedBox(width: 8),
              _voiceSelector(palette, character),
            ],
          ),
        ],
      ),
    );
  }

  /// 角色音色选单：5 个默认音色 +「按类型默认」（清空手动音色）。
  Widget _voiceSelector(
    ReaderThemePalette palette,
    CharacterProfile character,
  ) {
    final voiceId = character.voiceId?.trim() ?? '';
    final provider = serviceSettings?.provider ?? TtsProvider.edge;
    final edgeVoice = voiceId.isEmpty ? null : edgeVoiceById(voiceId);
    final label = voiceId.isEmpty
        ? '按类型默认'
        : (edgeVoice?.label ?? voiceById(voiceId).label);
    final itemStyle = TextStyle(
      fontSize: 13,
      color: palette.text,
      fontFamilyFallback: kShelfSansFallback,
    );
    return PopupMenuButton<String>(
      key: ValueKey<String>('speech-voice-${character.id}'),
      tooltip: '选择${character.name}的音色',
      color: palette.surface,
      onSelected: (value) {
        final cast = controller.cast;
        final next = value.isEmpty
            ? cast.updateCharacter(character.id, clearVoiceId: true)
            : cast.updateCharacter(character.id, voiceId: value);
        unawaited(controller.updateCast(next));
      },
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          value: '',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text('按类型默认', style: itemStyle),
              if (voiceId.isEmpty) _selectedVoiceMark(palette),
            ],
          ),
        ),
        const PopupMenuDivider(),
        for (final voice in kDefaultVoices)
          PopupMenuItem<String>(
            value: voice.id,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(voice.label, style: itemStyle),
                if (voiceId == voice.id) _selectedVoiceMark(palette),
              ],
            ),
          ),
        if (provider == TtsProvider.edge) ...<PopupMenuEntry<String>>[
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            enabled: false,
            height: 30,
            child: Text(
              'Edge 在线音色',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: palette.secondaryText,
                fontFamilyFallback: kShelfSansFallback,
              ),
            ),
          ),
          for (final voice in kEdgeChineseVoices)
            PopupMenuItem<String>(
              value: voice.id,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    '${voice.label} · ${voice.gender == 'Male' ? '男' : '女'}',
                    style: itemStyle,
                  ),
                  if (voiceId == voice.id) _selectedVoiceMark(palette),
                ],
              ),
            ),
        ],
      ],
      child: Container(
        constraints: const BoxConstraints(minHeight: kModuMinTapTarget),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: palette.divider),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: palette.text,
                fontFamilyFallback: kShelfSansFallback,
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.arrow_drop_down_rounded,
              size: 18,
              color: palette.secondaryText,
            ),
          ],
        ),
      ),
    );
  }

  Widget _selectedVoiceMark(ReaderThemePalette palette) {
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Icon(Icons.check_rounded, size: 16, color: palette.accent),
    );
  }

  /// 添加 / 编辑角色对话框：保存时写回控制器并持久化。
  Future<void> _openCharacterDialog(
    BuildContext context, {
    CharacterProfile? character,
  }) async {
    final result = await showDialog<_CharacterFormResult>(
      context: context,
      barrierColor: ModuPalette.dialogScrim,
      animationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      builder: (dialogContext) => _CharacterDialog(
        cast: controller.cast,
        palette: palette ?? settings.palette,
        character: character,
      ),
    );
    if (result == null) return;
    final cast = controller.cast;
    if (character == null) {
      await controller.updateCast(
        cast.upsertCharacter(
          CharacterProfile(
            id: castIdForName(result.name),
            name: result.name,
            aliases: result.aliases,
            gender: result.gender,
            kind: result.kind,
          ),
        ),
      );
      return;
    }
    await controller.updateCast(
      cast.updateCharacter(
        character.id,
        name: result.name,
        aliases: result.aliases,
        gender: result.gender,
        kind: result.kind,
      ),
    );
  }

  // -------------------------------------------------------------------------
  // 当前句卡片
  // -------------------------------------------------------------------------

  Widget _currentSentenceCard(ReaderThemePalette palette) {
    final segment = controller.currentSegment;
    final segments = controller.segments;
    // 已分段但整章没有对白：仍展示当前句，但禁用改派并给出说明。
    final noDialogue =
        segments.isNotEmpty && !segments.any((item) => item.isDialogue);
    final decoration = BoxDecoration(
      color: palette.background,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: palette.divider),
    );
    if (segment == null || !controller.hasContent) {
      return Container(
        key: const ValueKey<String>('speech-current-card'),
        padding: const EdgeInsets.all(12),
        decoration: decoration,
        child: Text(
          '尚未开始朗读。点「播放」从当前阅读位置开始。',
          key: const ValueKey<String>('speech-current-empty'),
          style: TextStyle(
            fontSize: 12.5,
            height: 1.5,
            color: palette.secondaryText,
            fontFamilyFallback: kShelfSansFallback,
          ),
        ),
      );
    }
    final cast = controller.cast;
    final rawSpeaker = segment.speakerId?.trim() ?? '';
    final speakerId = rawSpeaker.isEmpty ? null : rawSpeaker;
    final speakerLabel = cast.speakerLabel(speakerId);
    final options = <String, String>{'': '旁白'};
    for (final character in cast.characters) {
      options[character.id] = character.name;
    }
    // 已不在名册里的归属（如角色被移除）：保留为可选项，避免下拉值不匹配。
    if (speakerId != null && !options.containsKey(speakerId)) {
      options[speakerId] = speakerLabel;
    }
    final selected = speakerId ?? '';
    return Container(
      key: const ValueKey<String>('speech-current-card'),
      padding: const EdgeInsets.all(12),
      decoration: decoration,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  speakerLabel,
                  key: const ValueKey<String>('speech-current-speaker'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: palette.accent,
                    fontFamilyFallback: kShelfSansFallback,
                  ),
                ),
              ),
              Text(
                '改派这句',
                style: TextStyle(
                  fontSize: 12,
                  color: palette.secondaryText,
                  fontFamilyFallback: kShelfSansFallback,
                ),
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 132,
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    key: const ValueKey<String>('speech-assign-dropdown'),
                    value: selected,
                    isExpanded: true,
                    isDense: true,
                    dropdownColor: palette.surface,
                    style: TextStyle(
                      fontSize: 13,
                      color: palette.text,
                      fontFamilyFallback: kShelfSansFallback,
                    ),
                    items: <DropdownMenuItem<String>>[
                      for (final entry in options.entries)
                        DropdownMenuItem<String>(
                          value: entry.key,
                          child: Text(
                            entry.value,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: noDialogue
                        ? null
                        : (value) {
                            final nextId = (value == null || value.isEmpty)
                                ? null
                                : value;
                            unawaited(
                              controller.overrideSpeaker(
                                controller.currentIndex,
                                nextId,
                              ),
                            );
                          },
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (noDialogue) ...<Widget>[
            Text(
              '本章没有检测到对白，无法改派说话人。',
              key: const ValueKey<String>('speech-current-no-dialogue'),
              style: TextStyle(
                fontSize: 12.5,
                height: 1.5,
                color: palette.secondaryText,
                fontFamilyFallback: kShelfSansFallback,
              ),
            ),
            const SizedBox(height: 6),
          ],
          Text(
            segment.text,
            key: const ValueKey<String>('speech-current-text'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.5,
              height: 1.5,
              color: palette.text,
              fontFamilyFallback: kReaderSerifFallback,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 面板内部组件
// ---------------------------------------------------------------------------

Widget _sectionLabel(String text, ReaderThemePalette palette) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.4,
        color: palette.secondaryText,
        fontFamilyFallback: kShelfSansFallback,
      ),
    ),
  );
}

Widget _badge(String text, ReaderThemePalette palette, {bool muted = false}) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: muted
          ? palette.divider.withValues(alpha: 0.45)
          : palette.accent.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        color: muted ? palette.secondaryText : palette.accent,
        fontFamilyFallback: kShelfSansFallback,
      ),
    ),
  );
}

String _kindLabel(VoiceKind kind) => switch (kind) {
  VoiceKind.narrator => '旁白',
  VoiceKind.maleAdult => '男声',
  VoiceKind.femaleAdult => '女声',
  VoiceKind.child => '童声',
  VoiceKind.elder => '年长',
};

String _genderLabel(CastGender gender) => switch (gender) {
  CastGender.male => '男',
  CastGender.female => '女',
  CastGender.unknown => '未知',
};

/// 把语速规范化到 0.05 步进并夹在 0.5–2.0。
double _snapSpeechRate(double value) {
  if (value.isNaN) return ReaderSettings.defaultSpeechRate;
  final clamped = value
      .clamp(ReaderSettings.minSpeechRate, ReaderSettings.maxSpeechRate)
      .toDouble();
  return (clamped / _kSpeechRateStep).round() * _kSpeechRateStep;
}

ButtonStyle _primaryIconStyle(ReaderThemePalette palette) {
  return IconButton.styleFrom(
    backgroundColor: palette.accent,
    disabledBackgroundColor: palette.accent.withValues(alpha: 0.45),
    foregroundColor: palette.onAccent,
    disabledForegroundColor: palette.onAccent,
    minimumSize: const Size.square(52),
    padding: EdgeInsets.zero,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    shape: const CircleBorder(),
  ).copyWith(
    side: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.focused)) {
        return BorderSide(color: palette.onAccent, width: kModuFocusWidth);
      }
      return BorderSide.none;
    }),
  );
}

/// 面板内的次要图标按钮（上一句 / 下一句 / 停止 / 试听 / 编辑）：44×44 触控热区。
class _PanelIconButton extends StatelessWidget {
  const _PanelIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.palette,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final ReaderThemePalette palette;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 20),
      style: IconButton.styleFrom(
        foregroundColor: palette.text,
        disabledForegroundColor: palette.text.withValues(alpha: 0.36),
        backgroundColor: palette.background,
        disabledBackgroundColor: palette.background.withValues(alpha: 0.5),
        side: BorderSide(color: palette.divider),
        minimumSize: const Size.square(kModuMinTapTarget),
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}

/// 角色编辑对话框的返回值（已通过校验的字段）。
class _CharacterFormResult {
  const _CharacterFormResult({
    required this.name,
    required this.aliases,
    required this.gender,
    required this.kind,
  });

  final String name;
  final List<String> aliases;
  final CastGender gender;
  final VoiceKind kind;
}

/// 添加 / 编辑角色对话框：空名与重名就地提示且不关闭、不丢输入。
class _CharacterDialog extends StatefulWidget {
  const _CharacterDialog({
    required this.cast,
    required this.palette,
    this.character,
  });

  final CastDocument cast;
  final ReaderThemePalette palette;

  /// 省略时为添加模式；提供时为编辑该角色。
  final CharacterProfile? character;

  @override
  State<_CharacterDialog> createState() => _CharacterDialogState();
}

class _CharacterDialogState extends State<_CharacterDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _aliasController;
  late CastGender _gender;
  late VoiceKind _kind;
  String? _error;

  @override
  void initState() {
    super.initState();
    final character = widget.character;
    _nameController = TextEditingController(text: character?.name ?? '');
    _aliasController = TextEditingController(
      text: character?.aliases.join('、') ?? '',
    );
    _gender = character?.gender ?? CastGender.unknown;
    final kind = character?.kind ?? VoiceKind.maleAdult;
    _kind = kind == VoiceKind.narrator ? VoiceKind.maleAdult : kind;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _aliasController.dispose();
    super.dispose();
  }

  void _save() {
    final name = normalizeCastName(_nameController.text);
    if (name.isEmpty) {
      setState(() => _error = '角色名不能为空');
      return;
    }
    if (name.runes.length > _kCharacterFieldMaxLength) {
      setState(() => _error = '角色名最多 $_kCharacterFieldMaxLength 个字');
      return;
    }
    final editingId = widget.character?.id;
    final newId = castIdForName(name);
    for (final other in widget.cast.characters) {
      if (editingId != null && other.id == editingId) continue;
      if (normalizeCastName(other.name) == name || other.id == newId) {
        setState(() => _error = '已有同名角色，请换一个名字');
        return;
      }
      if (other.aliases.any((alias) => normalizeCastName(alias) == name)) {
        setState(() => _error = '该名字已被其他角色用作别名，请换一个名字');
        return;
      }
    }
    final aliases = <String>[];
    for (final raw in _aliasController.text.split(RegExp(r'[,，、;；\s]+'))) {
      final alias = normalizeCastName(raw);
      if (alias.isEmpty) continue;
      if (alias == name) {
        setState(() => _error = '别名不能与角色名相同');
        return;
      }
      if (alias.runes.length > _kCharacterFieldMaxLength) {
        setState(() => _error = '别名「$alias」最多 $_kCharacterFieldMaxLength 个字');
        return;
      }
      if (aliases.contains(alias)) continue;
      aliases.add(alias);
    }
    if (aliases.length > _kMaxCharacterAliases) {
      setState(() => _error = '别名最多 $_kMaxCharacterAliases 个');
      return;
    }
    Navigator.of(context).pop(
      _CharacterFormResult(
        name: name,
        aliases: List<String>.unmodifiable(aliases),
        gender: _gender,
        kind: _kind,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final editing = widget.character != null;
    final inputStyle = TextStyle(
      fontSize: 15,
      color: palette.text,
      fontFamilyFallback: kShelfSansFallback,
    );
    return AlertDialog(
      backgroundColor: palette.surface,
      title: Text(
        editing ? '编辑角色' : '添加角色',
        style: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w700,
          color: palette.text,
          fontFamilyFallback: kReaderSerifFallback,
          letterSpacing: 0.4,
        ),
      ),
      content: SizedBox(
        width: 300,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              TextField(
                key: const ValueKey<String>('speech-character-name'),
                controller: _nameController,
                autofocus: true,
                style: inputStyle,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: '角色名',
                  hintText: '如：张三',
                ),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey<String>('speech-character-aliases'),
                controller: _aliasController,
                style: inputStyle,
                decoration: const InputDecoration(
                  labelText: '别名（逗号分隔，可留空）',
                  hintText: '如：小三、三哥',
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    child: _formDropdown<CastGender>(
                      fieldKey: const ValueKey<String>(
                        'speech-character-gender',
                      ),
                      label: '性别',
                      value: _gender,
                      values: CastGender.values,
                      labelOf: _genderLabel,
                      palette: palette,
                      onChanged: (value) => setState(() => _gender = value),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _formDropdown<VoiceKind>(
                      fieldKey: const ValueKey<String>('speech-character-kind'),
                      label: '类型',
                      value: _kind,
                      values: _kCharacterKinds,
                      labelOf: _kindLabel,
                      palette: palette,
                      onChanged: (value) => setState(() => _kind = value),
                    ),
                  ),
                ],
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    _error!,
                    key: const ValueKey<String>('speech-character-error'),
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(context).colorScheme.error,
                      fontFamilyFallback: kShelfSansFallback,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          key: const ValueKey<String>('speech-character-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(
            foregroundColor: palette.secondaryText,
            minimumSize: const Size(44, kModuMinTapTarget),
          ),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey<String>('speech-character-save'),
          onPressed: _save,
          style: FilledButton.styleFrom(
            backgroundColor: palette.accent,
            foregroundColor: palette.onAccent,
            minimumSize: const Size(44, kModuMinTapTarget),
          ),
          child: const Text('保存'),
        ),
      ],
    );
  }
}

Widget _formDropdown<T>({
  required Key fieldKey,
  required String label,
  required T value,
  required List<T> values,
  required String Function(T) labelOf,
  required ReaderThemePalette palette,
  required ValueChanged<T> onChanged,
}) {
  return InputDecorator(
    decoration: InputDecoration(
      labelText: label,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    ),
    child: DropdownButtonHideUnderline(
      child: DropdownButton<T>(
        key: fieldKey,
        value: value,
        isExpanded: true,
        isDense: true,
        dropdownColor: palette.surface,
        style: TextStyle(
          fontSize: 14,
          color: palette.text,
          fontFamilyFallback: kShelfSansFallback,
        ),
        items: <DropdownMenuItem<T>>[
          for (final item in values)
            DropdownMenuItem<T>(
              value: item,
              child: Text(
                labelOf(item),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: (next) {
          if (next != null) onChanged(next);
        },
      ),
    ),
  );
}

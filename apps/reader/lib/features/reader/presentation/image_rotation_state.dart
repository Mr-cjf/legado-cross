/// 漫画图片旋转的作用域状态：当前图 › 本章 › 会话全局默认。
///
/// 规则对应 `docs/design/modu-ui-handoff/comic-image-rotate/README.md`：
/// - 单图显式值（含 0°）优先于本章值，本章值优先于会话全局默认。
/// - 图片按本章内的位置（图片进度显示的序号，1 起）存储，同一 URL 出现在不同
///   位置时互不影响；未加载的图片也能直接套用本章角度。
/// - 「应用到本章」把当前绝对角度赋给本章所有图，覆盖此前所有单图调整。
/// - 普通旋转和整章应用都不修改全局默认；只有主动「设为全局默认」才写入，且
///   对当前其他图片不立即生效，下一章或下次阅读才采用。
/// - 切章、换源、退出阅读时清除单图覆盖与本章值这些临时调整。
///
/// 本文件不依赖 Flutter，便于在无 widget 环境下单独测试。
library;

/// 旋转档位数：0°、90°、180°、270°。
const int imageRotationQuarterTurnCount = 4;

/// 把任意整数（含负值与越界值）归一化到 0…3 档。Dart 的 `%` 对正除数总返回
/// 非负结果，因此 `-1 % 4 == 3`。
int normalizeImageQuarterTurns(int quarterTurns) =>
    quarterTurns % imageRotationQuarterTurnCount;

/// 显示角度 0/90/180/270，供角度徽标与读屏播报使用。
int imageRotationDegrees(int quarterTurns) =>
    normalizeImageQuarterTurns(quarterTurns) * 90;

/// 顺时针一档：0° → 90° → 180° → 270° → 0°。
int rotateImageQuarterTurnsClockwise(int quarterTurns) =>
    (normalizeImageQuarterTurns(quarterTurns) + 1) %
    imageRotationQuarterTurnCount;

/// 逆时针一档：0° → 270° → 180° → 90° → 0°。
int rotateImageQuarterTurnsCounterClockwise(int quarterTurns) =>
    (normalizeImageQuarterTurns(quarterTurns) +
        imageRotationQuarterTurnCount -
        1) %
    imageRotationQuarterTurnCount;

/// 漫画图片旋转的当前章作用域状态。
///
/// 一个实例对应一次图片阅读会话；章节切换时调用 [clearForChapterChange]。
class ImageRotationState {
  /// [globalDefaultQuarterTurns] 是本次会话读到的全局默认角度（缺省或非法值
  /// 按 0°），同时作为第一章的回退角度。
  ImageRotationState({int globalDefaultQuarterTurns = 0})
    : _globalDefaultQuarterTurns = normalizeImageQuarterTurns(
        globalDefaultQuarterTurns,
      ),
      _chapterFallbackQuarterTurns = normalizeImageQuarterTurns(
        globalDefaultQuarterTurns,
      );

  /// 单图显式值，键为本章内的图片位置（1 起序号）。0 也是显式值。
  final Map<int, int> _imageQuarterTurns = <int, int>{};

  int _globalDefaultQuarterTurns;
  int _chapterFallbackQuarterTurns;
  int? _chapterQuarterTurns;

  /// 「设为全局默认」保存的会话全局默认，随设置持久化后下次阅读生效。
  int get globalDefaultQuarterTurns => _globalDefaultQuarterTurns;

  /// 本章的回退角度：进入本章（构造或清空临时值）时对全局默认的快照。
  ///
  /// 保存新的全局默认不会改动该快照，因此当前这一章的其他图片保持原样。
  int get chapterFallbackQuarterTurns => _chapterFallbackQuarterTurns;

  /// 「应用到本章」赋给本章所有图的绝对角度；未应用过时为 null。
  int? get chapterQuarterTurns => _chapterQuarterTurns;

  /// 该位置是否设置了单图显式值（含 0°）。
  bool hasImageOverride(int imagePosition) {
    _checkImagePosition(imagePosition);
    return _imageQuarterTurns.containsKey(imagePosition);
  }

  /// 该位置的单图显式值（含 0°）；未设置返回 null，用于区分显式 0° 与未设置。
  int? imageOverrideQuarterTurns(int imagePosition) {
    _checkImagePosition(imagePosition);
    return _imageQuarterTurns[imagePosition];
  }

  /// 该位置实际生效的绝对角度：单图显式值 > 本章值 > 本章回退（全局快照）。
  int quarterTurnsFor(int imagePosition) {
    _checkImagePosition(imagePosition);
    return _imageQuarterTurns[imagePosition] ??
        _chapterQuarterTurns ??
        _chapterFallbackQuarterTurns;
  }

  /// 只改当前图：写入该位置的显式值（含 0°）。不影响其他图、本章值与全局默认。
  void setImageQuarterTurns(int imagePosition, int quarterTurns) {
    _checkImagePosition(imagePosition);
    _imageQuarterTurns[imagePosition] =
        normalizeImageQuarterTurns(quarterTurns);
  }

  /// 「重置」：把当前图显式设为 0°。即使本章值或全局默认不是 0° 也落到 0°。
  void resetImage(int imagePosition) => setImageQuarterTurns(imagePosition, 0);

  /// 主键单击：当前图顺时针一档，基于生效角度累计。
  void rotateImageClockwise(int imagePosition) => setImageQuarterTurns(
    imagePosition,
    rotateImageQuarterTurnsClockwise(quarterTurnsFor(imagePosition)),
  );

  /// 「向左 90°」：当前图逆时针一档，基于生效角度累计。
  void rotateImageCounterClockwise(int imagePosition) => setImageQuarterTurns(
    imagePosition,
    rotateImageQuarterTurnsCounterClockwise(quarterTurnsFor(imagePosition)),
  );

  /// 「应用到本章」：把 [quarterTurns] 作为本章所有图（含尚未加载的图）的绝对
  /// 角度，覆盖此前所有单图调整；不改全局默认。
  void applyToChapter(int quarterTurns) {
    _chapterQuarterTurns = normalizeImageQuarterTurns(quarterTurns);
    _imageQuarterTurns.clear();
  }

  /// 「设为全局默认」：只保存会话全局默认，当前章其他图片的角度保持原样。
  void setGlobalDefault(int quarterTurns) {
    _globalDefaultQuarterTurns = normalizeImageQuarterTurns(quarterTurns);
  }

  /// 切章：清除单图覆盖与本章值，新章以当前全局默认为回退。
  void clearForChapterChange() => _clearTemporaryValues();

  /// 换源：清除单图覆盖与本章值，新源第一章以当前全局默认为回退。
  void clearForSourceChange() => _clearTemporaryValues();

  /// 退出阅读：清除单图覆盖与本章值；全局默认保留，供下次阅读使用。
  void clearOnExit() => _clearTemporaryValues();

  void _clearTemporaryValues() {
    _imageQuarterTurns.clear();
    _chapterQuarterTurns = null;
    _chapterFallbackQuarterTurns = _globalDefaultQuarterTurns;
  }

  void _checkImagePosition(int imagePosition) {
    if (imagePosition < 1) {
      throw RangeError.value(
        imagePosition,
        'imagePosition',
        '图片位置按图片进度显示的序号（1 起）存储',
      );
    }
  }
}

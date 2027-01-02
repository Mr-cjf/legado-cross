/// JS 宿主 `java.*` 字体桥（`queryTTF` / `queryBase64TTF` / `replaceFont`）。
///
/// 契约（当前实现策略，非上游源码复制；与 Legado 的差异在此记录）：
/// - 本仓库当前**没有可接入的阅读器字体层**：没有字体下载注册表，也没有
///   运行时动态字体替换入口。因此求值器默认注入关闭态桥：三个成员都存在，
///   调用固定上报 `E_CAPABILITY_UNSUPPORTED`（`replaceFont` 返回 false，
///   其余返回 null），不抛 ReferenceError，也不伪造字体名或假装替换成功。
/// - 后续若接入字体层，可注入实现 [JsFontLayer] 的对象；桥负责参数校验
///   （零 / 一参、String、长度上限）与脱敏诊断，字体层负责实际的字体读取 /
///   注册 / 替换，并且仍受本桥的预算上限约束。
/// - 成员签名：`queryTTF(url)`、`queryBase64TTF(base64)`、`replaceFont(name)`；
///   全部一参 String。缺少实参 / 类型非法上报 `E_JS_EXCEPTION`；超过长度上限
///   上报 `E_RESOURCE_LIMIT`；多余实参上报 `E_CAPABILITY_UNSUPPORTED`。
/// - `queryTTF(url)` 只接受 http(s) 绝对地址（无 userinfo、host 非空），
///   非法地址按 `E_JS_EXCEPTION` 拒绝。
/// - 诊断只上报 `(错误码, 固定成员名)`，不回显 URL、字体名或字体字节。
library;

import '../contracts/rule_engine.dart';

const Object _unset = Object();

/// 阅读器字体层契约（下载 / 读取字体、注册字体名、替换当前正文字体）。
///
/// 当前没有生产实现；仅作为后续接线入口与测试替身使用。实现方必须自行守住
/// 网络与存储边界（本桥只做参数与上限校验，不代替字体层做安全校验）。
abstract interface class JsFontLayer {
  /// 从 URL 读取并注册字体，返回字体名；失败返回 null。
  String? queryTtf(String url, {required int maxBytes});

  /// 从 Base64 文本读取并注册字体，返回字体名；失败返回 null。
  String? queryBase64Ttf(String base64, {required int maxBytes});

  /// 替换当前正文使用的字体；成功返回 true。
  bool replaceFont(String fontName);
}

/// 受限字体桥：无字体层时所有成员按 `E_CAPABILITY_UNSUPPORTED` 拒绝。
class JsFontBridge {
  JsFontBridge({this.layer}) : _enabled = layer != null;

  /// 关闭态桥（无字体层）。
  factory JsFontBridge.disabled() => JsFontBridge();

  /// 默认字体输入字节上限（8 MiB）。
  static const int defaultMaxBytes = 8 * 1024 * 1024;

  /// 默认字体名最大长度（字符）。
  static const int defaultMaxFontNameLength = 256;

  /// 默认 URL 最大长度（字符）。
  static const int defaultMaxUrlLength = 2048;

  /// 默认 Base64 文本最大长度（字符）。
  static const int defaultMaxBase64Length = 12 * 1024 * 1024;

  static const String memberQueryTtf = 'queryTTF';
  static const String memberQueryBase64Ttf = 'queryBase64TTF';
  static const String memberReplaceFont = 'replaceFont';

  /// 注入的字体层；null 表示能力未接入。
  final JsFontLayer? layer;
  final bool _enabled;

  /// 默认上限在构造时固定；字体层若需要更小预算由实现自行收紧。
  final int maxBytes = defaultMaxBytes;

  /// 是否注入字体层。
  bool get isEnabled => _enabled;

  /// 构造 `java` 对象上的三个成员；[onError] 只收到 `(错误码, 成员名)`。
  Map<String, dynamic> buildMembers({
    required void Function(String code, String member) onError,
  }) {
    bool ready(String member, List<dynamic> trailing) {
      if (!_enabled) {
        onError(RuleDiagnosticCode.capabilityUnsupported, member);
        return false;
      }
      for (final arg in trailing) {
        if (!identical(arg, _unset)) {
          onError(RuleDiagnosticCode.capabilityUnsupported, member);
          return false;
        }
      }
      return true;
    }

    dynamic queryTtfMember([
      dynamic url = _unset,
      dynamic b = _unset,
      dynamic c = _unset,
    ]) {
      const member = memberQueryTtf;
      if (!ready(member, <dynamic>[b, c])) return null;
      if (url is! String) {
        onError(RuleDiagnosticCode.jsException, member);
        return null;
      }
      final text = url.trim();
      if (text.isEmpty || text.length > defaultMaxUrlLength) {
        onError(
          text.length > defaultMaxUrlLength
              ? RuleDiagnosticCode.resourceLimit
              : RuleDiagnosticCode.jsException,
          member,
        );
        return null;
      }
      final parsed = Uri.tryParse(text);
      if (parsed == null ||
          (parsed.scheme != 'http' && parsed.scheme != 'https') ||
          parsed.host.isEmpty ||
          parsed.userInfo.isNotEmpty) {
        onError(RuleDiagnosticCode.jsException, member);
        return null;
      }
      try {
        return layer!.queryTtf(text, maxBytes: maxBytes);
      } on Object {
        onError(RuleDiagnosticCode.jsException, member);
        return null;
      }
    }

    dynamic queryBase64TtfMember([
      dynamic base64Text = _unset,
      dynamic b = _unset,
      dynamic c = _unset,
    ]) {
      const member = memberQueryBase64Ttf;
      if (!ready(member, <dynamic>[b, c])) return null;
      if (base64Text is! String) {
        onError(RuleDiagnosticCode.jsException, member);
        return null;
      }
      if (base64Text.isEmpty) {
        onError(RuleDiagnosticCode.jsException, member);
        return null;
      }
      if (base64Text.length > defaultMaxBase64Length) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return null;
      }
      try {
        return layer!.queryBase64Ttf(base64Text, maxBytes: maxBytes);
      } on Object {
        onError(RuleDiagnosticCode.jsException, member);
        return null;
      }
    }

    dynamic replaceFontMember([
      dynamic fontName = _unset,
      dynamic b = _unset,
      dynamic c = _unset,
    ]) {
      const member = memberReplaceFont;
      if (!ready(member, <dynamic>[b, c])) return false;
      if (fontName is! String) {
        onError(RuleDiagnosticCode.jsException, member);
        return false;
      }
      final text = fontName.trim();
      if (text.isEmpty) {
        onError(RuleDiagnosticCode.jsException, member);
        return false;
      }
      if (text.length > defaultMaxFontNameLength) {
        onError(RuleDiagnosticCode.resourceLimit, member);
        return false;
      }
      try {
        return layer!.replaceFont(text);
      } on Object {
        onError(RuleDiagnosticCode.jsException, member);
        return false;
      }
    }

    return <String, dynamic>{
      memberQueryTtf: queryTtfMember,
      memberQueryBase64Ttf: queryBase64TtfMember,
      memberReplaceFont: replaceFontMember,
    };
  }
}

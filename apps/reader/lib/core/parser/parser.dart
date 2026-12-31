/// 书源解析层：搜索 / 发现 / 详情 / 目录 / 正文。
///
/// 仅依赖 Wave 3A 契约（RuleEngine、SourceHttpClient、模型），
/// 不依赖具体引擎实现。
library;

export 'content_blocks.dart';
export 'js_static.dart';
export 'parse_models.dart';
export 'parser_exception.dart';
export 'parser_retry.dart';
export 'search_merger.dart';
export 'source_dispatch.dart';
export 'source_parser.dart';
export 'url_utils.dart';

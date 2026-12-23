/// legado-cross 纯 Dart 核心层（书源模型 + 公共接口 + 导入导出与校验）。
///
/// 该层不依赖 Flutter；后续规则引擎 / HTTP 抓取 / JS 引擎实现均实现
/// `contracts/` 中的接口。
library;

export 'codec/book_source_codec.dart';
export 'contracts/book_source_repository.dart';
export 'contracts/book_source_validator.dart';
export 'contracts/rule_engine.dart';
export 'contracts/source_http_client.dart';
export 'engine/engine.dart';
export 'impl/default_book_source_validator.dart';
export 'impl/in_memory_book_source_repository.dart';
export 'json_reader.dart';
export 'models/book_source.dart';
export 'models/rules.dart';
export 'parser/parser.dart';
export 'services/services.dart';

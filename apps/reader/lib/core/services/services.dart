/// 公共应用服务层（Wave 4）：HTTP 日志、书源调试、书源校验与服务组装。
///
/// 供 MCP Server、调试 WebSocket Server 与阅读器共用，不绑定传输层。
library;

export 'app_services.dart';
export 'http_log_entry.dart';
export 'http_log_sanitizer.dart';
export 'http_log_store.dart';
export 'logging_source_http_client.dart';
export 'source_checker.dart';
export 'source_debugger.dart';

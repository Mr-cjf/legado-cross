import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/persistence/atomic_json_store.dart';
import 'agent_host_errors.dart';
import 'agent_host_layout.dart';
import 'agent_host_models.dart';
import 'agent_session_store.dart';

/// 会话事件文件在内存中的续号/截断缓存。
final class _EventFileState {
  const _EventFileState({required this.lastSeq, required this.validEnd});

  /// 最后一个有效事件的 seq（文件为空时为 0）。
  final int lastSeq;

  /// 最后一个有效且以换行结束的行的末尾字节偏移；其后是坏行/半行，追加前截断。
  final int validEnd;
}

/// 单次扫描结果。
final class _EventScan {
  const _EventScan({required this.events, required this.validEnd});

  final List<AgentSessionEventRecord> events;

  final int validEnd;
}

/// 文件化 [AgentSessionStore]：
/// - 索引 `sessions/index.v1.json`（`schemaVersion:1` + `sessions`）；
/// - 事件 `sessions/<sessionId>.events.v1.jsonl`，每行一条
///   [AgentSessionEventRecord.toJson]，追加写入并 flush。
///
/// 全部公共方法经单一串行队列（Future 链，失败不毒化队列）；IO/格式错误统一
/// 包装为 [AgentStoreException]（保留 cause）。`close()` 后调用抛
/// [AgentHostException]（`hostClosed`）。
///
/// 事件日志读取流式进行（分块 + 按字节行切分），不整文件读入；解析到首个损坏行
/// 即停止并忽略其后，写入前截断到最后一个有效行末尾，保证追加后仍可读。
final class FileAgentSessionStore implements AgentSessionStore {
  FileAgentSessionStore({
    required this.layout,
    AtomicJsonStore Function(String filePath)? storeFactory,
  }) : _indexStore = (storeFactory ?? AtomicJsonStore.new)(
          layout.sessionIndexFile,
        );

  final AgentHostLayout layout;

  final AtomicJsonStore _indexStore;

  final Map<String, _EventFileState> _eventStates =
      <String, _EventFileState>{};

  Future<void> _queue = Future<void>.value();

  bool _closed = false;

  /// 串行化公共方法；单次失败不毒化队列。
  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return result;
  }

  void _ensureOpen() {
    if (_closed) {
      throw AgentHostException(
        AgentHostErrorCode.hostClosed,
        'agent session store is closed',
      );
    }
  }

  String _eventsPath(String sessionId) =>
      layout.sessionEventsFile(sessionId);

  @override
  Future<List<AgentSessionSummary>> listSessions() => _serial(() async {
        _ensureOpen();
        final index = await _loadIndex();
        final sessions = <AgentSessionSummary>[
          for (final session in index.sessions) _copySummary(session),
        ];
        sessions.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        return sessions;
      });

  @override
  Future<AgentSessionSummary?> findSession(String sessionId) =>
      _serial(() async {
        _ensureOpen();
        // 非法 id 视作「不存在」返回 null（查询不抛错）。
        if (!AgentSessionId.isValid(sessionId)) return null;
        final index = await _loadIndex();
        for (final session in index.sessions) {
          if (session.id == sessionId) return _copySummary(session);
        }
        return null;
      });

  @override
  Future<AgentSessionSummary> createSession(AgentSessionSummary summary) =>
      _serial(() async {
        _ensureOpen();
        if (!AgentSessionId.isValid(summary.id)) {
          throw AgentStoreException('invalid session id: ${summary.id}');
        }
        final index = await _loadIndex();
        for (final session in index.sessions) {
          if (session.id == summary.id) {
            throw AgentStoreException(
              'session already exists: ${summary.id}',
            );
          }
        }
        final copy = _copySummary(summary);
        await _writeIndex(
          AgentSessionIndex(
            sessions: <AgentSessionSummary>[...index.sessions, copy],
          ),
        );
        return _copySummary(copy);
      });

  @override
  Future<AgentSessionSummary> updateSession(
    String sessionId,
    AgentSessionSummary Function(AgentSessionSummary current) mutate,
  ) =>
      _serial(() async {
        _ensureOpen();
        if (!AgentSessionId.isValid(sessionId)) {
          throw AgentStoreException('invalid session id: $sessionId');
        }
        final index = await _loadIndex();
        final position =
            index.sessions.indexWhere((session) => session.id == sessionId);
        if (position < 0) {
          throw AgentStoreException('session not found: $sessionId');
        }
        final updated = mutate(_copySummary(index.sessions[position]));
        if (updated.id != sessionId) {
          throw AgentStoreException(
            'session id must not change: ${updated.id}',
          );
        }
        final sessions = <AgentSessionSummary>[...index.sessions];
        sessions[position] = _copySummary(updated);
        await _writeIndex(AgentSessionIndex(sessions: sessions));
        return _copySummary(updated);
      });

  @override
  Future<List<AgentSessionEventRecord>> appendHostEvent(
    AgentHostEvent event,
  ) async {
    _ensureOpen();
    final draft = draftSessionEventFor(event);
    if (draft == null) return const <AgentSessionEventRecord>[];
    return <AgentSessionEventRecord>[await appendDraft(draft)];
  }

  @override
  Future<AgentSessionEventRecord> appendDraft(AgentSessionEventDraft draft) =>
      _serial(() async {
        _ensureOpen();
        final sessionId = draft.sessionId;
        if (!AgentSessionId.isValid(sessionId)) {
          throw AgentStoreException('invalid session id: $sessionId');
        }
        final file = File(_eventsPath(sessionId));
        try {
          var state = _eventStates[sessionId];
          if (state == null) {
            final scan = await _scanEvents(file);
            state = _EventFileState(
              lastSeq: scan.events.isEmpty ? 0 : scan.events.last.seq,
              validEnd: scan.validEnd,
            );
            _eventStates[sessionId] = state;
          }
          final record = AgentSessionEventRecord(
            seq: state.lastSeq + 1,
            at: draft.at.toUtc(),
            sessionId: sessionId,
            type: draft.type,
            payload: draft.payload,
          );
          final line = utf8.encode('${jsonEncode(record.toJson())}\n');
          if (!await file.parent.exists()) {
            await file.parent.create(recursive: true);
          }
          final raf = await file.open(mode: FileMode.append);
          try {
            final length = await raf.length();
            if (state.validEnd < length) {
              // 截掉坏行/半行尾部，保证新事件紧随最后一个有效行。
              await raf.truncate(state.validEnd);
            }
            await raf.setPosition(state.validEnd);
            await raf.writeFrom(line);
            await raf.flush();
          } finally {
            await raf.close();
          }
          _eventStates[sessionId] = _EventFileState(
            lastSeq: record.seq,
            validEnd: state.validEnd + line.length,
          );
          return record;
        } catch (error) {
          // 失败时不保留可能已失真的续号/偏移缓存，下次重新扫描。
          _eventStates.remove(sessionId);
          if (error is AgentHostException) rethrow;
          throw AgentStoreException(
            'failed to append session event for $sessionId',
            cause: error,
          );
        }
      });

  @override
  Future<List<AgentSessionEventRecord>> readEvents(
    String sessionId, {
    int afterSeq = 0,
    int? limit,
  }) =>
      _serial(() async {
        _ensureOpen();
        if (!AgentSessionId.isValid(sessionId)) {
          throw AgentStoreException('invalid session id: $sessionId');
        }
        if (limit != null && limit <= 0) {
          return const <AgentSessionEventRecord>[];
        }
        final file = File(_eventsPath(sessionId));
        final _EventScan scan;
        try {
          scan = await _scanEvents(file);
        } catch (error) {
          throw AgentStoreException(
            'failed to read session events for $sessionId',
            cause: error,
          );
        }
        _eventStates[sessionId] = _EventFileState(
          lastSeq: scan.events.isEmpty ? 0 : scan.events.last.seq,
          validEnd: scan.validEnd,
        );
        final result = <AgentSessionEventRecord>[];
        for (final event in scan.events) {
          if (event.seq <= afterSeq) continue;
          result.add(event);
          if (limit != null && result.length >= limit) break;
        }
        return result;
      });

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    // 队列链已吞掉单次错误，此处不会因某次失败而抛出。
    final pending = _queue;
    await pending;
    _eventStates.clear();
    await _indexStore.close();
  }

  // ---------------------------------------------------------------------------
  // 索引读写
  // ---------------------------------------------------------------------------

  Future<AgentSessionIndex> _loadIndex() async {
    final StoredJson stored;
    try {
      stored = await _indexStore.read();
    } on AtomicStoreCorruptException catch (error) {
      throw AgentStoreException('session index is corrupt', cause: error);
    }
    if (stored.value.isEmpty) return const AgentSessionIndex();
    return AgentSessionIndex.fromJson(stored.value);
  }

  Future<void> _writeIndex(AgentSessionIndex index) async {
    try {
      await _indexStore.write(index.toJson());
    } on AgentHostException {
      rethrow;
    } catch (error) {
      throw AgentStoreException('failed to write session index', cause: error);
    }
  }

  static AgentSessionSummary _copySummary(AgentSessionSummary summary) =>
      AgentSessionSummary(
        id: summary.id,
        title: summary.title,
        createdAt: summary.createdAt,
        updatedAt: summary.updatedAt,
        runtimeVersion: summary.runtimeVersion,
        model: summary.model,
        contextState: summary.contextState,
        draftRefs: List<String>.of(summary.draftRefs),
        lastStatus: summary.lastStatus,
      );

  // ---------------------------------------------------------------------------
  // 事件日志扫描
  // ---------------------------------------------------------------------------

  /// 分块读取事件文件；解析到首个坏行（含尾部半行）即停止，
  /// [validEnd] 指向该坏行起点之前的最后一个完整行末尾。
  static Future<_EventScan> _scanEvents(File file) async {
    final events = <AgentSessionEventRecord>[];
    var validEnd = 0;
    if (!await file.exists()) {
      return _EventScan(events: events, validEnd: 0);
    }
    final raf = await file.open();
    try {
      final chunk = Uint8List(64 * 1024);
      final pending = BytesBuilder(copy: false);
      var lineStart = 0;
      var position = 0;
      var stopped = false;
      while (!stopped) {
        final read = await raf.readInto(chunk);
        if (read <= 0) break;
        final view = Uint8List.sublistView(chunk, 0, read);
        var from = 0;
        while (true) {
          final newline = view.indexOf(0x0A, from);
          if (newline < 0) {
            if (from < read) {
              pending.add(Uint8List.sublistView(view, from));
            }
            break;
          }
          if (newline > from) {
            pending.add(Uint8List.sublistView(view, from, newline));
          }
          final lineBytes = pending.takeBytes();
          if (!_isBlankLine(lineBytes)) {
            final event = _parseEventLine(lineBytes);
            if (event == null) {
              validEnd = lineStart;
              stopped = true;
              break;
            }
            events.add(event);
          }
          lineStart = position + newline + 1;
          validEnd = lineStart;
          from = newline + 1;
        }
        position += read;
      }
      if (!stopped && pending.length > 0) {
        // 尾部半行（无结束换行）视为损坏边界，截断到该半行起点。
        validEnd = lineStart;
      }
    } finally {
      await raf.close();
    }
    return _EventScan(events: events, validEnd: validEnd);
  }

  /// 空行（含 CRLF 的纯空白行）忽略并继续。
  static bool _isBlankLine(List<int> bytes) {
    for (final byte in bytes) {
      if (byte != 0x20 && byte != 0x09 && byte != 0x0D) return false;
    }
    return true;
  }

  /// 解析单行；任一环节失败（UTF-8 / JSON / 结构 / 未知 type）返回 null。
  static AgentSessionEventRecord? _parseEventLine(List<int> bytes) {
    final payload = bytes.isNotEmpty && bytes.last == 0x0D
        ? bytes.sublist(0, bytes.length - 1)
        : bytes;
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(payload));
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final map = <String, Object?>{};
    for (final entry in decoded.entries) {
      if (entry.key is! String) return null;
      map[entry.key as String] = entry.value;
    }
    try {
      return AgentSessionEventRecord.fromJson(map);
    } catch (_) {
      return null;
    }
  }
}

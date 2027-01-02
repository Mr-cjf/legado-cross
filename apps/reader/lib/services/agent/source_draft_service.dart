import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../core/contracts/book_source_repository.dart';
import '../../core/models/book_source.dart';
import '../../core/persistence/atomic_json_store.dart';
import '../../core/persistence/file_book_source_repository.dart';
import '../../core/services/http_log_sanitizer.dart';
import '../../core/services/source_debugger.dart';
import 'source_draft_conflicts.dart';
import 'source_draft_models.dart';
import 'source_rule_patch.dart';

export 'source_draft_conflicts.dart';
export 'source_draft_models.dart';
export 'source_rule_patch.dart';

/// 草案存储损坏 / envelope 非法时抛出（原文件保持不动）。
class DraftStoreException implements Exception {
  const DraftStoreException(this.message);

  final String message;

  @override
  String toString() => 'DraftStoreException: $message';
}

/// 草案不存在。
class DraftNotFoundException implements Exception {
  const DraftNotFoundException(this.id);

  final String id;

  @override
  String toString() => '草案不存在: $id';
}

/// 确认时草案 revision 与调用方期望不一致。
class DraftRevisionConflictException implements Exception {
  const DraftRevisionConflictException({
    required this.id,
    required this.expectedRevision,
    required this.actualRevision,
  });

  final String id;
  final int expectedRevision;
  final int actualRevision;

  @override
  String toString() =>
      '草案版本冲突：id=$id，期望 revision=$expectedRevision，实际 revision=$actualRevision';
}

/// 草案尚未通过验证（或验证已失效），不能确认。
class DraftNotVerifiedException implements Exception {
  const DraftNotVerifiedException({
    required this.id,
    required this.status,
    this.message,
  });

  final String id;
  final DraftStatus status;

  /// 拒绝确认的具体原因（如修复草案未通过严格验证 / 定向复验未通过）；为空时用通用文案。
  final String? message;

  @override
  String toString() =>
      message ?? '草案未验证通过，不可确认：id=$id，当前状态=${status.name}';
}

/// 草案验证所依据的正式库 revision 已过期（重启或正式库变化）。
class DraftStaleException implements Exception {
  const DraftStaleException({
    required this.id,
    required this.verifiedAgainstRevision,
    required this.currentRepositoryRevision,
  });

  final String id;
  final int verifiedAgainstRevision;
  final int currentRepositoryRevision;

  @override
  String toString() =>
      '草案验证已过期，请重新验证：id=$id，验证时仓库 revision=$verifiedAgainstRevision，当前 revision=$currentRepositoryRevision';
}

/// 草案验证被调用方取消：草案保持验证前状态（不改为 failed/verified，不写盘）。
class DraftVerificationCancelledException implements Exception {
  const DraftVerificationCancelledException(this.id);

  final String id;

  @override
  String toString() => '草案验证已取消: $id';
}

/// 书源草案服务：候选书源 / 删除草案的持久化与确认闭环。
///
/// 语义（Wave 5 方案）：
/// - 草案只描述候选修改，不直接改正式库；只有 [confirm] 才写正式库，且仅 App 本机可调用；
/// - 验证结果绑定正式库 revision；修订、重新验证、重启或正式库变化都会使验证失效；
/// - 所有公开操作串行执行，写盘成功后才更新内存，保证内存与盘一致。
class SourceDraftService {
  SourceDraftService._(
    this._store,
    this._repository,
    this._debugger,
    this._searchKeyword,
    this._drafts,
    this._envelopeRevision,
  );

  /// 当前支持的草案文件 schemaVersion。
  static const int schemaVersion = 1;

  /// URL 命中多条同址书源时的失败提示：旧草案协议只按 URL 定位、
  /// 没有来源键选择，无法区分用户确认目标，必须拒绝保存/删除。
  static const String ambiguousSourceMessage = '该地址对应多个书源，请在书源管理中选择具体书源。';

  final AtomicJsonStore _store;
  final FileBookSourceRepository _repository;
  final SourceDebugger _debugger;
  final String _searchKeyword;
  Map<String, SourceDraft> _drafts;
  int _envelopeRevision;

  bool _closed = false;
  Future<void> _tail = Future<void>.value();
  int _idSeq = 0;

  /// 打开（或初始化）草案服务。
  ///
  /// 存储文件不存在时以空草案集启动；envelope 损坏 / schemaVersion 未知 / 条目非法时
  /// 抛出 [DraftStoreException] 并保持原文件不动。
  /// 重启后持久化的 `verified` 不跨进程信任，统一降级为 `stale`；`applied` 保留用于幂等。
  static Future<SourceDraftService> open({
    required AtomicJsonStore store,
    required BookSourceRepository repository,
    required SourceDebugger debugger,
    String searchKeyword = '',
  }) async {
    if (repository is! FileBookSourceRepository) {
      throw ArgumentError.value(
        repository,
        'repository',
        'SourceDraftService 需要支持条件提交的 FileBookSourceRepository',
      );
    }
    // 空串表示由验证路径（`SourceDebugger.verifyCandidate`）按校验词表随机取词，
    // 实际使用的关键词会记录在搜索阶段文案中，便于复现。
    final keyword = searchKeyword.trim();
    final drafts = <String, SourceDraft>{};
    var envelopeRevision = 0;
    final StoredJson stored;
    try {
      stored = await store.read();
    } catch (error) {
      throw DraftStoreException('草案存储读取失败: $error');
    }
    if (stored.value.isEmpty) {
      // AtomicJsonStore 对"从未写入"和"空对象 {}"都返回空 Map；
      // 文件真实存在但不是合法 envelope（缺 schemaVersion 等）时必须拒绝而非静默清空。
      if (File(store.path).existsSync()) {
        throw const DraftStoreException('草案存储 envelope 非法：缺少 schemaVersion');
      }
    } else {
      envelopeRevision = _parseEnvelope(stored.value, drafts);
    }
    return SourceDraftService._(
      store,
      repository,
      debugger,
      keyword,
      drafts,
      envelopeRevision,
    );
  }

  static int _parseEnvelope(
    Map<String, dynamic> raw,
    Map<String, SourceDraft> drafts,
  ) {
    final schema = raw['schemaVersion'];
    if (schema is! int || schema != schemaVersion) {
      throw DraftStoreException(
        '草案存储 schemaVersion 不支持: $schema（仅支持 $schemaVersion）',
      );
    }
    final revision = raw['revision'];
    if (revision is! int || revision < 0) {
      throw DraftStoreException('草案存储 revision 非法: $revision');
    }
    final rawDrafts = raw['drafts'];
    if (rawDrafts is! List) {
      throw const DraftStoreException('草案存储 drafts 必须是数组');
    }
    for (var i = 0; i < rawDrafts.length; i++) {
      final item = rawDrafts[i];
      if (item is! Map) {
        throw DraftStoreException('草案存储第 ${i + 1} 项不是对象');
      }
      final SourceDraft draft;
      try {
        draft = SourceDraft.fromJson(Map<String, dynamic>.from(item));
      } on FormatException catch (error) {
        throw DraftStoreException('草案存储第 ${i + 1} 项非法: ${error.message}');
      } catch (error) {
        throw DraftStoreException('草案存储第 ${i + 1} 项非法: $error');
      }
      if (drafts.containsKey(draft.id)) {
        throw DraftStoreException('草案存储存在重复 id: ${draft.id}');
      }
      // 重启后持久化的 verified 不跨进程信任：一律降级为 stale（需重新验证）；
      // applied 原样保留用于幂等确认。
      drafts[draft.id] = draft.status == DraftStatus.verified
          ? draft.copyWith(status: DraftStatus.stale)
          : draft;
    }
    return revision;
  }

  // ---------------------------------------------------------------------------
  // 查询
  // ---------------------------------------------------------------------------

  /// 列出全部草案（按创建/插入顺序，返回深拷贝）。
  ///
  /// 只读快照：不进入串行队列，不等待进行中的验证等长操作。
  Future<List<SourceDraft>> list() async {
    _ensureOpen();
    return <SourceDraft>[for (final draft in _drafts.values) _copyDraft(draft)];
  }

  /// 按 id 读取草案（返回深拷贝，不存在返回 null）；同为只读快照，不等待队列。
  Future<SourceDraft?> get(String id) async {
    _ensureOpen();
    final draft = _drafts[id];
    return draft == null ? null : _copyDraft(draft);
  }

  // ---------------------------------------------------------------------------
  // 创建 / 修订
  // ---------------------------------------------------------------------------

  /// 创建（或等价修订）upsert 草案：同 URL 已有草案时 revision+1 并替换候选，
  /// 否则以 revision=1 新建。任何修订都会清空验证结果与 applied 标记。
  ///
  /// 若同 URL 已有草案是修复草案（`repair == true`），普通创建/修订不会抹掉
  /// `repair` 标记：修订后仍按严格验证（默认 `strict: true`）与确认门禁处理。
  ///
  /// 目标锁定（创建阶段即检查，不写正式库）：
  /// - 正式库同一地址命中多条书源 → 抛 [DraftConflictException]
  ///   （[DraftConflictKind.ambiguousSource]）；
  /// - 其他未完成草案占用同一目标 → 抛 [DraftConflictException]
  ///   （[DraftConflictKind.pendingDraftConflict]）；
  /// - 同址已有草案的候选目标地址漂移 → 抛 [DraftConflictException]
  ///   （[DraftConflictKind.targetChanged]）。
  Future<SourceDraft> createDraft(BookSource source) => _serialized(() async {
    _ensureOpen();
    final url = source.bookSourceUrl.trim();
    if (url.isEmpty) {
      throw ArgumentError.value(
        source.bookSourceUrl,
        'source',
        'bookSourceUrl 不能为空',
      );
    }
    final now = DateTime.now();
    final next = _cloneMap();
    final existing = _findByUrl(next, url);
    await _ensureUniqueFormalTarget(url);
    _ensureNoOtherPendingDraft(next, url: url, exceptId: existing?.id);
    if (existing != null &&
        existing.candidate != null &&
        existing.candidate!.bookSourceUrl.trim() != url) {
      throw DraftConflictException(
        kind: DraftConflictKind.targetChanged,
        bookSourceUrl: url,
        conflictingDraftId: existing.id,
        message:
            '已有草案 ${existing.id} 的候选目标地址已变为 ${existing.candidate!.bookSourceUrl}，'
            '与本次创建地址 $url 不一致；请先取消该草案后重新创建',
      );
    }
    final SourceDraft draft;
    if (existing != null) {
      draft = existing.copyWith(
        bookSourceUrl: url,
        name: source.bookSourceName,
        operation: DraftOperation.upsert,
        revision: existing.revision + 1,
        candidate: _cloneSource(source),
        status: DraftStatus.unverified,
        verification: null,
        verifiedAgainstRevision: null,
        applied: false,
        lastError: null,
        repair: existing.repair,
        updatedAt: now,
      );
    } else {
      draft = SourceDraft(
        id: _nextId(next),
        bookSourceUrl: url,
        name: source.bookSourceName,
        operation: DraftOperation.upsert,
        revision: 1,
        candidate: _cloneSource(source),
        status: DraftStatus.unverified,
        createdAt: now,
        updatedAt: now,
      );
    }
    next[draft.id] = draft;
    await _commit(next);
    return _copyDraft(draft);
  });

  /// 修订指定 upsert 草案：revision+1、替换候选并失效此前验证。
  ///
  /// 保留草案原有的 `repair` 标记（普通路径不得把修复草案降级为普通草案）。
  ///
  /// 目标锁定：候选的 `bookSourceUrl` 必须与草案目标地址一致（不允许借修订
  /// 改变目标书源），且同一目标不得被其他未完成草案占用。
  Future<SourceDraft> reviseDraft(String id, BookSource source) =>
      _serialized(() async {
        _ensureOpen();
        final existing = _drafts[id];
        if (existing == null) {
          throw DraftNotFoundException(id);
        }
        final url = source.bookSourceUrl.trim();
        if (url.isEmpty) {
          throw ArgumentError.value(
            source.bookSourceUrl,
            'source',
            'bookSourceUrl 不能为空',
          );
        }
        if (url != existing.bookSourceUrl) {
          throw DraftConflictException(
            kind: DraftConflictKind.targetChanged,
            bookSourceUrl: existing.bookSourceUrl,
            conflictingDraftId: existing.id,
            message:
                '修订不得改变目标书源地址：草案 ${existing.id} 的目标为 '
                '${existing.bookSourceUrl}，候选地址为 $url；请取消该草案后重新创建',
          );
        }
        final now = DateTime.now();
        final next = _cloneMap();
        _ensureNoOtherPendingDraft(next, url: url, exceptId: id);
        final updated = existing.copyWith(
          bookSourceUrl: url,
          name: source.bookSourceName,
          operation: DraftOperation.upsert,
          revision: existing.revision + 1,
          candidate: _cloneSource(source),
          status: DraftStatus.unverified,
          verification: null,
          verifiedAgainstRevision: null,
          applied: false,
          lastError: null,
          repair: existing.repair,
          updatedAt: now,
        );
        next[id] = updated;
        await _commit(next);
        return _copyDraft(updated);
      });

  /// 创建（或等价修订）删除草案。不强制校验正式源当前是否存在，确认时再判定。
  ///
  /// 与 upsert 草案共用目标锁定检查：同址多源或其他未完成草案占用同一目标时
  /// 拒绝创建；同 URL 已有删除 / upsert 草案时按等价修订接管（revision+1）。
  Future<SourceDraft> createDeleteDraft(String bookSourceUrl) =>
      _serialized(() async {
        _ensureOpen();
        final url = bookSourceUrl.trim();
        if (url.isEmpty) {
          throw ArgumentError.value(
            bookSourceUrl,
            'bookSourceUrl',
            'bookSourceUrl 不能为空',
          );
        }
        final now = DateTime.now();
        final next = _cloneMap();
        final existing = _findByUrl(next, url);
        await _ensureUniqueFormalTarget(url);
        _ensureNoOtherPendingDraft(next, url: url, exceptId: existing?.id);
        final SourceDraft draft;
        if (existing != null) {
          draft = existing.copyWith(
            bookSourceUrl: url,
            operation: DraftOperation.delete,
            revision: existing.revision + 1,
            candidate: null,
            status: DraftStatus.unverified,
            verification: null,
            verifiedAgainstRevision: null,
            applied: false,
            lastError: null,
            repair: false,
            updatedAt: now,
          );
        } else {
          final current = await _repository.getByUrl(url);
          draft = SourceDraft(
            id: _nextId(next),
            bookSourceUrl: url,
            name: current?.bookSourceName ?? '',
            operation: DraftOperation.delete,
            revision: 1,
            status: DraftStatus.unverified,
            createdAt: now,
            updatedAt: now,
          );
        }
        next[draft.id] = draft;
        await _commit(next);
        return _copyDraft(draft);
      });

  /// 修订删除草案：revision+1 并失效此前验证。
  Future<SourceDraft> reviseDeleteDraft(String id) => _serialized(() async {
    _ensureOpen();
    final existing = _drafts[id];
    if (existing == null) {
      throw DraftNotFoundException(id);
    }
    final now = DateTime.now();
    final next = _cloneMap();
    _ensureNoOtherPendingDraft(next, url: existing.bookSourceUrl, exceptId: id);
    final updated = existing.copyWith(
      operation: DraftOperation.delete,
      revision: existing.revision + 1,
      candidate: null,
      status: DraftStatus.unverified,
      verification: null,
      verifiedAgainstRevision: null,
      applied: false,
      lastError: null,
      repair: false,
      updatedAt: now,
    );
    next[id] = updated;
    await _commit(next);
    return _copyDraft(updated);
  });

  /// 创建或修订「修复草案」：基于正式库原源定向合并 [rulePatch]。
  ///
  /// 语义（供 `save_source` 的 `diagnosticId` + `expectedRevision` + `rulePatch`
  /// 修复参数在服务层落地）：
  /// - 目标身份锁定：目标必须是正式库中按 [bookSourceUrl] 唯一命中的书源；
  ///   提供 [targetSourceKey] 时必须与该书源的内部键一致。同址多源 / 目标缺失 /
  ///   身份不符一律抛 [DraftConflictException]，不写任何数据；
  /// - 版本校验：[expectedRevision] 是诊断或读取原源时正式库的 revision，必须
  ///   等于当前正式库 revision，否则视为目标已变化，要求重新诊断；
  /// - 字段白名单：[rulePatch] 经 [SourceRulePatch.parse] 校验后基于原源合并，
  ///   不能改动书源身份（URL / 内部键）、名称、启用状态等字段；
  /// - 草案占用：同址 upsert 草案按 URL 修订（revision+1、清空旧验证结果与
  ///   applied）；同址未完成的删除草案或其他指向同一目标的未完成草案视为冲突拒绝；
  ///   提供 [expectedDraftRevision] 时校验调用方看到的草案版本；
  /// - 正式库保持原状：本方法只写草案存储。
  Future<SourceDraft> createRepairDraft({
    required String diagnosticId,
    String? bookSourceUrl,
    String? targetSourceKey,
    required int expectedRevision,
    required Map<String, dynamic> rulePatch,
    int? expectedDraftRevision,
  }) => _serialized(() async {
    _ensureOpen();
    if (diagnosticId.trim().isEmpty) {
      throw ArgumentError.value(
        diagnosticId,
        'diagnosticId',
        'diagnosticId 不能为空',
      );
    }
    final wantedKey = targetSourceKey?.trim() ?? '';
    final requestedUrl = bookSourceUrl?.trim() ?? '';
    if (wantedKey.isEmpty && requestedUrl.isEmpty) {
      throw ArgumentError.value(
        bookSourceUrl,
        'bookSourceUrl',
        'bookSourceUrl 或 targetSourceKey 至少提供一个',
      );
    }
    final patch = SourceRulePatch.parse(rulePatch);
    // 目标定位：优先按内部 sourceKey 精确定位（展示用脱敏 URL 不参与身份判定），
    // 仅在未提供 sourceKey 时回退按 bookSourceUrl 唯一匹配。
    final BookSource target;
    if (wantedKey.isNotEmpty) {
      final all = await _repository.getAll();
      final byKey = <BookSource>[
        for (final source in all)
          if (source.sourceKey == wantedKey) source,
      ];
      if (byKey.isEmpty) {
        if (requestedUrl.isNotEmpty) {
          final byUrl = await _sourcesByUrl(requestedUrl);
          if (byUrl.isNotEmpty) {
            throw DraftConflictException(
              kind: DraftConflictKind.targetChanged,
              bookSourceUrl: requestedUrl,
              message:
                  '目标书源身份已变化：期望 sourceKey=$wantedKey，正式库中该地址书源的身份已不同；'
                  '请重新诊断后再修复',
            );
          }
        }
        throw DraftConflictException(
          kind: DraftConflictKind.targetMissing,
          bookSourceUrl: requestedUrl,
          message:
              '目标书源不存在（可能已被删除或地址已变化）：'
              '${requestedUrl.isEmpty ? wantedKey : requestedUrl}；请重新诊断后再修复',
        );
      }
      target = byKey.single;
    } else {
      final matches = await _sourcesByUrl(requestedUrl);
      if (matches.length > 1) {
        throw DraftConflictException(
          kind: DraftConflictKind.ambiguousSource,
          bookSourceUrl: requestedUrl,
          message: ambiguousSourceMessage,
        );
      }
      if (matches.isEmpty) {
        throw DraftConflictException(
          kind: DraftConflictKind.targetMissing,
          bookSourceUrl: requestedUrl,
          message:
              '目标书源不存在（可能已被删除或地址已变化）：$requestedUrl；请重新诊断后再修复',
        );
      }
      target = matches.single;
    }
    // 草案目标地址始终使用正式库原源的真实地址（不信任调用方传入的脱敏值）。
    final url = target.bookSourceUrl;
    final repoRevision = _repository.revision;
    if (expectedRevision != repoRevision) {
      throw DraftConflictException(
        kind: DraftConflictKind.targetChanged,
        bookSourceUrl: url,
        message:
            '书源仓库版本已变化：期望 revision=$expectedRevision，当前 '
            'revision=$repoRevision，目标书源可能已被修改；请重新诊断后再修复',
      );
    }
    final candidate = patch.applyTo(target);
    if (candidate.bookSourceUrl != target.bookSourceUrl ||
        candidate.sourceKey != target.sourceKey) {
      throw DraftConflictException(
        kind: DraftConflictKind.targetChanged,
        bookSourceUrl: url,
        message: '合并后的候选书源身份与原源不一致，已拒绝创建修复草案',
      );
    }
    final now = DateTime.now();
    final next = _cloneMap();
    final existing = _findByUrl(next, url);
    _ensureNoOtherPendingDraft(
      next,
      url: url,
      exceptId: existing?.id,
      targetSourceKey: target.sourceKey,
    );
    final SourceDraft draft;
    if (existing != null) {
      if (existing.operation == DraftOperation.delete) {
        throw DraftConflictException(
          kind: DraftConflictKind.pendingDraftConflict,
          bookSourceUrl: url,
          conflictingDraftId: existing.id,
          message:
              '该地址已有未完成的删除草案（草案 ${existing.id}），请先确认或取消该草案，'
              '再创建修复草案',
        );
      }
      if (expectedDraftRevision != null &&
          existing.revision != expectedDraftRevision) {
        throw DraftRevisionConflictException(
          id: existing.id,
          expectedRevision: expectedDraftRevision,
          actualRevision: existing.revision,
        );
      }
      draft = existing.copyWith(
        bookSourceUrl: url,
        name: candidate.bookSourceName,
        operation: DraftOperation.upsert,
        revision: existing.revision + 1,
        candidate: _cloneSource(candidate),
        status: DraftStatus.unverified,
        verification: null,
        verifiedAgainstRevision: null,
        applied: false,
        lastError: null,
        repair: true,
        updatedAt: now,
      );
    } else {
      draft = SourceDraft(
        id: _nextId(next),
        bookSourceUrl: url,
        name: candidate.bookSourceName,
        operation: DraftOperation.upsert,
        revision: 1,
        candidate: _cloneSource(candidate),
        status: DraftStatus.unverified,
        repair: true,
        createdAt: now,
        updatedAt: now,
      );
    }
    next[draft.id] = draft;
    await _commit(next);
    return _copyDraft(draft);
  });

  // ---------------------------------------------------------------------------
  // 验证
  // ---------------------------------------------------------------------------

  /// 验证草案：upsert 草案调用 [SourceDebugger.verifyCandidate]（只读）；
  /// delete 草案直接视为验证通过，并记录目标是否存在与当前正式库 revision。
  ///
  /// - 已确认保存（applied）的草案不可重新验证，抛 [StateError]；
  /// - [isCancelled] 返回 true 时中止验证：草案保持验证前状态、不写盘，
  ///   抛 [DraftVerificationCancelledException]，串行队列照常释放。
  ///
  /// 验证口径：
  /// - [strict] 为严格验证模式（四阶段 + 多章正文，见
  ///   [SourceDebugger.verifyCandidate]）；修复草案（`repair == true`）默认
  ///   `strict: true`，显式传入时以调用方为准；
  /// - [recheckStage] 与 [recheckSample] 成对提供时追加原失败场景的定向复验，
  ///   复验未通过（failed / unverifiable）整体判为未通过；仅提供其一抛
  ///   [ArgumentError]。
  Future<SourceDraft> verifyDraft(
    String id, {
    Duration? timeout,
    bool Function()? isCancelled,
    bool? strict,
    String? recheckStage,
    VerifySample? recheckSample,
  }) => _serialized(() async {
    if ((recheckStage == null) != (recheckSample == null)) {
      throw ArgumentError('recheckStage 与 recheckSample 必须成对提供');
    }
    _ensureOpen();
    final draft = _drafts[id];
    if (draft == null) {
      throw DraftNotFoundException(id);
    }
    if (draft.applied || draft.status == DraftStatus.applied) {
      throw StateError('草案已确认保存，不能重新验证');
    }
    // 目标锁定：upsert 候选地址必须与草案目标地址一致（旧数据/被篡改的地址
    // 漂移草案直接判失败，不进入验证、不写正式库）。
    if (draft.operation == DraftOperation.upsert) {
      final candidate = draft.candidate;
      if (candidate == null) {
        throw StateError('upsert 草案缺少候选书源: $id');
      }
      if (candidate.bookSourceUrl.trim() != draft.bookSourceUrl) {
        final message =
            '草案候选地址（${candidate.bookSourceUrl}）与草案目标地址'
            '（${draft.bookSourceUrl}）不一致，拒绝验证与写入正式库；请重新创建草案';
        final now = DateTime.now();
        final next = _cloneMap();
        next[id] = draft.copyWith(
          status: DraftStatus.failed,
          verification: null,
          verifiedAgainstRevision: null,
          applied: false,
          lastError: message,
          updatedAt: now,
        );
        await _commit(next);
        throw DraftConflictException(
          kind: DraftConflictKind.targetChanged,
          bookSourceUrl: draft.bookSourceUrl,
          message: message,
        );
      }
    }
    void checkCancelled() {
      if (isCancelled != null && isCancelled()) {
        throw DraftVerificationCancelledException(id);
      }
    }

    checkCancelled();
    final now = DateTime.now();
    final next = _cloneMap();
    final SourceDraft updated;
    final matches = await _sourcesByUrl(draft.bookSourceUrl);
    checkCancelled();
    if (matches.length > 1) {
      // 同址多条：旧协议无法区分确认目标，直接验证失败且不改写正式库。
      updated = _ambiguousFailure(draft, now);
    } else if (draft.operation == DraftOperation.delete) {
      final targetExists = matches.isNotEmpty;
      checkCancelled();
      updated = draft.copyWith(
        status: DraftStatus.verified,
        verification: CandidateVerification(
          verified: true,
          stages: <VerificationStage>[
            VerificationStage(
              stage: 'delete',
              ok: true,
              message: targetExists ? '目标书源存在，确认时将删除' : '目标书源不存在，确认时按无操作处理',
            ),
          ],
          checkedAt: now,
        ),
        verifiedAgainstRevision: _repository.revision,
        lastError: null,
        updatedAt: now,
      );
    } else {
      final candidate = draft.candidate;
      if (candidate == null) {
        throw StateError('upsert 草案缺少候选书源: $id');
      }
      CandidateVerification verification;
      try {
        verification = await _debugger.verifyCandidate(
          candidate,
          timeout: timeout,
          searchKeyword: _searchKeyword,
          isCancelled: isCancelled,
          strict: strict ?? draft.repair,
          recheckStage: recheckStage,
          recheckSample: recheckSample,
        );
      } on VerificationCancelledException {
        // 取消：不修改草案状态、不写盘。
        throw DraftVerificationCancelledException(id);
      } catch (error) {
        verification = CandidateVerification(
          verified: false,
          stages: <VerificationStage>[
            VerificationStage(
              stage: SourceDebugger.verifyStageSearch,
              ok: false,
              message: HttpLogSanitizer.redactBody('验证执行异常: $error'),
            ),
          ],
          checkedAt: now,
        );
      }
      if (verification.verified) {
        updated = draft.copyWith(
          status: DraftStatus.verified,
          verification: verification,
          verifiedAgainstRevision: _repository.revision,
          lastError: null,
          updatedAt: now,
        );
      } else {
        final failedStages = verification.stages
            .where((stage) => !stage.ok)
            .map((stage) => '${stage.stage}: ${stage.message}')
            .join('；');
        final recheck = verification.recheck;
        final failedRecheck = recheck != null && !recheck.ok
            ? 'recheck(${recheck.stage}): ${recheck.message}'
            : '';
        final reasons = <String>[
          if (failedStages.isNotEmpty) failedStages,
          if (failedRecheck.isNotEmpty) failedRecheck,
        ].join('；');
        updated = draft.copyWith(
          status: DraftStatus.failed,
          verification: verification,
          verifiedAgainstRevision: null,
          lastError: reasons.isEmpty ? '候选验证未通过' : reasons,
          updatedAt: now,
        );
      }
    }
    checkCancelled();
    next[id] = updated;
    await _commit(next);
    return _copyDraft(updated);
  });

  // ---------------------------------------------------------------------------
  // 确认
  // ---------------------------------------------------------------------------

  /// 确认草案：将候选（或删除）条件提交到正式书源仓库。
  ///
  /// 该方法是 App 本机确认的唯一入口，不对外暴露给 MCP。
  /// 规则：
  /// - 已应用且草案 revision 一致：幂等返回 `alreadyApplied = true`，不再写库；
  /// - 草案 revision 与 [expectedRevision] 不一致：抛 [DraftRevisionConflictException]；
  /// - 状态不是 `verified`：抛 [DraftNotVerifiedException]；
  /// - 修复草案（`repair == true`）的验证不是严格验证（`verification.strict != true`），
  ///   或带定向复验但复验未通过（failed / unverifiable）：抛
  ///   [DraftNotVerifiedException]（message 说明原因），正式库零改动；
  /// - 正式库在验证后已变化：置 `stale` 并抛 [DraftStaleException]；
  /// - 仓库 CAS 冲突：置 `stale` 并原样抛出仓库冲突异常；
  /// - 仓库写入成功后才持久化 `applied = true`。
  Future<DraftConfirmResult> confirm(
    String id, {
    required int expectedRevision,
  }) => _serialized(() async {
    _ensureOpen();
    final draft = _drafts[id];
    if (draft == null) {
      throw DraftNotFoundException(id);
    }
    final repoRevision = _repository.revision;

    // 1) 幂等：已应用且草案 revision 未变，不再写库。
    if (draft.applied && draft.revision == expectedRevision) {
      return DraftConfirmResult(
        applied: true,
        alreadyApplied: true,
        repositoryRevision: repoRevision,
        message: '草案已确认应用，无需重复提交',
      );
    }
    // 2) 草案版本以调用方确认时看到的修订为准。
    if (draft.revision != expectedRevision) {
      throw DraftRevisionConflictException(
        id: id,
        expectedRevision: expectedRevision,
        actualRevision: draft.revision,
      );
    }
    // 3) 必须处于已验证状态且带验证时的仓库 revision。
    final verifiedAgainst = draft.verifiedAgainstRevision;
    if (draft.status != DraftStatus.verified || verifiedAgainst == null) {
      throw DraftNotVerifiedException(id: id, status: draft.status);
    }

    // 3.1) 修复草案门禁：必须严格验证通过，且（若有定向复验）复验通过。
    // 不满足时拒绝确认、正式库零改动；草案状态保持 verified 以便重新严格验证。
    if (draft.repair) {
      final verification = draft.verification;
      if (verification == null || !verification.strict) {
        throw DraftNotVerifiedException(
          id: id,
          status: draft.status,
          message:
              '修复草案必须通过严格验证（strict）后才能确认保存：草案 ${draft.id} '
              '的验证结果不是严格验证，请重新验证该草案后再确认',
        );
      }
      final recheck = verification.recheck;
      if (recheck != null && !recheck.ok) {
        throw DraftNotVerifiedException(
          id: id,
          status: draft.status,
          message:
              '修复草案的定向复验未通过（${recheck.stage} / ${recheck.status.name}：'
              '${recheck.message}），不可确认保存：草案 ${draft.id} 需按原失败场景样本'
              '重新定向复验通过后再确认',
        );
      }
    }

    // 3.5) 同址多条：旧协议只按 URL 定位，无法区分用户确认目标，
    // 包括升级前已验证通过的旧草案；置 failed 并拒绝提交，正式库不改动。
    final matches = await _sourcesByUrl(draft.bookSourceUrl);
    if (matches.length > 1) {
      final now = DateTime.now();
      final next = _cloneMap();
      next[id] = _ambiguousFailure(draft, now);
      await _commit(next);
      throw DraftNotVerifiedException(id: id, status: DraftStatus.failed);
    }

    // 3.6) 目标锁定：候选书源不得把目标改到其他地址，也不得占用其他正式书源的
    // 内部键（新建书源场景），否则拒绝提交并置 failed，正式库零改动。
    Future<Never> rejectDraft(DraftConflictKind kind, String message) async {
      final now = DateTime.now();
      final next = _cloneMap();
      next[id] = draft.copyWith(
        status: DraftStatus.failed,
        applied: false,
        lastError: message,
        updatedAt: now,
      );
      await _commit(next);
      throw DraftConflictException(
        kind: kind,
        bookSourceUrl: draft.bookSourceUrl,
        message: message,
      );
    }

    if (draft.operation == DraftOperation.upsert) {
      final candidate = draft.candidate!;
      if (candidate.bookSourceUrl.trim() != draft.bookSourceUrl) {
        await rejectDraft(
          DraftConflictKind.targetChanged,
          '草案候选地址（${candidate.bookSourceUrl}）与草案目标地址'
          '（${draft.bookSourceUrl}）不一致，拒绝写入正式库；请重新创建草案',
        );
      }
      if (matches.isEmpty) {
        final occupied = await _repository.getBySourceKey(candidate.sourceKey);
        if (occupied != null &&
            occupied.bookSourceUrl != draft.bookSourceUrl) {
          await rejectDraft(
            DraftConflictKind.sourceKeyCollision,
            '候选书源内部键 ${candidate.sourceKey} 已被其他书源'
            '（${occupied.bookSourceUrl}）占用，拒绝写入以免覆盖其他书源',
          );
        }
      }
    }

    // 4) 自愈规则：
    // 仓库写入成功但草案 applied 落盘失败时，重试 confirm 不能再写库。
    // 可行判定：仓库现状已与候选目标一致（upsert：正式源与候选内容相同；
    // delete：目标书源已不存在），且仓库 revision 只可能是
    //   - 验证时同一 revision（CAS 提交为 no-change，revision 不递增，规范判定
    //     verifiedAgainstRevision == repository.revision），或
    //   - 验证时 revision + 1（本次 CAS 实际写盘后 revision 递增）。
    // 仅当两者同时成立才补记 applied，避免把无关的外部变化误判为已应用。
    final appliedInRepo = await _isAlreadyAppliedInRepository(draft);
    final couldBeSelfHeal =
        verifiedAgainst == repoRevision || repoRevision == verifiedAgainst + 1;
    if (appliedInRepo && couldBeSelfHeal) {
      final now = DateTime.now();
      final next = _cloneMap();
      final healed = draft.copyWith(
        applied: true,
        status: DraftStatus.applied,
        lastError: null,
        updatedAt: now,
      );
      next[id] = healed;
      await _commit(next);
      return DraftConfirmResult(
        applied: true,
        alreadyApplied: true,
        repositoryRevision: repoRevision,
        message: '检测到仓库已应用该草案，已补记确认状态',
      );
    }
    // 5) 正式库自验证后已变化且现状与候选不一致 → 置 stale，要求重新验证。
    if (verifiedAgainst != repoRevision) {
      final now = DateTime.now();
      final next = _cloneMap();
      next[id] = draft.copyWith(
        status: DraftStatus.stale,
        applied: false,
        lastError:
            '书源仓库已变化（验证时 revision=$verifiedAgainst，当前 revision=$repoRevision），请重新验证',
        updatedAt: now,
      );
      await _commit(next);
      throw DraftStaleException(
        id: id,
        verifiedAgainstRevision: verifiedAgainst,
        currentRepositoryRevision: repoRevision,
      );
    }

    // 6) 条件提交：以验证时的仓库 revision 作为 CAS 依据。
    // 唯一目标（含仅剩同址非 URL 内部键的 B）按该条目的 sourceKey 精确提交，
    // 避免候选丢失内部键后覆盖 URL 主条目或制造同名副本。
    final targetKey = matches.isEmpty ? null : matches.single.sourceKey;
    try {
      if (draft.operation == DraftOperation.upsert) {
        final candidate = draft.candidate!;
        final source = targetKey == null || targetKey == candidate.sourceKey
            ? candidate
            : candidate.copyWith(sourceKey: targetKey);
        await _repository.commitConditional(
          expectedRevision: verifiedAgainst,
          upserts: <BookSource>[source],
        );
      } else {
        await _repository.deleteBySourceKeyConditional(
          targetKey ?? draft.bookSourceUrl,
          expectedRevision: verifiedAgainst,
        );
      }
    } on BookSourceConflictException catch (error) {
      // 仓库 CAS 冲突（含 BookSourceRevisionConflictException）：置 stale 并原样传播。
      final now = DateTime.now();
      final next = _cloneMap();
      next[id] = draft.copyWith(
        status: DraftStatus.stale,
        applied: false,
        lastError: '书源仓库版本冲突: ${error.message}',
        updatedAt: now,
      );
      await _commit(next);
      rethrow;
    }

    // 7) 仓库写成功才算确认：持久化 applied 标记。
    // 若此步失败，草案仍未 applied；重试 confirm 会命中第 4 步自愈分支，避免二次写库。
    final appliedRevision = _repository.revision;
    final now = DateTime.now();
    final next = _cloneMap();
    final appliedDraft = draft.copyWith(
      applied: true,
      status: DraftStatus.applied,
      lastError: null,
      updatedAt: now,
    );
    next[id] = appliedDraft;
    await _commit(next);
    return DraftConfirmResult(
      applied: true,
      alreadyApplied: false,
      repositoryRevision: appliedRevision,
      message: draft.operation == DraftOperation.delete ? '已确认删除书源' : '已确认保存书源',
    );
  });

  /// 取消（删除）草案；已应用的草案不可取消；不存在时幂等。
  Future<void> cancel(String id) => _serialized(() async {
    _ensureOpen();
    final draft = _drafts[id];
    if (draft == null) return;
    if (draft.applied) {
      throw StateError('已应用的草案不可取消: $id');
    }
    final next = _cloneMap()..remove(id);
    await _commit(next);
  });

  // ---------------------------------------------------------------------------
  // 生命周期
  // ---------------------------------------------------------------------------

  /// 将当前内存状态落盘（envelope revision 递增）。
  Future<void> flush() => _serialized(() async {
    _ensureOpen();
    final nextRevision = _envelopeRevision + 1;
    await _store.write(_envelope(_drafts, nextRevision));
    _envelopeRevision = nextRevision;
  });

  /// 关闭服务：先 flush 再标记关闭；flush 失败时错误上抛且保持打开状态。
  Future<void> close() async {
    await flush();
    _closed = true;
  }

  // ---------------------------------------------------------------------------
  // 内部工具
  // ---------------------------------------------------------------------------

  /// 串行化执行：前一个操作（含失败）结束后才启动下一个。
  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  void _ensureOpen() {
    if (_closed) {
      throw StateError('SourceDraftService 已关闭');
    }
  }

  Future<void> _commit(Map<String, SourceDraft> next) async {
    final nextRevision = _envelopeRevision + 1;
    await _store.write(_envelope(next, nextRevision));
    // 整体替换引用（不就地修改），保证只读快照不会观察到半更新状态。
    _drafts = Map<String, SourceDraft>.of(next);
    _envelopeRevision = nextRevision;
  }

  static Map<String, dynamic> _envelope(
    Map<String, SourceDraft> drafts,
    int revision,
  ) => <String, dynamic>{
    'schemaVersion': schemaVersion,
    'revision': revision,
    'drafts': <Map<String, dynamic>>[
      for (final draft in drafts.values) draft.toJson(),
    ],
  };

  Map<String, SourceDraft> _cloneMap() =>
      Map<String, SourceDraft>.from(_drafts);

  /// 正式库中 bookSourceUrl 与 [url] 完全相同的全部书源（同址异名可能有多个）。
  Future<List<BookSource>> _sourcesByUrl(String url) async {
    final all = await _repository.getAll();
    return <BookSource>[
      for (final source in all)
        if (source.bookSourceUrl == url) source,
    ];
  }

  /// 同址多条歧义时的失败草案状态（upsert 与 delete 共用）。
  SourceDraft _ambiguousFailure(SourceDraft draft, DateTime now) {
    return draft.copyWith(
      status: DraftStatus.failed,
      verification: CandidateVerification(
        verified: false,
        stages: <VerificationStage>[
          VerificationStage(
            stage: draft.operation == DraftOperation.delete
                ? 'delete'
                : 'bookSourceUrl',
            ok: false,
            message: ambiguousSourceMessage,
          ),
        ],
        checkedAt: now,
      ),
      verifiedAgainstRevision: null,
      lastError: ambiguousSourceMessage,
      updatedAt: now,
    );
  }

  SourceDraft? _findByUrl(Map<String, SourceDraft> drafts, String url) {
    for (final draft in drafts.values) {
      if (draft.bookSourceUrl == url) return draft;
    }
    return null;
  }

  /// 创建阶段的目标锁定：正式库同址多条时无法确定唯一目标，直接拒绝。
  Future<void> _ensureUniqueFormalTarget(String url) async {
    final matches = await _sourcesByUrl(url);
    if (matches.length > 1) {
      throw DraftConflictException(
        kind: DraftConflictKind.ambiguousSource,
        bookSourceUrl: url,
        message: ambiguousSourceMessage,
      );
    }
  }

  /// 拒绝「其他未完成草案」占用同一目标：除 [exceptId] 外，任何未应用（非 applied）
  /// 的草案若指向同一目标地址，或（提供 [targetSourceKey] 时）候选内部键 /
  /// 目标地址等于该正式书源内部键，都视为冲突。
  void _ensureNoOtherPendingDraft(
    Map<String, SourceDraft> drafts, {
    required String url,
    String? exceptId,
    String? targetSourceKey,
  }) {
    for (final draft in drafts.values) {
      if (draft.id == exceptId) continue;
      if (draft.applied || draft.status == DraftStatus.applied) continue;
      final sameUrl = draft.bookSourceUrl == url;
      final sameKey =
          targetSourceKey != null &&
          (draft.candidate?.sourceKey == targetSourceKey ||
              draft.bookSourceUrl == targetSourceKey);
      if (!sameUrl && !sameKey) continue;
      throw DraftConflictException(
        kind: DraftConflictKind.pendingDraftConflict,
        bookSourceUrl: url,
        conflictingDraftId: draft.id,
        message:
            '同一书源目标已被其他未完成草案占用（草案 ${draft.id}，操作='
            '${draft.operation.name}，状态=${draft.status.name}）；请先确认或取消该草案',
      );
    }
  }

  String _nextId(Map<String, SourceDraft> drafts) {
    while (true) {
      final id = 'draft-${DateTime.now().microsecondsSinceEpoch}-${++_idSeq}';
      if (!drafts.containsKey(id)) return id;
    }
  }

  Future<bool> _isAlreadyAppliedInRepository(SourceDraft draft) async {
    final current = await _repository.getByUrl(draft.bookSourceUrl);
    if (draft.operation == DraftOperation.delete) {
      return current == null;
    }
    final candidate = draft.candidate;
    if (current == null || candidate == null) return false;
    return jsonEncode(current.toJson()) == jsonEncode(candidate.toJson());
  }

  static BookSource _cloneSource(BookSource source) {
    final decoded = jsonDecode(jsonEncode(source.toJson()));
    return BookSource.fromJson(Map<String, dynamic>.from(decoded as Map));
  }

  static SourceDraft _copyDraft(SourceDraft draft) {
    final decoded = jsonDecode(jsonEncode(draft.toJson()));
    return SourceDraft.fromJson(Map<String, dynamic>.from(decoded as Map));
  }
}

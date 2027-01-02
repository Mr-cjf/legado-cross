import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/app_update/app_update_models.dart';

final String _sha = List<String>.filled(64, 'a').join();
final Uri _assetUrl = Uri.parse(
  'https://github.com/Mr-cjf/legado-cross/releases/download/v1.1.0/legado-cross-android.apk',
);

AppRelease _release({AppReleaseNotes? notes}) => AppRelease(
  version: const AppVersion('1.1.0', 46),
  tag: 'v1.1.0',
  url: _assetUrl,
  sizeBytes: 100,
  sha256: _sha,
  notes: notes,
);

String _repeat(String unit, int count) =>
    List<String>.filled(count, unit).join();

void main() {
  group('AppReleaseNotes.tryParseBody 解析', () {
    test('三级小节：亮点 / 更新内容 / 修复', () {
      const body = '''
<!-- legado-cross-version: 1.0.44+46 -->

# 映想 1.0.44

本版由自动发布流程创建。

## 本版更新

### 亮点

- 更新页一眼看清本版变化
* 下载更稳
- 更新页一眼看清本版变化

### 更新内容

- feat: 新增更新说明解析
1. 第二条
2) 第三条
3、第四条

### 修复

- 修复更新页空白

### 其他

- 不应出现

## 下载资产

| 资产 | 说明 |
| --- | --- |
| `legado-cross-android.apk` | Android |
- 表格节的列表不应出现

## 安装提示

- 也不应出现
''';
      final notes = AppReleaseNotes.tryParseBody(body);
      expect(notes, isNotNull);
      expect(notes!.highlights, ['更新页一眼看清本版变化', '下载更稳']);
      expect(notes.updates, ['feat: 新增更新说明解析', '第二条', '第三条', '第四条']);
      expect(notes.fixes, ['修复更新页空白']);
      expect(notes.changes, ['feat: 新增更新说明解析', '第二条', '第三条', '第四条', '修复更新页空白']);
      expect(notes.isNotEmpty, isTrue);
      expect(notes.isEmpty, isFalse);
    });

    test('旧格式回退：无三级小节时条目全部归入更新内容', () {
      const body = '''
## 本版更新

- 旧的更新条目一
* 旧的更新条目二
1. 旧的更新条目三

## 已知限制

- 不属于本版更新
''';
      final notes = AppReleaseNotes.tryParseBody(body)!;
      expect(notes.updates, ['旧的更新条目一', '旧的更新条目二', '旧的更新条目三']);
      expect(notes.highlights, isEmpty);
      expect(notes.fixes, isEmpty);
    });

    test('无亮点小节时 highlights 为空', () {
      const body = '''
## 本版更新

### 更新内容

- 仅更新内容

### 修复

- 仅修复
''';
      final notes = AppReleaseNotes.tryParseBody(body)!;
      expect(notes.highlights, isEmpty);
      expect(notes.updates, ['仅更新内容']);
      expect(notes.fixes, ['仅修复']);
    });

    test('空白与不含本版更新的 body 返回 null', () {
      expect(AppReleaseNotes.tryParseBody(''), isNull);
      expect(AppReleaseNotes.tryParseBody('  \n\n\t\n'), isNull);
      expect(
        AppReleaseNotes.tryParseBody('# 映想 1.0.44\n\n## 下载资产\n\n- 条目'),
        isNull,
      );
      expect(AppReleaseNotes.tryParseBody('## 本版更新\n\n本版没有列表条目。'), isNull);
      expect(AppReleaseNotes.tryParseBody('## 本版更新\n\n### 亮点\n\n无条目'), isNull);
    });

    test('宽松格式：CRLF、缩进、空行、尾随空格、标题尾部井号', () {
      const body =
          '## 本版更新  \r\n\r\n'
          '  ### 亮点 ###  \r\n\r\n'
          '  -   亮点带缩进   \r\n'
          '\t* 星号条目\t\r\n'
          '- 条目   \r\n'
          '-\r\n'
          '-   \r\n'
          '  ### 更新内容\r\n\r\n'
          '  1. 数字点号条目\r\n'
          '  2) 数字括号条目\r\n'
          '  3、数字顿号条目\r\n'
          '\r\n'
          '普通段落不被收录，只有列表项才收录\r\n';
      final notes = AppReleaseNotes.tryParseBody(body)!;
      expect(notes.highlights, ['亮点带缩进', '星号条目', '条目']);
      expect(notes.updates, ['数字点号条目', '数字括号条目', '数字顿号条目']);
      expect(notes.fixes, isEmpty);
    });

    test('忽略注释、表格与纯链接行', () {
      const body = '''
## 本版更新

### 更新内容

- 正常条目
这是一段说明文字
| 表格 | 列 |
| --- | --- |
[链接文字](https://example.com)
https://example.com
- [纯链接](https://example.com)
- https://example.com
- | 表格形式 |
- ![图片](https://example.com/a.png)
<!-- 单行注释 -->
<!--
- 多行注释内的条目
-->
- 另一条
''';
      final notes = AppReleaseNotes.tryParseBody(body)!;
      expect(notes.updates, ['正常条目', '另一条']);
    });

    test('去重且每组最多 5 条', () {
      const body = '''
## 本版更新

### 更新内容

- 条目A
- 条目A
- 条目B
- 条目C
- 条目D
- 条目E
- 条目F
- 条目G

### 修复

- 修复1
- 修复2
- 修复3
- 修复4
- 修复5
- 修复6
''';
      final notes = AppReleaseNotes.tryParseBody(body)!;
      expect(notes.updates, ['条目A', '条目B', '条目C', '条目D', '条目E']);
      expect(notes.fixes, ['修复1', '修复2', '修复3', '修复4', '修复5']);
    });

    test('单条超过 120 字截断并附省略号', () {
      final long = _repeat('长', 130);
      final body = '## 本版更新\n\n### 更新内容\n\n- $long\n';
      final notes = AppReleaseNotes.tryParseBody(body)!;
      final item = notes.updates.single;
      expect(item.runes.length, appReleaseNotesMaxItemLength);
      expect(item, '${_repeat('长', 119)}…');
    });

    test('单条恰好 120 字不截断', () {
      final exact = _repeat('短', 120);
      final notes = AppReleaseNotes.tryParseBody(
        '## 本版更新\n\n### 修复\n\n- $exact\n',
      )!;
      expect(notes.fixes.single, exact);
    });

    test('兼容旧契约：顶级「## 亮点」小节归入 highlights', () {
      const body = '''
## 亮点

- 价值点一
- 价值点二

## 本版更新

- 更新一

## 下载资产

- 忽略
''';
      final notes = AppReleaseNotes.tryParseBody(body)!;
      expect(notes.highlights, ['价值点一', '价值点二']);
      expect(notes.updates, ['更新一']);
    });

    test('三级小节顺序无关，且其他三级小节被忽略', () {
      const body = '''
## 本版更新

### 修复

- 修复一

### 附加说明

- 不应出现

### 亮点

- 亮点一

### 更新内容

- 更新一
''';
      final notes = AppReleaseNotes.tryParseBody(body)!;
      expect(notes.fixes, ['修复一']);
      expect(notes.highlights, ['亮点一']);
      expect(notes.updates, ['更新一']);
    });

    test('同一标题重复出现时合并去重', () {
      const body = '''
## 本版更新

### 亮点

- 亮点一

### 更新内容

- 更新一

### 亮点

- 亮点一
- 亮点二
''';
      final notes = AppReleaseNotes.tryParseBody(body)!;
      expect(notes.highlights, ['亮点一', '亮点二']);
      expect(notes.updates, ['更新一']);
    });

    test('解析结果列表不可修改', () {
      final notes = AppReleaseNotes.tryParseBody('## 本版更新\n\n- 条目\n')!;
      expect(() => notes.updates.add('x'), throwsUnsupportedError);
    });
  });

  group('AppReleaseNotes 相等性', () {
    test('三组内容相同即相等且 hashCode 一致', () {
      const a = AppReleaseNotes(
        highlights: ['h'],
        updates: ['u'],
        fixes: ['f'],
      );
      final b = AppReleaseNotes(
        highlights: ['h'],
        updates: ['u'],
        fixes: ['f'],
      );
      expect(a, equals(b));
      expect(a.hashCode, b.hashCode);
      expect(a.changes, ['u', 'f']);
      expect(a.isNotEmpty, isTrue);
      expect(const AppReleaseNotes().isEmpty, isTrue);
      expect(const AppReleaseNotes().changes, isEmpty);
    });

    test('任一组不同则不相等', () {
      const base = AppReleaseNotes(
        highlights: ['h'],
        updates: ['u'],
        fixes: ['f'],
      );
      expect(
        base,
        isNot(
          const AppReleaseNotes(
            highlights: ['x'],
            updates: ['u'],
            fixes: ['f'],
          ),
        ),
      );
      expect(
        base,
        isNot(
          const AppReleaseNotes(
            highlights: ['h'],
            updates: ['x'],
            fixes: ['f'],
          ),
        ),
      );
      expect(
        base,
        isNot(
          const AppReleaseNotes(
            highlights: ['h'],
            updates: ['u'],
            fixes: ['x'],
          ),
        ),
      );
      expect(
        base,
        isNot(const AppReleaseNotes(highlights: ['h'], updates: ['u'])),
      );
    });
  });

  group('AppRelease notes 字段', () {
    test('不传 notes 保持旧构造兼容且字段为空', () {
      final release = _release();
      expect(release.notes, isNull);
      expect(release.highlights, isEmpty);
      expect(release.changes, isEmpty);
      expect(release.hasDownloadAsset, isTrue);
    });

    test('相等性与 hashCode 包含 notes', () {
      final base = _release(notes: const AppReleaseNotes(highlights: ['h']));
      final same = _release(notes: const AppReleaseNotes(highlights: ['h']));
      final different = _release(
        notes: const AppReleaseNotes(highlights: ['x']),
      );
      expect(base, equals(same));
      expect(base.hashCode, same.hashCode);
      expect(base, isNot(equals(different)));
      expect(_release(), isNot(equals(base)));
      expect(base.highlights, ['h']);
      expect(base.changes, isEmpty);
      final updated = _release(
        notes: const AppReleaseNotes(updates: ['u'], fixes: ['f']),
      );
      expect(updated.changes, ['u', 'f']);
    });

    test('外链型发行可携带 notes', () {
      final release = AppRelease.externalReleasePage(
        version: const AppVersion('1.1.0', 2),
        tag: 'preview-abcdef0',
        notes: const AppReleaseNotes(highlights: ['亮点']),
      );
      expect(release.hasDownloadAsset, isFalse);
      expect(release.highlights, ['亮点']);
      expect(release.notes, const AppReleaseNotes(highlights: ['亮点']));
    });
  });
}

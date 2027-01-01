# 真实联网验收 harness

把「真实书源端到端可用性」固化为一条可重复执行的命令与一组可判定的断言，
避免每次靠手工跑临时脚本判断优化是否生效。

## 用途

对一份**真实书源 JSON** 跑完整链路，并在每一步断言解析结果的数量下限：

```
explore（分类）
  → 选一个漫画分类（标题含「秘密教学」优先，其次首个 /so/comic/ 链接，再退化为首个可用链接）
  → exploreBooks（该分类第 1 页书单）
  → search（默认关键词「绿帽」，可用 --keyword 改）
  → bookInfo（详情：name / coverUrl 非空）
  → toc（目录）
  → content（正文，要求识别出图片块）
```

每步都带**重试与耗时统计**：网络类错误（Socket/TLS/HTTP、连接被重置、
`Failed host lookup`、超时、`ParserException(kind=http)`、exploreUrl 动态脚本
把宿主异常吞成 `[object Object]` 的情况）按指数退避重试，默认最多 10 次尝试、
单次 90s 超时；非网络错误立即停止重试。每步输出 `attempts` 与 `durationMs`。

## 断言阈值

| 步骤 | 断言 |
| --- | --- |
| explore | 分类数 ≥ 55 |
| exploreBooks | 书单条数 ≥ 1 |
| search | 搜索结果条数 ≥ 30 |
| bookInfo | `name` 与 `coverUrl` 非空 |
| toc | 章节数 ≥ 100 |
| content | `imageBlocks > 0` |

阈值与 `run.dart` 顶部的 `kMin*` 常量一一对应；`content` 最多依次尝试前 3 章，
取首个产生图片块的结果。

## 真实书源不入库

书源 JSON **只由运行时提供**，不写入仓库：

- `--source <path>` 显式指定；或
- 环境变量 `LEGADO_ACCEPTANCE_SOURCE=<path>`。

两者都没有时脚本以退出码 1 退出，并在摘要里写明原因。
JS 缓存与书源变量默认落在系统临时目录下的 `legado_acceptance_data/`
（可用 `--data-dir` 改），同样不写仓库。

## 用法

> **测试代码已按用户要求删除（2027-01-02）**：`apps/reader/test` 不再存在，`flutter test` 形态的 `test/live_acceptance/live_acceptance_test.dart` 已删除，「方式 A」仅作历史记录；现行可用方式是「方式 B：命令行 harness」。

### 方式 A：flutter test（测试代码已删除，历史记录）

原测试入口 `test/live_acceptance/live_acceptance_test.dart`（已删除），默认**跳过**，
只有同时设置门控与书源路径才会真正联网：

```bash
cd apps/reader
LEGADO_LIVE_ACCEPTANCE=1 LEGADO_ACCEPTANCE_SOURCE=/tmp/icu-source.json \
  flutter test test/live_acceptance/live_acceptance_test.dart
```

- `LEGADO_LIVE_ACCEPTANCE=1`：门控；不设则用例跳过（默认 `flutter test` 不联网）。
- `LEGADO_ACCEPTANCE_SOURCE=<path>`：书源 JSON 路径，不入库。
- 摘要写到系统临时目录 `legado_live_acceptance.json`。
- 每条阈值各有一条 `expect`，失败时直接看出是哪条断言没过。

### 方式 B：命令行 harness（现行方式）

```bash
# 环境变量方式
LEGADO_ACCEPTANCE_SOURCE=/tmp/icu-source.json \
  dart run tool/live_acceptance/run.dart --out /tmp/live_acceptance.json

# 显式 --source，并换关键词
dart run tool/live_acceptance/run.dart \
  --source /tmp/icu-source.json --keyword 绿帽 --out /tmp/live_acceptance.json

# 只看帮助
dart run tool/live_acceptance/run.dart --help
```

在 `apps/reader` 目录下执行；该包已存在 `.dart_tool/package_config.json`
时无需额外 `pub get`。**本仓库环境里 `dart` 不在 PATH 上**（`which dart`
无输出），要用 Flutter SDK 自带的 dart 或直接改用方式 A：

```bash
# 有 Flutter SDK 时可用它自带的 dart
/tmp/flutter-run/bin/dart run tool/live_acceptance/run.dart --help
# 或 flutter pub run
flutter pub run tool/live_acceptance/run.dart --help
```

### 选项

| 选项 | 说明 | 默认 |
| --- | --- | --- |
| `--source <path>` | 书源 JSON 路径 | 环境变量 `LEGADO_ACCEPTANCE_SOURCE` |
| `--keyword <word>` | 搜索关键词 | `绿帽` |
| `--out <path>` | JSON 摘要输出文件 | 打印到 stdout |
| `--data-dir <dir>` | JS 缓存与变量目录 | 系统临时目录下 `legado_acceptance_data` |
| `--max-attempts <n>` | 每步总尝试次数（含首次） | `10` |
| `--timeout-ms <n>` | 单次尝试超时 | `90000` |
| `--record <fixture>` | 录制：真实联网跑一遍，把每个 URL 的响应写入 fixture | — |
| `--replay <fixture>` | 回放：用 fixture 离线跑同一套断言，**不联网** | — |
| `--help` | 打印用法 | — |

`--record` 与 `--replay` 互斥，同时指定会以 `FormatException` 报错。

## record / replay（离线回放）

同一套断言既能对着真实站点跑，也能对着**响应快照**离线跑，便于复现与回归：

```bash
cd apps/reader

# 1) 录制：真实联网，把每个 URL 的响应写成 fixture（落盘前已脱敏）
/tmp/flutter-run/bin/dart run tool/live_acceptance/run.dart \
  --source /tmp/icu-source.json --record /tmp/icu-fixture.json

# 2) 回放：完全不联网，用同一份 fixture 跑同一套断言
/tmp/flutter-run/bin/dart run tool/live_acceptance/run.dart \
  --source /tmp/icu-source.json --replay /tmp/icu-fixture.json
```

实现位于 `tool/live_acceptance/replay.dart`：

- `ReplaySourceHttpClient`：实现 `SourceHttpClient`，按 URL 从 fixture 取响应。
  未命中 URL 抛 `ReplayMissException`（消息含 URL 与 fixture 条目数），
  不会静默返回空响应，也不会被当作可重试的网络错误（重试无法自愈）。
- `RecordingSourceHttpClient`：包装真实客户端，记录每个 URL 的响应并
  **脱敏**——移除 `set-cookie` / `cookie` / `authorization` 等敏感响应头，
  由 `toFixtureJson()` / `writeFixture(path)` 落盘。
- fixture 结构：`{ "<url>": {statusCode, headers, body, contentType?, charset?,
  finalUrl?}, "_meta": {...} }`；`_` 开头的顶层键是元数据，加载时忽略。

回放模式的摘要里会额外给出 `values.mode`（`replay` / `record` / `live`）、
`replayFixture`、`replayEntryCount`、`replayRequests`，以及未命中时的
`replayMissedUrls`；录制模式给出 `recordFixture` 与 `recordedEntries`。

> fixture 是**真实站点响应快照**：不入库，且会随站点改版过期（页面改版后
> 回放会失败或数值漂移），只用于本地 / CI 临时复现与回归对比。离线测试
> `test/live_acceptance/live_acceptance_replay_test.dart` 用的是合成 HTML，
> 不联网、不入库任何真实抓取内容。

## 输出格式

`--out` 文件或 stdout 收到一份 JSON 摘要，过程日志一律走 stderr：

```json
{
  "ok": true,
  "startedAt": "…",
  "finishedAt": "…",
  "durationMs": 12345,
  "keyword": "绿帽",
  "sourcePath": "/tmp/icu-source.json",
  "thresholds": { "categories": ">= 55", "…": "…" },
  "values": {
    "sourceName": "…", "exploreCategories": 60, "exploreBooks": 20,
    "searchResults": 40, "bookInfoName": "…", "bookInfoCoverUrl": "…",
    "tocChapters": 120, "contentImageBlocks": 18
  },
  "steps": [
    { "step": "explore", "ok": true, "attempts": 1, "durationMs": 812,
      "detail": "分类总数 60（阈值 ≥55），链接分类 40", "values": { … } }
  ],
  "failures": []
}
```

- `ok`：全部步骤 `ok` 且 `failures` 为空时为 `true`，进程退出码 0；否则退出码 1。
- `steps[]`：`step` / `ok` / `attempts` / `durationMs` / `detail`，失败时附 `error`。
- 失败原因写进 `failures[]`（如 `toc 章节数 12 < 100`），便于直接定位是哪条断言没过。

## 站点网络波动

目标站点对同域新连接常见 `Connection reset by peer`，单步重试到成功属于正常现象；
因此**不要因为某步 attempts > 1 就判定回归**，以最终 `ok` 与数值为准。
反之，若某步 attempts 已达上限仍失败，先重跑一次再判断是否为站点波动。
建议把默认 `--max-attempts 10` 保留在 CI/本地验收里。

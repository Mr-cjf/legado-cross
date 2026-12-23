# Wave 5 L1 离线闭环验证证据

- 日期：2026-12-23
- 环境：Windows（win32）、Flutter 3.50.1（`<USER_HOME>\sdk\flutter-3.50.1\bin\flutter.bat`）、Dart 3.14.0
- 测试文件：`apps/reader/test/integration/agent_loopback_test.dart`（离线回环夹具 `test/fixtures/agent_loopback/loopback_site.dart`，不访问外部网络）

## 运行命令

在 `apps/reader` 目录执行：

```powershell
flutter test test/integration --reporter expanded
flutter test
flutter analyze
```

## 结果

| 项目 | 结果 |
| --- | --- |
| `flutter test test/integration` | **8/8 通过**（`00:01 +8: All tests passed!`，总耗时约 1 秒） |
| 全量 `flutter test` | **672/672 通过**（`00:31 +672: All tests passed!`） |
| `flutter analyze` | `No issues found!` |

## 用例明细（L1-01 ~ L1-08）

| 用例 | 断言要点 | 耗时 |
| --- | --- | --- |
| L1-01 草案确认后跨进程重启持久化（含 upsert 与 delete） | `confirmDraft` 写入正式库；重建 `AppRuntime` 后 upsert 保留、delete 生效；草案 `applied` 且不可再验证 | < 1s |
| L1-02 主文件损坏且有有效备份时恢复并继续写入 | 主书源文件损坏 + 有效备份 → 启动恢复备份；随后写入新书源不丢失 | < 1s |
| L1-03 Cookie 经 MCP 写入后重启保留，clear 后清空 | `set_cookie` 落盘；重启后 `get_cookies` 仍可读；`clear_cookies` 后为空 | < 1s |
| L1-04 默认不监听；启用后 token/Host/Origin 门禁；MCP token 轮换 | 总开关关闭不监听端口；开启后缺/错 token 401、非回环 Host/Origin 403；轮换后旧 token 失效、新 token 生效 | < 1s |
| L1-05 MCP 协议兼容（版本回落 / 工具清单 / 方法语义） | `server/discover` 返回 -32601 后回落 legacy `initialize`；`tools/list` 15 工具；未知方法/参数错误语义；`GET /mcp` 405 | < 1s |
| L1-06 草案隔离、验证门禁、过期与 applied 语义 | 未验证草案不可确认；同 URL 覆盖递增 revision；applied 不可重验/取消；stale/过期语义 | < 1s |
| L1-07 完整修复闭环（错误源 → 修订 → 确认 → 解析 → 重启） | 破碎书源 `debug_source` 失败 → `save_source` 修订 → 验证通过 → 确认 → 搜索/目录/正文解析 → 重启后持久化 | < 1s |
| L1-08 调试 WebSocket 兼容（鉴权 / bookSourceDebug / searchBook） | 子协议 `legado, legado.token.<b64url>` 握手；缺/错 token 403；`/bookSourceDebug` 首条消息与终态日志关闭；`/searchBook` 返回结果数组 | < 1s |

> 说明：`--reporter expanded` 的单用例时间戳均为 `00:00`–`00:01`，故按"单用例 < 1s、合计约 1s"记录。

## 结论

**L1 已验证**：离线回环集成测试 8/8 通过，全量 672 测试通过，静态分析 0 问题。覆盖草案生命周期、持久化/备份恢复、Cookie、鉴权门禁与 token 轮换、MCP 协议兼容、调试 WebSocket 兼容与完整修复闭环。

> 真实 dsh Agent 的 L2 验证见 `docs/evidence/wave-5/l2-dsh-web.md`。

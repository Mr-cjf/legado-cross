# ip-dialer-budget-flaky：修复 IP 拨号预算用例时间敏感失败

| 字段 | 内容 |
| --- | --- |
| 需求标识 | ip-dialer-budget-flaky |
| 需求名称 | 修复 IP 拨号预算用例时间敏感失败 |
| 绑定功能分支 | `fix/ip-dialer-budget-flaky` |
| 目标合并分支 | `main` |
| 需求状态 | 待验收 |
| 创建日期 | 2027-01-02 |
| 更新日期 | 2027-01-02 |

## 背景与目标

`main`（head `9a43e2e`，版本 `1.0.31+32`）在自动化构建 run `53166412637` 的「单元测试分片 1」中失败：

- 用例：`apps/reader/test/core/engine/dart_io_source_http_client_retry_test.dart:294`
  「IpConnectionDialer 轮换与预算 截止时间耗尽后不再继续拨号」；
- 失败断言：`Expected ['93.184.216.34'] Actual []`；
- 该用例由更早提交 `cd651fd` 引入，与本轮 PR #88（`feat/platform-capability-p0`）无关。

根因：`IpConnectionDialer.connect` 在循环开头（`apps/reader/lib/core/engine/dart_io_source_http_client.dart` 中 `_expired` 预算判定）先检查请求级预算是否耗尽，再决定是否拨号。该用例用 `timeout: 1ms` 与真实 `Stopwatch()..start()` 构造拨号器，只要从 `connect()` 调用到首次 `_expired` 检查之间的调度或垃圾回收延迟超过 1 毫秒，就会在拨号第一个 IP 之前判定「截止时间已耗尽」，`connector.dialed` 为空，用例随机失败。

目标：让「截止时间耗尽后不再继续拨号」用例成为确定性测试，在不改变生产业务语义、不弱化断言意图的前提下消除对 1 毫秒量级真实墙钟的依赖，使 `main` 自动化构建的单元测试分片 1 恢复稳定。

## 交付范围

包含：

- 为 `IpConnectionDialer` 增加可注入的已消耗时间读取器（`elapsedProvider`），默认仍读取既有共享 `clock.elapsed`，生产行为不变；
- 把上述用例改为使用可控时间源：预算耗尽由测试在退避等待回调中显式推进，断言保持「只拨了第一个 IP，后续 IP 不再尝试」；
- 本需求文档及 `docs/versions/README.md` 索引登记。

不包含：

- 不修改退避算法、单 IP 尝试限时、连接尝试统计、亲和排序等其它 `IpConnectionDialer` 行为；
- 不改动其它测试文件与业务功能；
- PR 提交、合并与 CI 结果不在本次本地交付内，由后续流程补充记录。

## 功能与行为

- 生产行为：`IpConnectionDialer` 新增可选构造参数 `elapsedProvider`（`Duration Function()?`）。未传入时，预算判定继续使用与上层共享的真实 `clock.elapsed`，`_remaining` / `_expired` 语义、退避上限、拨号轮换顺序完全一致。
- 测试行为：「截止时间耗尽后不再继续拨号」用例注入可控时间源，初始已消耗时间为 0，超时预算为 10 秒；第一个 IP 拨号失败后，在退避等待回调中把已消耗时间推进到超过预算，拨号器据此判定截止时间耗尽并停止，断言仍精确为 `connector.dialed == ['93.184.216.34']` 且 `connect` 以异常结束。
- 其它同类用例（黑洞 IP 单 IP 尝试限时、取消后不再继续拨号、统计记录等）使用 30 秒或 300 毫秒等更宽裕预算、不依赖毫秒级真实墙钟，逐一核对后未发现同模式的 1ms 级时间敏感断言，保持原样。

## 阶段成果

- 阶段一（本地实现）：`IpConnectionDialer` 时间源注入 + 用例稳健化，`flutter analyze --no-pub` 无 issue，定向测试多次重跑全部通过。
- 阶段二（待办）：提交 PR 到 `main`，PR CI 与合并后 `main` 的「单元测试分片 1」转绿。

## 验收标准

- [ ] `flutter analyze --no-pub` 输出 `No issues found`；
- [ ] `flutter test --no-pub test/core/engine/dart_io_source_http_client_retry_test.dart` 多次重复运行全部通过；
- [ ] 「截止时间耗尽后不再继续拨号」用例在预算耗尽场景下仍断言只拨了第一个 IP，未删除或放宽断言；
- [ ] `IpConnectionDialer` 生产默认行为不变（未注入 `elapsedProvider` 时等价于原实现）；
- [ ] PR 合入 `main` 后，自动化构建的「单元测试分片 1」稳定通过（run `53166412637` 的同一失败不再重现）。

## 依赖与待确认事项

- 无外部依赖；`elapsedProvider` 为可选参数，现有调用点（`DartIoSourceHttpClient` 两处与各测试）不受影响。
- 待确认：PR 创建与合并由后续流程执行，本轮仅本地修复并回报。

## 关联文档

- 失败工作流运行：`53166412637`（main 自动化构建，「单元测试分片 1」）。
- 相关用例文件：`apps/reader/test/core/engine/dart_io_source_http_client_retry_test.dart`。
- 相关实现文件：`apps/reader/lib/core/engine/dart_io_source_http_client.dart`（`IpConnectionDialer`）。
- 上游引入提交：`cd651fd`。

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2027-01-02 | main run `53166412637` 单元测试分片 1 flaky 失败；用户选定方案 A 修复 | 新增需求：修复 `dart_io_source_http_client_retry_test.dart:294` 时间敏感失败 | 仅该用例与 `IpConnectionDialer` 时间源注入 | 本地修复并验证，待提交 PR |

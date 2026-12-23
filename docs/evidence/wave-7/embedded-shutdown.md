# 内嵌模式关闭后端口重绑独立补验（离线）

- 日期与时间：2026-12-23 22:54:50–22:55:28（本机本地时间，单次运行）
- 平台：Windows 11 x64；内嵌 runtime `0.3.0-rc.2`（distributionVersion `0.3.0rc2`，win/x64）
- 性质：针对**本次独立 AppRuntime 生命周期**的离线复测；不修改既有报告、不重跑真实模型、不宣称恢复了任何历史数据。

## 范围与边界

本次只验证下面这一条新建生命周期：

```
独立临时数据目录 → AppRuntime.create → embedded ready
→ 记录实际 MCP/调试 WS 端口、监听、dsh 进程与占用
→ AgentChatController.stopAndRestart → 再次核对 ready / 端口 / PID
→ 正常 await AppRuntime.close()
→ 用两阶段运行中实际采集的端口全集去重后逐个重新 bind
→ 核对本次启动的 dsh PID 全部退出
```

- 全程**未发送任何 prompt**，未调用真实模型，未访问外网。
- 不等同于：`acceptance-k.md` 中的真实模型历史报告、真实模型回合、Windows GUI 关窗/托盘中退出/强杀/崩溃场景，以及真实用户数据目录。
- 不读取真实模型测试与旧临时产物；只按许可复制既有官方 runtime 缓存文件，并用 manifest 复核。

## 隔离控制

- 一次性隔离根目录：`%TEMP%\legado-wave7\shutdown-probe-20261223`（仅在本次临时使用，结束后清理）。
- runtime 来源：仅复制既有官方缓存 `win-x64\0.3.0-rc.2` 目录下的 runtime 文件到隔离数据目录；不复制任何设置、配置、会话或用户数据。
- 清单复核：入口 exe 大小 `152313344` 字节、SHA-256 与 manifest 一致；companion `rg.exe` SHA-256 一致；payload 各项大小一致。
- 离线/禁用下载回退：启动前先调用 `locator.locate()`；只有返回 `source=downloaded`、`verification=verified` 且可执行文件位于隔离 runtime 目录内才继续，否则立即中止；全程不调用 `installer.install()`。报告结果显示 `downloads` 目录不存在（`downloadsDirExists=false`）、`installerInvoked=false`。
- 环境隔离：`DSH_HOME`、工作区、补丁目录、临时目录均位于隔离根目录内；`DSH_TELEMETRY_MODE=DISABLED`（启动配置由 App 权威设置）；清除父进程代理环境变量；不使用 `LEGADO_DSH_PATH`；不触发依赖解析（`flutter test --no-pub`）。
- 密钥与模型：使用假 API Key；模型 `baseURL` 指向本地回环的临时占位 HTTP 端点（仅回环，不转发、不连接任何外部服务），运行结束时该端点记录到的请求数为 `0`。
- 端口：`McpServerConfig(port: 0)` 与 `DebugWsConfig(port: 0)`，由系统动态分配本地回环端口；未占用 1234/1235/1236 或其他进程端口。
- 其余进程：只检查本次启动记录的 PID，不按进程名清理或终止任何其他进程。

## 方法（匿名化）

一次性临时 Dart/Flutter 测试探针（位于 TEMP，用 `flutter test --no-pub` 直接运行），使用与本地 stub 验收相同的真实 App 接线：`AppRuntime` → `AgentIntegrationController` → `EmbeddedAgentHost/SdkAgentHost` → 真实 `McpServer` 与调试 WebSocket 服务，以及 `AgentChatController`。

步骤：

1. `AppRuntime.create` 后核对 `locate()` 命中隔离副本中的已校验官方 runtime（`downloaded` + `verified`），并复核入口 exe 大小与 SHA-256；不调用安装器。
2. 配置假 API Key 与本地回环占位模型端点；将本地服务配置为 port 0；`setMode(embedded)` 启动真实 dsh runtime。
3. 等待 `AgentHostStarted` 与 `embeddedReady`：
   - 从运行中的 `host.mcpPort` 与 `host.debugWsPort` 读取**实际**端口（要求非 null、且 > 0）；
   - 用系统 TCP 监听表核对两个端口均在 `127.0.0.1` 监听，并记录监听 socket 所属 PID；
   - 检查本次 dsh 进程存活；
   - 在宿主运行期间尝试对这两个实际端口重新 `bind`，预期失败（`SocketException`），以观测占用。
4. 调用 `AgentChatController.stopAndRestart()`，等待新的 `AgentHostStarted`：
   - 核对 `embeddedReady` / host state=`ready`；
   - 记录新的实际 MCP 与调试 WS 端口、新 dsh PID，确认 PID 与阶段 1 不同且旧 PID 已退出；
   - 重复监听与占用观测。
5. 在关闭前保存两阶段实际采集到的端口集合（MCP 与调试 WS 各自记录），然后取消事件订阅、释放 chat/controller，并 `await AppRuntime.close()`；确认内嵌宿主状态为 `closed`。
6. 关闭后：
   - 核对两阶段实际端口均非空且为正数，去重得到端口全集；
   - 通过系统监听表确认这些端口已无监听；
   - 对去重后的每个端口执行真实 `ServerSocket.bind(InternetAddress.loopbackIPv4, port)` 并关闭，要求全部成功（没有把 `bind(0)` 或 `null` 当作通过）；
   - 核对本次启动记录的所有 dsh PID 均已退出。

## 实测证据

### runtime 定位与复核

| 项目 | 实测值 |
| --- | --- |
| source / verification | `downloaded` / `verified` |
| version / distributionVersion | `0.3.0-rc.2` / `0.3.0rc2` |
| executable size | `152313344` 字节（与 manifest entry 一致） |
| executable SHA-256 | `6b8cc6498a7ba84b58d1042754ded337fab176374a2e4a4b6fe49775d38bdc39`（与 manifest entry 一致） |
| downloads 目录 | 不存在（`false`） |
| 是否调用安装器 | 否（`false`） |

### 阶段 1：进入 embedded ready

| 项目 | 实测值 |
| --- | --- |
| `setMode(embedded)` 耗时 | 5451 ms |
| serverName / serverVersion | `deepseek-harness-sdk-runtime` / `0.0.1` |
| controller embeddedReady / hostState | `true` / `ready` |
| dsh PID | `71548`（存活） |
| 实际 MCP 端口 | `61765`（非 null，> 0） |
| 实际调试 WS 端口 | `61766`（非 null，> 0） |
| 端口监听 | 两端口均在 `127.0.0.1` 监听，socket owner PID = 本次探针进程 PID `17760` |
| 运行中尝试重绑 | MCP：失败（被占用）；调试 WS：失败（被占用） |

### 阶段 2：`stopAndRestart` 之后

| 项目 | 实测值 |
| --- | --- |
| `stopAndRestart` 耗时 | 2020 ms |
| controller embeddedReady / hostState | `true` / `ready` |
| dsh PID | 阶段 1 `71548` → 阶段 2 `54456`（已变化；旧 PID 已退出） |
| 实际 MCP 端口 | `61765`（非 null，> 0） |
| 实际调试 WS 端口 | `61766`（非 null，> 0） |
| 端口监听 | 两端口均在 `127.0.0.1` 监听，socket owner PID = `17760` |
| 运行中尝试重绑 | MCP：失败（被占用）；调试 WS：失败（被占用） |
| dsh 进程状态 | PID `54456` 存活 |

说明：`stopAndRestart` 只重启 dsh 宿主进程，不重建本地 `ServiceHost`，因此本次两阶段的本地 MCP 与调试 WS 端口实际值相同；这是运行中采集到的实测值，而非预设或关闭后读取。

### `AppRuntime.close()` 与关闭后重绑

| 项目 | 实测值 |
| --- | --- |
| close 耗时 | 98 ms |
| 关闭后 embedded 宿主状态 | `closed` |
| 两阶段运行中采集的端口 | phase1 MCP `61765` / phase1 调试 WS `61766` / phase2 MCP `61765` / phase2 调试 WS `61766`（全部 > 0） |
| 去重后的端口全集 | `[61765, 61766]`（2 个） |
| 关闭后监听状态 | 两端口均 `listening=false`（无监听） |
| 关闭后重新 bind | `61765`：成功；`61766`：成功（均使用真实端口，非 0/null） |
| 本次 dsh PID 退出情况 | `71548`：GONE；`54456`：GONE；存活列表为空 |
| 占位模型端点请求数 | `0`（全程未发 prompt） |
| 总耗时 | 38884 ms |

## 与历史报告及 Windows GUI 关窗的区别

- **本次独立补验**：在关闭前从运行中的宿主读取两阶段的实际 MCP 端口与调试 WS 端口（均非 null、> 0），关闭 `AppRuntime` 后将去重端口逐个重新 bind 成功，并确认本次 dsh PID 全部退出。该结论只覆盖本次新建隔离环境中的 AppRuntime 正常关闭路径。
- **原真实模型历史报告**：属于另一次运行（真实模型 stub 流程、历史数据目录），其中关闭检查在 close 之后读取端口 getter，不能作为关闭后端口释放的有效证据；本次未修改原报告内容，也不声称恢复或重放了历史数据。
- **Windows GUI 关窗**：本次未测试通过关闭应用窗口、托盘退出、系统关机/注销、强制结束进程或崩溃回收等 GUI/异常生命周期，因此不对这些路径作结论。
- 本次未使用真实模型、真实凭据或真实用户数据目录；未发送任何 prompt。

## 必要测试变化

仅对 `apps/reader/test/integration/embedded_agent_acceptance_test.dart` 的关闭检查做最小修复（其余测试、产品源码、配置未改）：

1. 阶段 1（首次 embedded ready）与阶段 2（`stopAndRestart` 后）都在宿主运行中采集真实调试 WS 端口，并断言非 null、且 > 0；阶段 1 报告记录运行中采集的 `debugWsPort`。
2. 关闭检查不再在 `close()` 之后读取 `host.debugWsPort`（旧逻辑把关闭后的 `null` 当作 `true`），而是使用两阶段运行中采集的 `mcpPort`、`debugWsPort`、`mcpPortAfterRestart`、`debugWsPortAfterRestart` 全集去重后逐个 `_canBind`，全部成功才通过；同时保留 MCP 与调试 WS 各自的断言和报告字段。
3. 报告新增 `observedPorts` 与 `rebindByPort`，如实记录被检查的端口与重绑结果。

验证方式：仅以 `LEGADO_ACCEPTANCE=0` 执行该单文件测试，确认可编译并按默认规则跳过（未触发联网下载、未运行 stub 验收或真实模型流程）；未运行全量测试。

## 限制

- 仅覆盖 Windows x64、官方 runtime `0.3.0-rc.2`、独立临时数据目录下的 AppRuntime 正常 `close()`；不覆盖异常退出/崩溃/强杀、GUI 关窗、其他平台或真实模型回合。
- 离线控制依靠“仅在已校验隔离副本上继续、不调用安装器”的流程约束；未在系统网络层完全封禁网络（模型端点仅回环且请求数为 0）。
- 探针文件与原始报告只存在于一次性 TEMP 目录，不会入库；复现需按本文方法重新创建临时探针并准备隔离 runtime 副本。
- 诊断使用的 PID、端口均为本次运行瞬态值；环境中的 Flutter 工具启动时打印了镜像配置提示，但因为使用 `--no-pub` 且依赖已本地存在，未产生依赖下载。

## 清理情况

- 探针中的本地回环占位模型端点已在 `finally` 中关闭。
- 本次启动的 dsh PID（`71548`、`54456`）均已退出；探针进程正常结束。
- 一次性临时探针目录（含复制到隔离目录的 runtime 副本、探针脚本、临时报告与临时日志）在证据提取并写入本文档后整体删除；未修改用户数据、其他会话目录、配置文件或其他测试。

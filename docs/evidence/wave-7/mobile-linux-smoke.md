# Linux x64 官方 SDK 真实伴侣冒烟（WSL2 普通进程）

- 日期与时间：2026-12-23 23:43:55–23:44:16（本机本地时间；UTC 15:43:55.478–15:44:16.303，单次运行）
- 平台：WSL2 Ubuntu 24.04.4 LTS，x86_64，内核 `6.18.58.1-microsoft-standard-WSL2`；系统 Python `3.12.3`；OpenSSL `3.0.13`
- 性质：**WSL2 内的普通 Linux 本机进程验证，不是 Android，也不是 Termux/PRoot 或模拟器验证**；不改变 Android 路线（`docs/evidence/wave-7/android-probe/report.md`）的任何结论，也不代表 Linux 桌面 GUI/Flutter 构建已验证。
- 结果：**通过**（真实 `scripts/dsh/mobile_bridge.py`、真实 `scripts/dsh/mobile_runtime.py` 与官方 Linux x64 `0.3.0-rc.2` wheel；两轮 launch→initialize→shutdown 成功，私有 patch 清理与进程退出正常）。

## 范围与边界

本次只验证：

```
隔离临时目录 → 官方 PyPI 当前元数据核对 → 校验复用既有临时缓存中的 Linux x64 wheel
→ MobileRuntime.stage / activate / executable（真实脚本）
→ MobileBridge 导入并 prepare（隔离 root、临时空闲回环端口）
→ 标准库 TLS 客户端校验证书指纹 → status
→ launch（唯一 MCP 桩 patch、env={}）→ initialize → shutdown → 断开
→ 检查 patch 清理与子进程退出 → 再次 status → 重新 launch→initialize→shutdown→断开 → 再检查清理
```

- 全程**未发送 prompt**，未调用模型，未配置或读取任何 API Key。
- 未使用端口 `17636`、`1236`、`1235`、`1234`；桥接与 MCP 桩均使用临时空闲回环端口（桥接 `48509`，MCP 桩 `45239`）。
- 未触及既有私有配置、模型目录、用户凭据、模拟器、仓库代码或既有 `legado-wave7` 临时目录中的其它产物；既有 `android-probe` wheel 只读、校验后复制，运行后 sha256 未变。
- 不验证：真实模型会话、真实 MCP 工具调用、登录/配对 UI、升级或回滚、长稳、断线重连恢复会话、Android 内置路线。
- 仓库仅新增本证据文件；未 commit。

## 隔离与环境控制

- 一次性 WSL 临时目录：`/tmp/legado-linux-smoke.Tiups4`（`0700`，结束后清理）；`root`、`root/tls`、`root/tmp`、`root/dsh-home`、`root/workspace` 均为 `0700`，`token`、`tls/key.pem`、`tls/cert.pem` 为 `0600`。
- 驱动进程使用环境变量白名单启动：临时 `HOME=/tmp/legado-linux-smoke.Tiups4/home`，`PYTHONDONTWRITEBYTECODE=1`；未向仓库 `scripts/dsh` 写入 `__pycache__`/`.pyc`。
- 公网仅用于读取官方 PyPI 元数据（`mobile_runtime._fetch_json(PYPI_BASELINE_JSON_URL)`）；本机 WSL 环境访问 PyPI 需经本机回环代理（无凭据），该代理变量仅在驱动进程内用于元数据请求，**未传给 launch 子进程**。
- 运行中读取本次 runtime 子进程 `/proc/<pid>/environ` 核对：
  - `HOME`、`DSH_HOME` 均为 `<隔离 root>/dsh-home`；`TMPDIR=<隔离 root>/tmp`；`DSH_TELEMETRY_MODE=DISABLED`；
  - `keyNamesWithValue=[]`（无 `DEEPSEEK_API_KEY` / `DEEPSEEK_BASE_URL` / `DSH_API_KEY`）；其它非白名单环境变量数量为 `0`；
  - `cwd=<隔离 root>/workspace`；
  - argv：`deepseek-harness-sdk-runtime-linux-x64 --profile sdk --patch <隔离 root>/tmp/patch-*.yml`。
- 配对码与 token 仅在进程内使用，不打印、不写入文件或本证据；表中只记录长度与“hidden”。证书只记录指纹校验结果（sha256(DER) 与 prepare 产生的配对码中 pin 一致），不记录其值。
- launch 请求带 `env:{}`，未提供任何密钥/代理；patch 中的 `X-Legado-Token` 为本地桩占位值（非真实凭据），MCP 地址仅指向 `http://127.0.0.1:45239/mcp` 的临时测试 HTTP 桩。

## 方法

1. 处理 `scripts/dsh` 以 `sys.dont_write_bytecode=True` + `PYTHONDONTWRITEBYTECODE=1` 导入真实模块 `mobile_runtime` 与 `mobile_bridge`（不修改脚本）。
2. 用真实 `_fetch_json(PYPI_BASELINE_JSON_URL)` 拉取官方当前元数据，并用真实 `_baseline_release(meta, "x64")` 校验；记录返回的 version/平台/大小/SHA-256/许可等。
3. 核对 `docs/evidence/wave-7/android-probe` 已知的既有临时缓存 wheel（`%TEMP%\legado-wave7\android-probe\runtime-x86_64.whl`，WSL 经 `/mnt/c` 只读）：确认文件存在、大小与 SHA-256 与当前 PyPI 元数据及脚本 `BASELINE` 完全一致。
4. 由于 `MobileRuntime.stage()` 原生只有 HTTPS 下载路径，本次在驱动进程内存中仅将 `_download_wheel` 替换为“校验缓存 size+sha256 → 复制到 stage 临时目录 → 再校验目标文件 size+sha256”，未命中才回退脚本原始官方下载；`stage()` 的 wheel 条目/解包/RECORD/元数据校验、`activate()` 的 `--version` 探测、`executable()` 的整树校验均执行真实脚本逻辑。实际 `downloadMode=verified-cache-copy`，未重新下载 100MB wheel。
5. 用真实 `MobileBridge(ROOT, runtime, host="127.0.0.1", port=<临时空闲端口>)`，`prepare()` 生成隔离 token/证书；在后台线程 `serve_forever()`；不使用 17636。
6. 用 Python 标准库 `ssl.SSLContext(PROTOCOL_TLS_CLIENT)`（`check_hostname=False`、`verify_mode=CERT_NONE`、最小 TLSv1.2），连接 `127.0.0.1:<bridge port>` 后取 `getpeercert(binary_form=True)`，要求 `sha256(DER) == pairing pin` 才发送任何请求；实测协商 `TLSv1.3`。
7. 发送生产协议 NDJSON：
   - `status`：`{"v":1,"token":<temporary>,"op":"status"}`；
   - `launch`：`{"v":1,"token":<temporary>,"op":"launch","version":"0.3.0-rc.2","patch":<MCP 桩 patch>,"env":{}}`，读回 `{"ok":true}`；
   - `initialize`：在 launch 隧道发送 `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"cwd":"/legado-smoke-sentinel-cwd","provider":"deepseek-official","model":"deepseek-v4-flash"}}`（`cwd` 故意为不存在路径，以验证真实 bridge 将 `initialize.params.cwd` 改写为 workspace；若未改写 runtime 会因 cwd 不存在失败，实测成功）；
   - `shutdown`：`{"jsonrpc":"2.0","id":2,"method":"shutdown"}`，等待 `result:{}` 与隧道 EOF；随后关闭 TLS 连接。
8. 每轮核对：运行中 `root/tmp/patch-*.yml` 数量/权限/大小；断开后 `patch-*.yml` 清零、本次 runtime 进程退出；两轮之间发送 `status`；第二轮重复 `launch→initialize→shutdown→断开`。
9. 临时 MCP 桩（仅本次回环 HTTP）：对 `server/discover` 返回 HTTP 200 + JSON-RPC `-32601`（触发旧流程回退），对 `initialize` 返回协议版本/空 tools 能力，对 `notifications/initialized` 返回 `202`，对 `tools/list` 返回空工具集并带 `Mcp-Session-Id`；记录请求方法与 dummy 头是否匹配，不记录任何真实 token。

## 实测证据

### 官方包元数据与 wheel 校验

| 项目 | 实测值 |
| --- | --- |
| PyPI JSON | `https://pypi.org/pypi/deepseek-harness-runtime-bin/0.3.0rc2/json`（`info.version=0.3.0rc2`、`yanked=false`、`license_expression=MIT`、`requires_python=>=3.10`） |
| distributionVersion / runtimeVersion | `0.3.0rc2` / `0.3.0-rc.2` |
| wheel 文件名 | `deepseek_harness_runtime_bin-0.3.0rc2-py3-none-manylinux_2_28_x86_64.whl` |
| wheel 大小 / SHA-256 | `101623730` 字节 / `3f51e90feff92d57b19ddc9a4efbd353c03fef077c4541cc7a6f51ae2c9d44a6`（与当前 PyPI 元数据、脚本 `BASELINE`、既有 `android-probe` 临时缓存三方一致） |
| wheel 下载 URL（元数据核对） | `https://files.pythonhosted.org/packages/d7/8d/034bc821889eb3e968c095313e6328450337c910391fef5f91fcd2e13e57/deepseek_harness_runtime_bin-0.3.0rc2-py3-none-manylinux_2_28_x86_64.whl` |
| 缓存复用模式 | `verified-cache-copy`（既有缓存 size+sha256 复核后复制；目标文件再次 size+sha256 复核） |
| 元数据获取耗时 | `2407 ms`（23:43:57.899 UTC） |
| 缓存复核结果（完成于 23:43:59.190 UTC） | `exists=true`、`matchesBaseline=true`（大小/SHA-256 与当前 PyPI 元数据一致） |
| stage 耗时 / 结果 | `3490 ms` / `version=0.3.0-rc.2` |
| activate 耗时 / 结果 | `642 ms` / `current=0.3.0-rc.2`、`previous=null` |
| 入口文件（实测） | `<隔离 root>/runtimes/0.3.0-rc.2/payload/deepseek_harness_runtime/runtime/deepseek-harness-sdk-runtime-linux-x64`，大小 `187043008` 字节，SHA-256 `1bbf9f4e00f6abe8a5de820f6c8490bc334fff5ab5f923dd77e9670dd7a08afc`（与基线一致），权限 `0755` |
| `rg` 入口（解包结果） | `<隔离 root>/.../deepseek-harness-sdk-runtime-linux-x64-rg`，大小 `5728032` 字节（权限 `0755`；整树校验由 `MobileRuntime.executable()` 通过） |
| 状态文件 | `<隔离 root>/state.json`：`current=0.3.0-rc.2`、`previous=null` |

### status（TLS 指纹校验后）

| 时机 | 时间（UTC） | 耗时 | TLS | 响应（脱敏） |
| --- | --- | --- | --- | --- |
| 首次 launch 前 | 23:44:04.174 | 8 ms | TLSv1.3 | `{"ok":true,"arch":"x64","current":"0.3.0-rc.2","previous":null}` |
| 两轮之间 | 23:44:09.848 | — | — | `{"ok":true,"arch":"x64","current":"0.3.0-rc.2","previous":null}` |

### 两轮 launch / initialize / shutdown 实测

| 步骤 | 第 1 轮（launch-1） | 第 2 轮（relaunch-2） |
| --- | --- | --- |
| 轮次开始时间（UTC） | 23:44:04.174 | 23:44:09.848 |
| TLS | TLSv1.3（证书 DER sha256 与 pin 一致） | TLSv1.3（证书 DER sha256 与 pin 一致） |
| launch 响应 / 耗时 | `{"ok":true}` / `176 ms` | `{"ok":true}` / `327 ms` |
| 子进程 argv（实测） | `--profile sdk --patch <隔离 root>/tmp/patch-jybotgig.yml` | `--profile sdk --patch <隔离 root>/tmp/patch-v08vxkox.yml` |
| 运行中 patch 文件 | 1 个：`patch-jybotgig.yml`，`0600`，`341` 字节 | 1 个：`patch-v08vxkox.yml`，`0600`，`341` 字节 |
| initialize 响应 / 耗时 | `{"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"deepseek-harness-sdk-runtime","version":"0.0.1"}}}` / `3467 ms` | 同左 / `4177 ms` |
| initialize 期间额外通知 | 0 条 | 0 条 |
| shutdown 响应 / 耗时 | `{"jsonrpc":"2.0","id":2,"result":{}}` / `2015 ms` | 同左 / `1667 ms` |
| shutdown 后隧道 EOF | 是 | 是 |
| 断开后 patch 数量 / 进程数 | `0` / `0`（清理耗时约 `1 ms`） | `0` / `0`（清理耗时约 `1 ms`） |
| 轮次结束/清理时间（UTC） | 约 23:44:09.8 | 约 23:44:16.3 |

- 运行中 `initialize` 的 `cwd` 哨兵路径不存在仍成功，与真实 bridge 将首条 `initialize.params.cwd` 改写为隔离 `workspace` 的实现一致。
- 两轮均无任何 `session.event`、`session.status`、提问或 prompt 相关往返；未产生会话回合。

### MCP 桩观测（仅临时回环测试桩）

两轮各收到 4 条请求，共 8 条，dummy 头 `X-Legado-Token` 均匹配：

| 顺序（每轮） | 方法 | 桩响应 |
| --- | --- | --- |
| 1 | `server/discover` | HTTP 200 + JSON-RPC `-32601` |
| 2 | `initialize` | HTTP 200 + 结果（`protocolVersion=2025-03-26`，空 tools 能力）+ `Mcp-Session-Id` |
| 3 | `notifications/initialized` | HTTP `202` 空响应 |
| 4 | `tools/list` | HTTP 200 + `{"tools":[]}` |

说明：此桩仅用于满足“patch 指向临时本机回环测试 MCP、无真实 token”的边界，不等同于真实 Legado MCP 服务或 15 工具握手验证。

### 清理核对

- 两轮断开后 `<隔离 root>/tmp` 均无 `patch-*.yml`；本次 runtime 进程扫描（按入口绝对路径匹配 `/proc/*/cmdline`）为空。
- `bridge.stop()` 后 `root/tmp` 无 `patch-*.yml`；临时残留仅 runtime 自身创建的目录：`dsh-spill-991gHF`、`node-addon-native-custom-loader-1000`（不含 patch 文件，也不是用户数据）。
- 隔离 `dsh-home` 仅含 runtime 自身生成文件：`profiles/sdk/{cordis.patch.yml,cordis.yml,package.json,pnpm-workspace.yaml}`、`storages/workspace.json`；未出现凭据或真实会话。
- 端口核对：桥接端口 `48509` 与 `17636` 在结束后无监听；两轮 runtime 进程均已退出。
- 既有 `android-probe` 临时缓存 wheel 在运行后重新计算 SHA-256 仍为 `3f51e90f...44a6`，未被修改。
- 一次性临时目录 `/tmp/legado-linux-smoke.Tiups4` 已在取证结束后清理。

## 观察与未发现项

- 未发现可重复的阻塞问题：两轮 launch、initialize、shutdown、断开与重新 launch 均成功，patch 文件权限、清理与进程退出均符合预期。
- 记录一项差异事实（非缺陷结论）：本次 Linux 上 `shutdown` 请求到响应耗时约 `1.7–2.0 s`（Windows 历史证据约 `3 ms`）；两轮均正常返回 `{}`、隧道 EOF 且随后进程退出、patch 清理完成，不据此推断原因。
- 运行中 `root/tmp` 会留下 runtime 自建的 `dsh-spill-*` 与 `node-addon-native-custom-loader-*` 目录（非 bridge 私有 patch）；私有 `patch-*.yml` 已按轮次清理。若后续要求临时目录完全归零，需要另行决定是否清理 runtime 自有临时目录。
- 本机 WSL 直接访问 PyPI 出现 TLS 握手超时，需在驱动进程中保留本机回环代理变量后由真实 `_fetch_json` 成功获取；该变量未进入 launch 子进程（子进程环境核对为白名单且 `otherEnvKeyCount=0`）。
- 本证据只证明 **WSL2 Linux x64 普通进程**可运行官方 SDK runtime 的伴侣桥接主路径；不能表述为 Android 验证，也不替代 Linux 桌面端构建/运行验收。

---

# 补充：Windows 生产 Dart 客户端 → WSL2 真实伴侣（WSL2 普通进程）

- 日期与时间：2026-12-24 00:00:29.946–00:00:43.564（本机本地时间，UTC+8；UTC 16:00:29.946–16:00:43.564，单次成功运行；另有 23:58:59 一次被生产凭据校验拒绝的前置尝试，见“问题与处理”）
- 调用链：Windows Dart 进程内生产 `MobileBridgeClient`（TLS 证书 pin + 配对文件）+ `AndroidMobileRuntimeBackend.locate()` + `SdkAgentHost.start()/close()` → 经本机 `127.0.0.1:<动态端口>` → WSL2 Ubuntu 24.04 内真实 `scripts/dsh/mobile_bridge.py` / `mobile_runtime.py` + 官方 Linux x64 `0.3.0-rc.2` 真实 runtime → 临时回环 MCP 测试桩。
- 性质与边界：**仍为 WSL2 内的普通 Linux 进程验证，不是 Android、不是 AVD/模拟器、不是 Termux/PRoot，也不是 Flutter Android/Linux 应用运行**。Windows 侧运行的是桌面 Dart VM 驱动的生产 `services/agent_host` 服务层（使用已有 `apps/reader/.dart_tool/package_config.json`，只读），不验证 Android 平台壳、MethodChannel、Flutter UI 或 Linux 桌面构建。
- 结果：**通过**。配对、`status`、`locate`、`SdkAgentHost.start()`（真实 runtime `initialize`）、`SdkAgentHost.close()`（真实 runtime `shutdown`）、退出与清理、Windows 配对清理、WSL 临时目录清理全部成功。

## 范围与边界（补充部分）

本次只验证：

```
私有仓库外 Windows Dart 临时驱动（已有 package_config，不改 apps/reader）
→ wsl.exe 启动 WSL 私有临时 host（隔离 HOME/TMP、只导入真实脚本）
→ 校验复用既有 android-probe 临时缓存官方 wheel → stage/activate
→ 启动 WSL 回环临时 MCP 测试桩 → MobileBridge(动态空闲回环端口).prepare()
→ 仅经父子进程管道传递配对码（不打印、不落盘、不入 argv/env）
→ Windows 生产 MobileBridgeClient.pair()（TLS pin + 配对文件，临时目录内）
→ client.request('status') / AndroidMobileRuntimeBackend.locate()
→ buildResolvedAgentLaunchConfig(apiKey: null, 回环 MCP 桩, dummy token)
→ SdkAgentHost.start()（写入 patch、launch、initialize）
→ SdkAgentHost.close()（shutdown、进程退出、预期退出事件）
→ 核对 WSL 私有 patch 清理、进程/env/cwd、MCP 桩命中、dsh-home 无凭据
→ Windows unpair + 删除临时 layout → 停止 bridge/MCP 并删除 WSL 临时目录
```

- 全程**未发送 prompt**、未调用模型、未配置或读取任何 API Key；`initialize` 仅带 `provider=deepseek-official`、`model=deepseek-v4-flash`。
- 仅使用回环地址：Windows→WSL 经 `127.0.0.1:<动态端口>` 访问 WSL 内监听 `127.0.0.1` 的桥（本机 WSL2 已具备本机 localhost 互通；预检 Windows 到 WSL 临时回环监听 TCP 连接成功），**未使用独立 localhost 转发器/中继，未改防火墙或系统网络设置**。本次桥接端口 `47051`、MCP 桩端口 `45473`，均动态分配且不是 `17636`/`1236`/`1235`/`1234`；未使用 AVD/模拟器。
- 未触碰用户私有配置、模型目录、用户凭据、既有 `~/.dsh`、既有 `legado-wave7` 其它产物或仓库源码；`apps/reader` 仅读取已有 `package_config.json` 与源码；临时驱动与全部日志位于仓库外临时目录，`PYTHONDONTWRITEBYTECODE=1` 避免向仓库 `scripts/dsh` 写入字节码。
- 运行期间 `scripts/dsh` 两个脚本未被修改（运行前后文件大小/SHA-256 一致）：
  - `scripts/dsh/mobile_bridge.py`：`42085` 字节，SHA-256 `fd1a21b6e062c93f915e5994cb0386bd1d2248a8e7964bc5323ba11a841743d4`（mtime 2026-12-23T23:57:45+08:00）；
  - `scripts/dsh/mobile_runtime.py`：`52657` 字节，SHA-256 `df362e9ebdafc3e6717d226bafd54fc63df89073f7b0e1305e7330ba903f89fb`（mtime 2026-12-23T23:48:08+08:00）。
- 未提交（未 commit）；除本证据文件追加外未改其它仓库文件。

## 隔离与凭据/密钥处理

- WSL 侧一次性私有临时目录 `/tmp/legado-dart-smoke-<时间>`（`0700`，结束后删除）；其内 `agent/` 含隔离 `dsh-home`、`workspace`、`tmp`，`home/` 为 host 进程 `HOME`，`tmp/` 为 host `TMPDIR`；Windows 侧临时驱动目录仅存放 `driver.dart`/`host.py`/日志/脱敏 `result.json`。
- 配对码传递链路：WSL host 启动后仅通过 `wsl.exe` 子进程 stdout 管道向 Windows Dart 进程发送一次含配对码的就绪 JSON（`pairingCodeReceivedOverPipe=true`、`pairingCodePrinted=false`）；Windows 驱动只在内存中解析并传给 `MobileBridgeClient.pair()`，**未打印、未写入文件、未放入命令行参数或环境变量**，证据中也不记录其值。
- 生产 `MobileBridgeClient.pair()` 按设计在临时 layout 目录写入 `mobile-pairing.v1.json`（`167` 字节，内容为 pin/token，未记录值）；测试结束调用 `unpair()` 后该文件与临时 layout 一并删除（见“清理核对”）。WSL 侧桥的 `token`、TLS 私钥/证书位于已删除的临时 root 中，未保留。
- 运行中读取真实 runtime 子进程 `/proc/<pid>/environ` 核对（仅记录键名与白名单匹配结果，不记录值）：键集合仅为 `DSH_HOME`、`DSH_TELEMETRY_MODE`、`HOME`、`PATH`、`TMPDIR`；`DSH_TELEMETRY_MODE=DISABLED`；`HOME`、`DSH_HOME` 指向隔离 `agent/dsh-home`；`TMPDIR` 指向隔离 `agent/tmp`；`forbiddenKeysPresent=[]`（无 `DEEPSEEK_API_KEY`、`DEEPSEEK_BASE_URL`、代理或其它非白名单键）。`dsh-home` 仅含 runtime 自身生成的 `profiles`、`storages`，`dshHomeHasCredentialFile=false`。
- 临时 MCP 桩 patch 中的 `X-Legado-Token` 为本地占位值（非真实凭据）；MCP 桩仅监听 `127.0.0.1:45473`，路径 `/mcp`，只记录方法名与“dummy 头存在”，不记录头值。
- 运行期间公网仅访问官方 PyPI 元数据 URL（`https://pypi.org/pypi/deepseek-harness-runtime-bin/0.3.0rc2/json`），由 WSL host 进程经本机回环代理（无凭据）获取；代理变量仅存在于 WSL host 与 Windows 驱动进程环境，**未进入 launch 子进程**。wheel 复用经复核的既有临时缓存（`size=101623730`、SHA-256 `3f51e90f...44a6` 与当前 PyPI 元数据一致），复制到 stage 后再次校验。

## 实测证据（补充部分）

### 时间线与配对/查询

| 项目 | 实测值 |
| --- | --- |
| 成功运行开始（UTC / 本地） | `2026-12-23T16:00:29.946Z` / `2026-12-24 00:00:29.946` |
| WSL host 就绪（本地） | `00:00:30.378`（桥接端口 `47051`、MCP 桩 `45473`） |
| `stage` / `activate` | `5332 ms` / `450 ms`；`current=0.3.0-rc.2`、`previous=null` |
| Windows 生产 `pair()` | `ok=true`，`106 ms`；配对文件位于私有临时 layout（`167` 字节） |
| Dart `client.request('status')` | `17 ms`；`{"ok":true,"arch":"x64","current":"0.3.0-rc.2","previous":null}` |
| `AndroidMobileRuntimeBackend.locate()` | `23 ms`；`source=downloaded`、`platform=linux`、`arch=x64`、`version=0.3.0-rc.2`、`distributionVersion=0.3.0rc2`、`verification=verified`、`executablePath=/legado-mobile/0.3.0-rc.2/dsh` |
| `buildResolvedAgentLaunchConfig` | `apiKey=null`（不存在）；模型 `deepseek-official`/`deepseek-v4-flash`；`environmentKeys=[DSH_HOME, DSH_TELEMETRY_MODE]`；MCP 端点为 `http://127.0.0.1:45473/mcp`（回环），token 为 dummy；patch 文件名 `legado-mcp.patch.yml` |

### 生产 `SdkAgentHost` 启动/关闭观测

| 项目 | 实测值 |
| --- | --- |
| `SdkAgentHost.start()` 总耗时 / `initialize` 耗时 | `2810 ms` / `2804 ms` |
| 真实 runtime `initialize` 结果 | `serverName=deepseek-harness-sdk-runtime`、`serverVersion=0.0.1`；`capabilities={approvals:true,userQuestions:true,sessionResume:true}`；host 状态 `ready` |
| 启动返回的虚拟进程信息 | `executablePath=/legado-mobile/0.3.0-rc.2/dsh`、`source=downloaded`、`spawnViaShell=false`、`runtimeVersion=0.3.0-rc.2`、`pid=0`（伴侣协议无本地 pid，为客户端占位；实际 WSL runtime pid `22997` 见下） |
| JSON-RPC 观测（Dart 侧透明观察，仅记录方法与键名） | 请求：`initialize`（id=1，参数键 `approvalRequests`/`capabilities`/`cwd`/`model`/`provider`）、`shutdown`（id=2，无参数）；响应：id=1 与 id=2 均含 `result` 键且无 `error` 键 |
| `SdkAgentHost.close()` | `67 ms`；`finalHostState=closed`、`capabilitiesAfterClose=none` |
| Host 事件 | `AgentHostStarted`；`AgentHostExited{expected:true, exitCode:0, hasStderrTail:false}` |
| Windows 侧会话期间 patch 文件 | `layout/patches/legado-mcp.patch.yml` 存在（仅临时 layout 内，结束删除） |

- launch 观测说明：`SdkAgentHost` 在 Windows 上对非 `.exe` 虚拟路径会设置 `spawnViaShell=true`，但 `MobileBridgeClient.launch()` 作为远端启动客户端忽略本地 shell 标志；WSL 侧实际进程为直接执行的官方 Linux 入口（无 shell 包装）。`ObservingLauncher` 记录的输入环境 map 为 `SdkAgentHost.buildChildEnvironment()` 合并父环境后的 81 个键（用于检查客户端过滤行为）；生产 `_selectLaunchEnvironment()` 只放行 4 个指定键，本次这 4 个键均不存在，实际转发给伴侣的 `env` 为空，WSL 子进程最终只观察到上述 5 个伴侣自建键。

### 运行中 WSL 侧观测（`SdkAgentHost.start()` 返回后）

- 私有 bridge patch：`1` 个，`patch-fercb9zw.yml`，`342` 字节，权限 `0o600`，位于 WSL 隔离 root `tmp/`；`bridgeSessions=1`、`bridgeSockets=1`。
- 真实 runtime 进程：pid `22997`，`/proc/<pid>/cmdline` 为
  `<WSL 隔离 root>/agent/runtimes/0.3.0-rc.2/payload/deepseek_harness_runtime/runtime/deepseek-harness-sdk-runtime-linux-x64 --profile sdk --patch <WSL 隔离 root>/tmp/patch-fercb9zw.yml`；`cwd` 等于隔离 workspace；env 白名单与 `DSH_TELEMETRY_MODE=DISABLED` 如上。
- MCP 测试桩收到 `4` 条请求（方法序列：`server/discover`、`initialize`、`notifications/initialized`、`tools/list`），全部路径为 `/mcp`，均带 dummy `X-Legado-Token` 头（值未记录）。
- WSL 隔离 root `tmp/` 另见 runtime 自建临时目录 `dsh-spill-w3UVMB`、`node-addon-native-custom-loader-1000`（非 bridge 私有 patch）。

### 清理核对

- `SdkAgentHost.close()` 后等待并核对（`waitedMs=208`，`timedOut=false`）：bridge `patch-*.yml` 数量 `0`；本次 runtime 进程扫描为空；`bridgeSessions=0`、`bridgeSockets=0`；`dsh-home` 无凭据文件；`tmp/` 仅剩 runtime 自建目录（与前述 Linux 冒烟观察一致）。
- Windows 侧：`unpair()` `2 ms`；`pairingFileExistsAfter=false`、`pairingFilesRemainingInLayout=0`、`isPairedAfterUnpair=false`；临时 layout 目录已删除（`layoutDirectoryRemoved=true`、`pairingFileExists=false`、`patchFileExists=false`）。
- WSL 侧 stop：bridge/MCP 桩停止；WSL 临时 base 目录删除前条目为 `[agent, home, tmp]`，删除后 `baseExistsAfterRemove=false`，`procsReferencingBaseAfterRemove=[]`；host 进程以退出码 `0` 结束；本次成功运行的 WSL 临时目录已不存在。Windows 临时驱动日志/脱敏结果文件扫描未发现配对码模式，且不含 token/密钥值；取证后该仓库外临时驱动目录已整体删除，无残留。
- 运行期间 `scriptsChangedDuringRun=false`，脚本未被改动。

## 问题与处理（补充部分，精确原因）

- **首次尝试在 `client.launch()` 被生产凭据校验拒绝**（2026-12-24 00:00 前，本地时间 2026-12-23 23:58:59，退出码 1）：
  - 现象：`pair`、`status`、`locate` 已成功，`SdkAgentHost.start()` 调用 `MobileBridgeClient.launch()` 时抛出 `AgentHostException(credentialsInvalid)`，消息为“当前使用的是自定义凭据变量，手机端伴侣无法安全传输，请在模型设置中改用标准 DEEPSEEK_API_KEY 凭据”（代码位置 `apps/reader/lib/services/agent_host/mobile_bridge_client.dart:384-395, 947-948`）。
  - 精确原因：该 Windows Dart 测试驱动由代理宿主 shell 启动，父进程环境中继承了 2 个非白名单、名称以 `_TOKEN` 结尾的宿主环境变量（未读取、未打印、未记录其值；非我们配置）。`SdkAgentHost.buildChildEnvironment()` 默认合并父环境并仅过滤权威键与默认凭据键；当未携带标准 `DEEPSEEK_API_KEY` 时，`MobileBridgeClient._selectLaunchEnvironment()` 会扫描全部输入环境键，命中凭据类命名模式（`API_KEY|KEY|TOKEN|SECRET|PASSWORD|CREDENTIAL` 结尾）即按设计拒绝，以防自定义凭据被误传。**这是生产客户端预期的安全校验，不是 bridge/runtime 缺陷**；本次未修改任何生产代码。
  - 处理：仅在本次一次性的测试驱动子 shell 进程环境中移除这些凭据类宿主变量（未改用户/系统环境，未读取或输出其值），随后以 `apiKey=null`、无代理/无凭据环境重新运行，第二次运行全流程通过。
- 未发现其它可重复问题：Windows 生产 Dart 服务层到 WSL 生产桥的真实配对、status、initialize、shutdown、清理与重新核对均成功。WSL 与 Windows 本机 localhost 互通在当前机器可用，无需额外中继。

## 结论与未覆盖项（补充部分）

- 本次证明：生产 `MobileBridgeClient`/`AndroidMobileRuntimeBackend`/`SdkAgentHost` 服务层可在 Windows Dart VM 上，通过 TLS 证书 pin 配对与本机回环，驱动 WSL2 中真实 `mobile_bridge.py` + `mobile_runtime.py` + 官方 Linux x64 `0.3.0-rc.2` runtime 完成 `status`、`initialize`、`shutdown`、patch/进程清理与配对清理。
- 仍**不等同于 Android 验证**：未在 Android 设备/模拟器运行 App、未走 Android 平台壳/MethodChannel/Flutter UI，也未验证真实模型调用（无 key、无 prompt）、真实 Legado MCP 工具调用、长稳或断线恢复。
- 临时驱动为仓库外一次性文件，不纳入仓库；仅本证据文件更新，未 commit。

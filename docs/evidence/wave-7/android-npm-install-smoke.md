# Android 内嵌 dsh npm 运行时安装冒烟（独立临时副本）

- 时间：2026-12-24（Windows 本机），工作区快照（仓库根，当前工作目录）。
- 方式：复制 `apps/reader` 到系统临时副本 `%TEMP%\lnpm_smoke\reader`（排除 `build`、`windows`、`.dart_tool/flutter_build`、`.dart_tool/hooks_runner`），在副本内按标准命令运行；**未修改原工程任何代码/校验/资产、未提交、未绕 Flutter 锁**；不读真实凭据、不启动模型/设备/JS；只用官方 npm registry 与隔离临时路径。
- 说明：本记录为 **Windows 本机 Dart 进程内验收**（独立临时副本 + 生产 Dart 代码 + 官方 registry 下载），**不是手机/真机实测**；未操作设备、未读真实配置/密钥、未启动 JS 或模型。
- 命令（cwd = 副本）：

  ```powershell
  $env:LEGADO_ANDROID_NPM_ACCEPTANCE = '1'
  $env:LEGADO_ANDROID_NPM_ACCEPTANCE_CACHE = "$env:TEMP\lnpm_smoke\cache"
  flutter test --no-pub test/integration/android_npm_acceptance_test.dart
  ```

---

## 阶段 1（旧清单 35,883 B，2026-12-24 约 00:58）

- 运行产物：run 目录 `%TEMP%\lnpm_bc0d3f5c`（`report.json`、`runtimes/android-js/`），缓存 `%TEMP%\lnpm_smoke\cache`，日志 `%TEMP%\lnpm_smoke\test.log`。

### 1. 清单前置核对

- `apps/reader/assets/dsh/android-dsh-lock.json`（35,883 字节）为真实清单：`baseline.version = 0.3.0-rc.3`，`entry = lib/bin.js`，`packages` 数组共 **85 个条目**（原文误写 `packages = 8`，已更正）。
- 必含包 `@deepseek-ai/dsh-sdk-minimal`：**存在**（`dependencies["@deepseek-ai/dsh-sdk-minimal"] = 0.3.0-rc.3`）。

### 2. 节点结果（来源 `report.json`，已脱敏）

| 节点 | 结果 | 耗时 | 说明 |
| --- | --- | --- | --- |
| lock | passed | 67 ms | 真实锁文件解析，基线为 android/js npm 且含真实 `sha512-` SRI |
| firstInstall | passed | 213,205 ms | 经官方 registry 下载 `@deepseek-ai/dsh@0.3.0-rc.3`（5,862,828 B）并安装依赖、全树指纹校验；创建 86 次 HttpClient |
| reopen | passed | 2,842 ms | 重开后 `ensureInstalled` 完全离线（0 次 HttpClient） |
| offlineFingerprint | passed | 2,929 ms | 离线指纹还原一致；未安装版本不命中；0 次 HttpClient |
| entryAndVersion | passed | 8 ms | 入口与 `package.json` 版本核对 |
| check | passed | 1,876 ms | 生产 catalog 查官方 registry，latest 候选 = `0.3.0-rc.4`（1 次 HttpClient，无硬编码版本） |
| stage | **failed** | 7,105 ms | 见下节 |
| activate / previous / reopenVerify / rollback / reopenAfterRollback | 未执行 | — | 因 stage 失败中止 |

### 3. 失败节点与脱敏原因

- 失败节点：`stage`；阶段：`verifyingArtifact`；最近进度：`核对依赖 0/56`（进度 2 条，无下载阶段事件）。
- 错误：`AndroidDshCatalogException: dsh subpackage @deepseek-ai/dsh-attachment@0.3.0-rc.4 rejected: peerDependencies changed`
- 抛出位置：`apps/reader/lib/services/agent_host/android_dsh_upgrade.dart:750` `_ManifestVerifier._verifyPeerDependencies`（`actual.length != target.peerDependencies.length` → `_reject('peerDependencies changed')`）；调用链 `:1026 AndroidDshUpgrade.resolve.worker` → `:668 verify`。
- 归因：rc.4 官方子包 `@deepseek-ai/dsh-attachment` 的 `peerDependencies` 数量与基线（rc.3 锁清单解析结果）不一致，被生产升级解析的 manifest 校验拒绝；**不是**网络/下载失败（stage 期间 7 次 HttpClient 均为元数据请求，rc.4 tarball 尚未下载），也不是 catalog 子包 HTTP 路径问题。

---

## 阶段 2（最终清单 63,613 B，2026-12-24 约 01:10）

### 4. 清单与临时副本核对

- 仓库最终 `apps/reader/assets/dsh/android-dsh-lock.json`：63,613 字节，sha256 `806D6579BC9F70097A608590719EE9327E8CE9E39513EBD58B341F7837158DE1`；`packages` 数组 83 个条目（名称唯一）；**每个条目均已有 `dependencies` / `optionalDependencies` / `peerDependencies` 三张表**（缺失 0 条）；条目 name/path 中**无 `node-addon-*`**（`node-addon-require-builtin` 仅作为依赖引用出现：顶层 `dependencies`、`@deepseek-ai/cordis-plugin-loader`、`@deepseek-ai/dsh-app-boot`）；含 `@deepseek-ai/dsh-sdk-minimal`。
- 结论：满足"每个条目已有三表且无 node-addon-*"条件，**直接使用仓库清单原文**；**未使用临时清单**（未用 probe 目录补齐，未改原资产/代码/校验）。
- 副本 `%TEMP%\lnpm_smoke\reader` 已同步自仓库快照（`lib`/`test`/`assets`/`test_driver` 及 pubspec 等）。仓库清单与副本清单：sha256 相同；逐对象 JSON 语义比对（忽略缩进与键顺序、保持数组顺序）`packages=83 diffs=0` → **生产锁内容相等**。副本内 `android_dsh_catalog.dart` sha256 `6DDE6BA39F8C26413874E7FC959ECD36282ADCEA09B7AD6446467B71C47F8C0E` 与仓库一致。

### 5. 节点结果（来源 `report.json`，已脱敏）

运行 1：日志 `%TEMP%\lnpm_smoke\test2.log`，run 目录 `%TEMP%\lnpm_556a5202`；运行 2：日志 `%TEMP%\lnpm_smoke\test3.log`，run 目录 `%TEMP%\lnpm_9e1055e2`（两次结果一致，均 exit=1，failedNode=`check`）。

| 节点 | 结果 | 耗时 | 说明 |
| --- | --- | --- | --- |
| lock | passed | 65 ms | 83 条目三表齐全的真实锁文件 |
| firstInstall | passed | 65,047 ms | rc.3 主包命中保留缓存（`source=cache`，5,862,828 B）；其余 83 个依赖 tarball 自官方 registry 下载（HttpClient 84 次），生产 SRI 与全树指纹校验通过 |
| reopen | passed | 2,119 ms | 重开离线（0 次 HttpClient） |
| offlineFingerprint | passed | 2,175 ms | 离线指纹一致（0 次 HttpClient） |
| entryAndVersion | passed | 5 ms | 入口与版本核对 |
| check | **failed** | 8,138 ms | 见下节（3 次 HttpClient） |
| stage / activate / previous / reopenVerify / rollback / reopenAfterRollback | 未执行 | — | 因 check 失败中止 |

### 6. 失败节点与数据

- 失败节点：`check`；`lastProgress = null`。
- 错误：`AndroidDshCatalogException: dsh metadata request failed: HttpException: Connection closed while receiving data, uri = https://registry.npmjs.org/@deepseek-ai%2Fdsh`
- 抛出栈：`android_dsh_catalog.dart:256`（fail）← `:281`（runAttempts）← `:319`（fetch）← `:859`（_fetchText）← `:737`（check）；调用方 `android_npm_dsh_packages.dart:289`（latest）、`android_embedded_runtime_backend.dart:173`（_check）。
- 实际网络来源（仅官方 registry）：`https://registry.npmjs.org/@deepseek-ai%2Fdsh`（Cloudflare，`cf-cache-status: HIT`，`cf-ray: ...-SIN`，`content-length: 453315`，`connection: keep-alive`；`curl.exe` 可 200 取回 453,315 B，约 5.8 s）。
- 诊断（`%TEMP%\lnpm_smoke\probe.dart`、`probe2.dart`，flutter SDK `dart.exe`，仅官方 registry）：生产 `_fetch`（`android_dsh_catalog.dart:387-433`）设置 `request.persistentConnection = false`（:391）时，453 KB packument 请求 **9/9 次失败**（`HttpException: Connection closed while receiving data`，约 1.0–6.9 s，响应头已收到 HTTP 200）；改为 `persistentConnection = true` 时 **4/4 次成功**（453,315 B）；36 KB 小包 `@deepseek-ai/dsh-error` 两种设置均成功。
- 归因：本机网络/Cloudflare 对 `Connection: close` 的大响应提前断开，触发生产元数据获取器失败（非清单/版本/SRI/包名问题）；需生产 `_fetch` 修复后重跑。阶段 1 的 check 曾用旧代码成功（1,876 ms），当前工作区代码（含 `persistentConnection = false`）在该网络下稳定失败。

### 7. 缓存与复现

- 缓存保留：`%TEMP%\lnpm_smoke\cache\dsh-0.3.0-rc.3.tgz`（5,862,828 B，阶段 1 `source=network`，阶段 2 `source=cache`；SRI 始终由生产代码校验）。
- 复现：按上文命令重跑（cwd 为副本，缓存 env 指向上面的目录）。修复 `check` 的大响应连接断开后重跑，预期继续 check → stage → activate → previous → reopenVerify → rollback。

---

## 阶段 3（修复元数据持久连接后复测，2026-12-24 约 01:21–01:25）

### 8. 修复与副本核对

- 生产修复（仅授权文件）：`apps/reader/lib/services/agent_host/android_dsh_catalog.dart:395` 将 `request.persistentConnection = false` 改为 `true`（保持 HTTP/1.1 持久连接、不发送 `Connection: close`；不换源、不降级，URL/时限/上限/SRI/重试约束不变）；同文件单测 `test/services/agent_host/android_dsh_catalog_test.dart` 新增 fake HttpClient 回归（断言 `persistentConnection == true`、无 `connection` 头、完整读体后 `close(force: true)`），`flutter test --no-pub` 该文件 `+53 ~2 All tests passed!`，`dart analyze` 无问题。
- 最终项目同步到隔离副本 `%TEMP%\lnpm_smoke\reader`（`lib` 128 文件 / `test` 109 文件 / `assets` 2 文件，逐文件 sha256 与主树比对 `diff=0`）。副本 `android_dsh_catalog.dart` sha256 `6429F2352C8704498A7816029975E427354A7EDFB2FD60D1D71EA1DEEE7EB66F`（含 `persistentConnection = true`）；副本与主树 `assets/dsh/android-dsh-lock.json` 均为 sha256 `806d6579bc9f70097a608590719ee9327e8ce9e39513ebd58b341f7837158de1`（63,613 B，83 条目）。
- 命令（cwd = 副本）：

  ```powershell
  $env:LEGADO_ANDROID_NPM_ACCEPTANCE = '1'
  $env:LEGADO_ANDROID_NPM_ACCEPTANCE_CACHE = "$env:TEMP\lnpm_smoke\cache"
  flutter test --no-pub test/integration/android_npm_acceptance_test.dart
  ```

- 结果：exit=0，`03:29 +1: All tests passed!`；run 目录 `%TEMP%\lnpm_b842eb19`（`report.json`），日志 `%TEMP%\lnpm_smoke\test4.log`；`report.json`：`result = passed`，`startedAtUtc 17:21:13Z` → `finishedAtUtc 17:24:41Z`。

### 9. 节点结果（来源 `report.json`，已脱敏）

| 节点 | 结果 | 耗时 | 关键数据 |
| --- | --- | --- | --- |
| lock | passed | 65 ms | baseline `0.3.0-rc.3`，entry `lib/bin.js`，packageCount 83，lockHash `806d6579…8de1`，http 0 |
| firstInstall | passed | 63,723 ms | 版本 `0.3.0-rc.3`，http 84；rc.3 主包 `source=cache`（缓存 `dsh-0.3.0-rc.3.tgz`，5,862,828 B），其余依赖自官方 registry 下载并校验 SRI/全树指纹；state current=rc.3, previous=null；进度 raw 179 / recorded 80 / dropped 99，downloadMonotonic=true |
| reopen | passed | 1,818 ms | 版本 rc.3，http 0（离线） |
| offlineFingerprint | passed | 1,898 ms | fingerprint=match，absentVersion `0.0.0`，http 0 |
| entryAndVersion | passed | 4 ms | packageJsonVersion rc.3，bin `lib/bin.js`，payloadTreeHash `06654095fcddaa65d1a9836caf34d657e76d68175e6d0c3ddcf127db1f2e6d19`，http 0 |
| check | passed | 2,245 ms | http 1；updateAvailable=true，candidate `0.3.0-rc.4`（官方 registry latest，非硬编码），unpackedBytes 10,885,572 |
| stage | passed | 120,101 ms | http 141；版本 `0.3.0-rc.4`（主包 `source=network`，`dsh-0.3.0-rc.4.tgz` 5,862,840 B），state 仍 current=rc.3, previous=null；进度 raw 265 / recorded 80 / dropped 185，phases `verifyingArtifact`（核对依赖 0/56→56/56）、`downloading`、`extracting`、`verifyingPayload`、`completed`，downloadMonotonic=true |
| activate | passed | 6,595 ms | current `0.3.0-rc.4`，previous `0.3.0-rc.3`，http 0 |
| previous | passed | 3,157 ms | previousVersion `0.3.0-rc.3`，executable `runtimes/android-js/0.3.0-rc.3/payload/node_modules/@deepseek-ai/dsh/lib/bin.js`，http 0 |
| reopenVerify | passed | 3,317 ms | 重开后版本 `0.3.0-rc.4`，http 0 |
| rollback | passed | 3,015 ms | 版本 `0.3.0-rc.3`，state current=rc.3, previous=null，http 0 |
| reopenAfterRollback | passed | 2,826 ms | 重开后版本 `0.3.0-rc.3`，http 0 |

- 缓存事件（`report.json.cache`）：`@deepseek-ai/dsh@0.3.0-rc.3` tgz `source=cache`；`@deepseek-ai/dsh@0.3.0-rc.4` tgz `source=network`。复测后缓存目录含 `dsh-0.3.0-rc.3.tgz`（5,862,828 B）与 `dsh-0.3.0-rc.4.tgz`（5,862,840 B），均由生产 SRI 校验。
- 远程检查/升级全部经真实生产官方 registry（`registry.npmjs.org`）；未使用真实配置/密钥/用户数据/模型/adb，未启动 JS/设备；未绕校验、未提交。

## 10. 专项：catalog 官方 npm 网络 smoke（默认跳过用例）

- 条件：`test/services/agent_host/android_dsh_catalog_test.dart` 中「公开元数据 smoke（默认跳过）」组仅在 `Platform.environment['LEGADO_ANDROID_DSH_CATALOG_SMOKE'] == '1'` 时运行，包含两个用例：官方 `@deepseek-ai/dsh` 0.3.0-rc.3 / 0.3.0-rc.4 真实元数据（getVersion + check，timeout 5 分钟）与官方子包 `@deepseek-ai/dsh-headless` 0.3.0-rc.4 真实 HTTPS 元数据（真实 transport，仅元数据 GET，timeout 2 分钟）。
- 命令（cwd = 副本 `%TEMP%\lnpm_smoke\reader`）：

  ```powershell
  $env:LEGADO_ANDROID_DSH_CATALOG_SMOKE = '1'
  flutter test --no-pub test/services/agent_host/android_dsh_catalog_test.dart
  ```

- 结果：exit=0，`+55: All tests passed!`（含两个 smoke 用例，均 passed；`+53` 后约 9 s 完成主包元数据、约 2 s 完成子包元数据；其余 53 个默认用例仍通过）。日志：`%TEMP%\lnpm_smoke\catalog_smoke.log`。
- 说明：仅直连官方 `registry.npmjs.org`（真实 HTTPS GET）；未使用用户配置、代理凭据、模型或设备；未重跑整条集成链，未改源码或其它文件，未提交。

## 11. 结论

- 阶段 3 在修复元数据持久连接后完整通过：真实清单（83 条目三表齐全）解析 → 首装（rc.3 缓存主包 + 官方 registry 依赖）→ 重开离线 → 离线指纹 → 入口/版本 → check 官方 latest（rc.4）→ stage（rc.4 官方下载、校验、核对依赖 56/56）→ activate → previous → 重开验证（rc.4）→ rollback → 重开（rc.3）全部 passed，无失败节点。
- 本记录为 Windows 本机 Dart 进程内验收（独立临时副本 + 生产 Dart 代码 + 官方 registry 下载），**不是手机/真机实测**；阶段 1/2 的失败记录保留在上文作为修复前证据。

---

## 阶段 4（正式锁新增 `undici` 后复测，2026-12-24 约 01:34–01:36）

### 12. 锁文件与副本同步

- 主树正式锁 `apps/reader/assets/dsh/android-dsh-lock.json`：63,991 B，sha256 `1DC8F7E5CBDACD814271DE91C1C0469D8942959FCCD77809D5BE820E6236C6DC`（`schemaVersion 1`，`nodeVersion 24.24.0`，`baseline 0.3.0-rc.3`，`entry lib/bin.js`，`packages` 数组 84 条目：主包依赖 84 项，含 `node_modules/undici`）。
- 新增包：`undici` 版本 `8.12.4`（`uri https://registry.npmjs.org/undici/-/undici-8.12.4.tgz`，`integrity sha512-8Mx+uNKKER2bA4AdtedkqRbwUCIJFr2nJckXRe5yrDqzePqwLP7VNcctN8/XdmDSbF7mS+jJKIszlL+vbam1VA==`），由 `@deepseek-ai/dsh-http-proxy@0.3.0-rc.3`（deps `{"undici":"8.12.4"}`）引用；相对上轮锁仅新增此条目，无删除。
- 隔离副本 `%TEMP%\lnpm_smoke\reader`：`robocopy /MIR` 同步 `lib`/`test`/`assets`/`test_driver` 并复制 pubspec/.metadata/.dart_tool 配置文件；逐文件 sha256 比对 `diff=0`；副本锁 sha256 与主树相同（`1dc8f7e5…c6dc`）。

### 13. 命令与结果

```powershell
$env:LEGADO_ANDROID_NPM_ACCEPTANCE = '1'
$env:LEGADO_ANDROID_NPM_ACCEPTANCE_CACHE = "$env:TEMP\lnpm_smoke\cache"
flutter test --no-pub test/integration/android_npm_acceptance_test.dart
```

- exit=0，`02:05 +1: All tests passed!`；run 目录 `%TEMP%\lnpm_ff899875`（`report.json` result=passed，17:34:02Z→17:36:07Z）；日志 `%TEMP%\lnpm_smoke\test5.log`。

| 节点 | 结果 | 耗时 | 关键数据 |
| --- | --- | --- | --- |
| lock | passed | 79 ms | lockHash `1dc8f7e5…c6dc`，packageCount 84，entry `lib/bin.js`，http 0 |
| firstInstall | passed | 42,340 ms | rc.3；http 85；进度 raw 180 / recorded 80 / dropped 100，downloadMonotonic=true，phases downloading→extracting→verifyingPayload→completed |
| reopen | passed | 1,935 ms | rc.3，http 0 |
| offlineFingerprint | passed | 1,971 ms | match，absent `0.0.0`，http 0 |
| entryAndVersion | passed | 3 ms | packageJsonVersion rc.3，payloadTreeHash `d27f26fbb7f3434f57afdb0bcc3a5d67c78f447771f4723ce50c599b7572a10f` |
| check | passed | 1,728 ms | http 1；updateAvailable=true，candidate `0.3.0-rc.4`，unpackedBytes 10,885,572 |
| stage | passed | 66,060 ms | rc.4；http 142；进度 raw 238 / recorded 80 / dropped 158，monotonic=true；phases verifyingArtifact（核对依赖 0/56→56/56）→downloading→extracting→verifyingPayload→completed |
| activate | passed | 3,973 ms | current rc.4，previous rc.3，http 0 |
| previous | passed | 2,094 ms | previousVersion rc.3，可执行路径 `runtimes/android-js/0.3.0-rc.3/payload/node_modules/@deepseek-ai/dsh/lib/bin.js` |
| reopenVerify | passed | 1,941 ms | 重开后 rc.4 |
| rollback | passed | 1,718 ms | rc.3 |
| reopenAfterRollback | passed | 1,797 ms | 重开后 rc.3 |

- 缓存（`report.json.cache`）：`@deepseek-ai/dsh@0.3.0-rc.3` 与 `@deepseek-ai/dsh@0.3.0-rc.4` 主包 tgz 均为 `source=cache`（上轮已下载归档，仍由生产 SRI 校验）；84 个依赖由生产代码经官方 registry 实际获取并校验（firstInstall http 85、stage http 142，含元数据与依赖 tarball 请求）。

## 14. 阶段 4 结论

- 正式锁新增 `undici@8.12.4` 后，全部 12 个节点一次通过，无失败节点、无绕过核验；未触碰用户数据/设备/真实凭据/模型，未改源码或其它文件，未提交。

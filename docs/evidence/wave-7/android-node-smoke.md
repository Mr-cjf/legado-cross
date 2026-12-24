# Wave 7 / Android 内置 Node 运行时 CLI 实证（临时探针，非产品验收）

- 日期：2026-12-24（CST）
- 性质：**环境与运行时探针实证，不是产品验收**。没有运行产品阅读 App、没有修改仓库源码/产品 APK、没有提交。
- 目的：在独占的临时 Android 16 x86_64 AVD 内，用独立临时 APK 从正常应用进程（`untrusted_app`，无 root）通过 `ProcessBuilder` 直接执行 `nativeLibraryDir/liblegado_node.so`，验证内置 Node CLI 的自检能力、stdio 行为、网络，以及 `--expose-internals` / `--require` 与 Node 24 内部模块导出事实。
- 探针 APK 在测试完成后已卸载。

## 1. 环境

| 项 | 值 |
|---|---|
| AVD | `legado_partner_prep`（WSL `~/.android/avd/legado_partner_prep.avd`），端口 5556，adb 串号 `emulator-5556` |
| 设备 | Android 16 / API 36 / x86_64，`sdk_gphone64_x86_64`，时区 `Asia/Shanghai`；`sys.boot_completed=1` |
| 平行设备 | `emulator-5554` 存在但全程未触碰 |
| 系统镜像 | `system-images;android-36;google_apis;x86_64` |
| 探针包名 | `dev.legado.probe.nodenative`（独立临时包，非产品包） |
| 探针清单 | `minSdkVersion=24`、`targetSdkVersion=36`、`INTERNET`、`android:debuggable="true"`（仅便于 `run-as` 取回结果）、`android:extractNativeLibs="true"`；单个 `ProbeActivity` |
| 签名 | 临时自建 keystore（RSA 2048，v2+v3 签名，`apksigner verify` 通过） |
| 被测 native 库 | 取自 `apps/reader/build/app/generated/embeddedNode/jniLibs/x86_64/` 原样拷贝：`liblegado_node.so` 5,520 B（PIE 可执行，`RUNPATH=$ORIGIN`，NEEDED `libnode.so`/`libc++_shared.so`）、`libnode.so` 87,019,944 B、`libc++_shared.so` 8,808,664 B；放入探针 APK `lib/x86_64/` |
| 构建工具 | 宿主 `%USERPROFILE%\scoop\apps\android-clt\current\build-tools\36.0.0\{aapt2,zipalign,apksigner,d8}`；`platforms\android-36\android.jar`；JDK17 `javac`（`-source 8 -target 8 -bootclasspath android.jar`） |
| 临时构建目录 | `%TEMP%\legado-node-probe\`（`src\`、`lib\x86_64\`、`build\`、`out\legado-node-probe.apk`、`out\probe-result-run1.json`…`run3.json`）；**不在仓库内** |

探针内部执行方式（Java `ProbeActivity`）：

- `ProcessBuilder` 命令：`<nativeLibraryDir>/liblegado_node.so <args...>`
- `directory = nativeLibraryDir`；环境补充 `LD_LIBRARY_PATH=nativeLibraryDir`、`HOME=filesDir`、`TMPDIR=cacheDir`
- stdout 与 stderr 分别用独立管道线程读取；stdin 由 Java 写入后关闭
- 每项测试结果（exit code、stdout、stderr、耗时）写入 app 私有 `files/probe-result.json`，由宿主 `adb -s emulator-5556 exec-out "run-as dev.legado.probe.nodenative cat files/probe-result.json"` 取回
- 重复安装会使 APK 哈希目录变化（`nativeLibraryDir` 的 `~~...==` 路径随安装变化），不影响 `$ORIGIN` 解析

## 2. 基础运行实测（run1，00:40 CST）

| 检查 | 实测结果 |
|---|---|
| Node 版本 / 平台 / 架构 | `process.version=v24.24.0`，`process.platform=android`，`process.arch=x64` |
| `process.versions` | `node=24.24.0`、`zstd=1.6.0`、`sqlite=3.54.1` |
| `process.execPath` | `<nativeLibraryDir>/liblegado_node.so`（可执行文件就是 CLI 入口） |
| `process.cwd()` | `nativeLibraryDir` |
| zstd（`node:zlib`） | `zlib.zstdCompressSync` / `zstdDecompressSync` 存在，roundtrip 成功：`legado-zstd-roundtrip` 压缩后 30 B，解压回原文 |
| `node:sqlite` | `require('node:sqlite')` 成功，导出 `DatabaseSync`（function）、`StatementSync`、`Session`、`constants`、`backup`；`:memory:` 建表/插入/查询返回 `42` |
| stdin 行读取 + stdout 行写出 | Java 写入 3 行（`probe-line-1`、`probe-line-2`、`__END__`），Node 逐行读并逐行 `console.log`；Java 管道收到 3 行 `ECHO:...|len=...` + 1 行 `RESULT:{...}`，`exit=0`，单次 657 ms |
| 网络（npm registry 元数据） | `fetch('https://registry.npmjs.org/@deepseek-ai%2Fdsh/0.3.0-rc.3')` → HTTP 200，9,337 B JSON；`name=@deepseek-ai/dsh`、`version=0.3.0-rc.3`、`dist.tarball` 主机 `registry.npmjs.org`、`integrity` 前缀 `sha512-ASBp5S7iL`；耗时 3,655 ms（run3 为 3,482 ms）；未下载 tarball、未执行任何下载代码 |
| 时间 | 设备端 `new Date()` = `2026-12-23T16:40:07.872Z`（`Asia/Shanghai`，offset -480 min）；响应 `Date` 头 = `Wed, 23 Dec 2026 16:41:05 GMT`（两者相差约 57 s，模拟器时钟可接受但不保证精确） |
| CLI stdout / stderr | `console.log`/`process.stdout.write` 进入 stdout 管道；`console.error`/`process.stderr.write` 进入 stderr 管道；`cli_stdio_canary` 8 个标记全部按预期在对应管道出现，`exit=0` |
| 是否转 logcat | 清空 logcat 后跑完全部用例再检索 `CANARY`/`ONLY_STDERR`/`v24.24`：**logcat 中无任何 stdout/stderr 标记**。结论：默认 CLI（nodejs-mobile 24.24.0 `libnode.so` + `liblegado_node.so`）在非 TTY 管道下 stdout/stderr 走正常 fd 1/2，不默认重定向到 logcat，宿主经管道可完整取得 |
| TTY 标志 | `stdoutIsTTY=false`、`stderrIsTTY=false`、`stdinIsTTY=false`、`stdout.fd=1`、`stderr.fd=2`、`argv0=<nativeLibraryDir>/liblegado_node.so` |
| CLI 产物格式 | `-p process.version` → stdout `v24.24.0`；`-v` → stdout `v24.24.0` |
| 退出码透传 | `-e "process.exit(7)"` → `exit=7`；stderr-only 用例 → `exit=3` 且 stderr 有 `ONLY_STDERR_CANARY_0d2e`、stdout 为空 |

### 2.1 附带观察：SELinux avc denied（未阻塞）

每次 Node 子进程启动时，logcat 会出现数条（约 3–5 条/进程）来自 `liblegado_node.` 的审计行：

```
avc: denied { search } for name="tests" dev="dm-55" ino=65540
  scontext=u:r:untrusted_app:s0:c217,c256,c512,c768
  tcontext=u:object_r:shell_test_data_file:s0 tclass=dir permissive=0
  app=dev.legado.probe.nodenative
```

未阻塞执行、不影响退出码与输出（全部用例 exit 与 stdout/stderr 正确），不是 stdout/stderr 转 logcat 的现象。推测为 Node 启动时探测某路径所致；探针未改任何 SELinux 策略（`permissive=0`，仅被审计拒绝）。

## 3. `--expose-internals` / `--require` / 内部模块导出实测（run2、run3）

### 3.1 argv 行为

| 用例 | 实测 |
|---|---|
| `liblegado_node.so --expose-internals -e <script>` | `exit=0`；`process.execArgv=["--expose-internals","-e","<script>"]`；`require('internal/modules/esm/loader')` 等 5 个内部模块**全部可用**（typeof `object`） |
| `liblegado_node.so --expose-internals --require /data/user/0/dev.legado.probe.nodenative/files/preload-probe.cjs -e <script>` | `exit=0`；预加载脚本先于主脚本运行（`globalThis.__PROBE_PRELOAD__` 在主脚本中可见，`ran=true`）；`execArgv` 依次列出 `--expose-internals`、`--require`、脚本绝对路径、`-e`、主脚本 |
| 对照：`liblegado_node.so -e <script>`（不带 flag） | 5 个内部模块 `require` 全部失败，`errorCode=MODULE_NOT_FOUND`，`Error: Cannot find module 'internal/modules/...'` |

说明：`--require` 的路径指向 app 私有目录 `files/preload-probe.cjs`（由探针从临时 APK 自有常量写入，不含任何用户数据/下载代码），绝对路径加载正常。

### 3.2 dsh 所需的 5 个内部模块（`--expose-internals` 下 `require` 全部 `ok:true`）

| 模块 | `Object.keys(...)`（探针截取） |
|---|---|
| `internal/modules/esm/loader` | `createModuleLoader`、`getOrInitializeCascadedLoader`、`isCascadedLoaderInitialized`、`register`（仅 4 个导出，均为 function；无 symbol） |
| `internal/modules/cjs/loader` | `kModuleSource`、`kModuleExport`、`kModuleExportNames`、`kModuleCircularVisited`、`initializeCJS`、`Module`、`findLongestRegisteredExtension`、`resolveForCJSWithHooks`、`loadSourceForCJSWithHooks`、`populateCJSExportsFromESM`、`wrapSafe`、`wrapModuleLoad`、`kIsMainSymbol`、`kIsCachedByESMLoader`、`kRequiredModuleSymbol`（截取前 15 个）。其中 function：`initializeCJS`、`Module`、`findLongestRegisteredExtension`、`resolveForCJSWithHooks`、`loadSourceForCJSWithHooks`、`populateCJSExportsFromESM`、`wrapSafe`、`wrapModuleLoad`；`Module._load` 为 function；`Module.prototype` 属性：`constructor`、`isPreloading`、`parent`、`load`、`require`、`_compile` |
| `internal/modules/helpers` | `addBuiltinLibsToObject`、`assertBufferSource`、`constants`、`enableCompileCache`、`flushCompileCache`、`getBuiltinModule`、`getCjsConditions`、`getCjsConditionsArray`、`getCompileCacheDir`、`initializeCjsConditions`、`loadBuiltinModule`、`makeRequireFunction`、`normalizeReferrerURL`、`stringify`、`stripBOM` |
| `internal/modules/esm/utils` | `registerModule`、`initializeESM`、`getDefaultConditions`、`getConditionsSet`、`shouldSpawnLoaderHookWorker`、`compileSourceTextModule`、`requestTypes` |
| `internal/modules/esm/resolve` | `decorateErrorWithCommonJSHints`、`defaultResolve`、`encodedSepRegEx`、`legacyMainResolve`、`packageExportsResolve`、`packageImportsResolve`、`packageResolve`、`throwIfInvalidParentURL` |

（以上为 `Object.keys(...).slice(0, 15)` / 全量列表；只说明该 Node 24.24.0 构建实际导出的键，不代表 dsh 对其内部形状的全部依赖。）

### 3.3 `require('node:module').registerHooks`

- `typeof mod.registerHooks === 'function'`，`hasOwnProperty(mod, 'registerHooks') === true`。
- 与 hook/register 相关的导出键：`registerHooks`、`register`。

### 3.4 ESM loader 的 `getOrCreateModuleJob`（重要）

| 取法 | 实测 |
|---|---|
| `require('internal/modules/esm/loader').getOrCreateModuleJob` | **`undefined`**（`hasOwn=false`，无 `*job*` 导出键）。`getOrCreateModuleJob` **不是** `internal/modules/esm/loader` 的模块导出 |
| `const l = require('internal/modules/esm/loader'); const inst = l.getOrInitializeCascadedLoader(); typeof inst.getOrCreateModuleJob` | **`function`**；`inst.constructor.name === 'ModuleLoader'`；实例自有键：`loadCache`、`isForAsyncLoaderHookWorker`、`allowImportMetaResolve` |
| `l.createModuleLoader()` 返回实例的 `getOrCreateModuleJob` | **`function`**（原型与上面同一组） |
| `Object.getOwnPropertyNames(Object.getPrototypeOf(inst))` | `constructor`、`createModuleWrap`、`executeModuleJob`、`eval`、`importSyncForRequire`、`loadAndTranslateForImportInRequiredESM`、`loadAndTranslateForRequireInImportedCJS`、`loadAndTranslate`、**`getOrCreateModuleJob`**、`import`、`register`、`resolveSync`、`load`、`validateLoadResult`、`importMetaInitialize`、`waitForAsyncLoaderHookInitialization` |
| 二进制字符串佐证 | `libnode.so` 内嵌 JS 源码里 `getOrCreateModuleJob` 出现 9 处，定义为 `ModuleLoader` 类方法 `getOrCreateModuleJob(parentURL, request, requestType)`（`#getOrCreateModuleJobAfterResolve` 为私有辅助）；`getOrInitializeCascadedLoader` 19 处、`registerHooks` 16 处 |

对适配的含义（事实层）：

- 官方 Node 24.24.0 CLI（`nodejs-mobile libnode.so` + 本项目 `liblegado_node.so`）在 Android 正常应用进程内可用官方 `--expose-internals` 打开内部模块 `require`，并用 `--require <绝对路径>` 预加载本地 JS 适配脚本，**不需要** 原生 addon `node-addon-require-builtin`、也无需改二进制。
- dsh 若按"从 `internal/modules/esm/loader` 模块导出取 `getOrCreateModuleJob`"的方式取用，会拿到 `undefined`；该函数在该构建中是 `ModuleLoader` 实例方法，需先 `getOrInitializeCascadedLoader()`（或 `createModuleLoader()`）再访问 `inst.getOrCreateModuleJob`。
- `require('node:module').registerHooks` 为可直接使用的函数。

## 4. 结论、限制与未验证项

结论（均为上述探针实测）：

1. 内置 Node **v24.24.0**（android/x64）在本 AVD 的 `dev.legado.probe.nodenative` 正常应用进程内可执行（root 无关，`extractNativeLibs=true` + `nativeLibraryDir` 直接 `ProcessBuilder`）：版本、架构、zstd（1.6.0，压缩/解压 roundtrip）、`node:sqlite`（DatabaseSync，内存库查询）、stdin 行读取与 stdout 行写出均通过。
2. CLI 默认 stdout/stderr 走普通管道 fd 1/2，**不**转 logcat；退出码透传；`-p`/`-v` 正常。宿主通过 `ProcessBuilder` 管道可完整拿到 stdout/stderr。
3. 模拟器与网络连通：`https://registry.npmjs.org/@deepseek-ai%2Fdsh/0.3.0-rc.3` 元数据 GET 返回 HTTP 200（9,337 B JSON，含期望的 name/version）；单次 fetch 约 3.5–3.7 s（冷启动 Node 另约 0.1–1.9 s/进程，run3 计时）。
4. `--expose-internals` 下 5 个 `internal/modules/*` 模块 require 全部可用；`--require <files 绝对路径 .cjs>` 预加载可用；无 flag 对照为 `MODULE_NOT_FOUND`。
5. `node:module.registerHooks` 存在；`getOrCreateModuleJob` 仅在 `ModuleLoader` 实例（`getOrInitializeCascadedLoader()` / `createModuleLoader()` 返回值）上是 function，不是 `internal/modules/esm/loader` 的模块导出。

限制与未验证（不可写成已通过）：

- 本探针是**独立临时包**，不是 Flutter 产品 APK；未验证产品 App 内 MethodChannel/启动路径，也未验证设备上的实际阅读 App。
- 未执行 dsh 本体（未下载/未安装/未运行任何 dsh 代码或依赖）；未验证 ESM loader 完整链路、loader hook worker 线程（`shouldSpawnLoaderHookWorker` / `waitForAsyncLoaderHookInitialization`）、`--import` 方式注册 loader、Node 权限模型/`--experimental-*` 与 dsh 全部启动参数。
- `node:sqlite` 只验证了 `:memory:`；未验证 app 私有目录落盘、WAL/journal 及 Android 存储权限相关行为。
- 未验证 `--expose-internals` 与 `--require` 之外的 CLI 参数、`NODE_OPTIONS`、`node:http` 服务器端口等。
- 设备端时钟与 npm registry 响应 `Date` 头相差约 57 s；如需依赖服务器时间的逻辑需注意。
- 每 Node 子进程启动产生 3–5 条 `avc: denied { search } for name="tests"` 审计（`shell_test_data_file`），未见功能影响；未尝试规避或放宽任何 SELinux 策略。
- AVD 中残留前序轮次安装的 com.termux（含未完成 proot-distro ubuntu），本轮未使用/未修改；`emulator-5554` 未触碰。

## 5. 复现路径与清理

临时构建与结果（不在仓库内）：

- `%TEMP%\legado-node-probe\out\legado-node-probe.apk`（已签名探针 APK）
- `%TEMP%\legado-node-probe\out\probe-result-run1.json`（基础 9 项）
- `%TEMP%\legado-node-probe\out\probe-result-run2.json`（含 `--expose-internals` 基础 3 项）
- `%TEMP%\legado-node-probe\out\probe-result-run3.json`（含 loader 实例形状）
- `%TEMP%\legado-node-probe\src\`（`AndroidManifest.xml`、`ProbeActivity.java`）、`lib\x86_64\`（三个 .so 副本，源为 `apps/reader/build/app/generated/embeddedNode/jniLibs/x86_64/`）

重装/运行（设备开着时；探针测试后已卸载）：

```powershell
adb -s emulator-5556 install -r "$env:TEMP\legado-node-probe\out\legado-node-probe.apk"
adb -s emulator-5556 logcat -c
adb -s emulator-5556 shell am start -W -n dev.legado.probe.nodenative/.ProbeActivity
Start-Sleep 30
adb -s emulator-5556 exec-out "run-as dev.legado.probe.nodenative cat files/probe-result.json" > probe-result.json
adb -s emulator-5556 uninstall dev.legado.probe.nodenative
```

场景启动 AVD（WSL 前台托管，端口 5556）：

```bash
exec ~/android-sdk/emulator/emulator -avd legado_partner_prep -port 5556 \
  -no-window -no-audio -no-boot-anim -no-snapshot -no-metrics -gpu swiftshader_indirect \
  -memory 4096 -cores 4
```

清理情况：探针包 `dev.legado.probe.nodenative` 已 `adb uninstall` 并确认 `pm list packages` 无残留；未改动仓库文件（仅新增本文件），未提交；`emulator-5556` 保持开机交下轮；`emulator-5554` 未触碰。

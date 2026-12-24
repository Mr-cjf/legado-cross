# Wave 7 / Android dsh npm 元数据核对：0.3.0-rc.3 → 0.3.0-rc.4

- 日期：2026-12-24
- 范围：只读核对一份临时 npm lock 中提升的 `@deepseek-ai/dsh-*` 包，与官方 npm registry 的 `0.3.0-rc.4` 精确版本公开元数据；新增本文件，未改动产品代码、脚本或测试。
- 未执行：`npm install`、tarball 下载/解包、Dart/Flutter 测试、构建、git 提交、使用用户数据或凭据。
- 性质：**元数据层面的依赖兼容性核对**，不是最终锁清单审计，也不构成 Android 真机/下载验收。

## 1. 结论摘要

| 事项 | 结果 |
|---|---|
| 核对包数 | 379 / 379 个提升的 `@deepseek-ai/dsh*` 包（含主包 `@deepseek-ai/dsh`） |
| rc.4 元数据获取 | 379 成功、0 失败（只取 `/<name>/0.3.0-rc.4` JSON，不下载 tarball） |
| `dependencies`/`optionalDependencies`/`peerDependencies` 差异（把同版 pin 归一化后） | **0 个包有差异**；新增 0、删除 0、范围变更 0 |
| `@deepseek-ai/dsh-*` pin | rc.4 共 1888 条（dependencies 872、peerDependencies 1012、optionalDependencies 4），**全部精确 pin `0.3.0-rc.4`**，无非规范值 |
| 第三方依赖范围 | 69 个包名、823 条边（dependencies 414、peerDependencies 409）；rc.3→rc.4 范围变更 **0**；对 lock 已安装版本全部满足（0 不满足） |
| 闭包 | rc.4 引用的 378 个唯一 dsh 子包全部在 lock 的 379 集合内；从主包可达：deps 359、deps+opt 361、deps+opt+peer 379，与 lock 集合完全相等（无新增、无缺失、无孤立） |
| 主包元数据（对照 `AndroidDshCatalog` 校验规则） | 全部满足：`type=module`、MIT、`bin={"dsh":"lib/bin.js"}`、exports 符合、`engines.node` 被 Node 24.24.0 满足、无 os/cpu/deprecated/peerDependencies、官方 tarball、规范 sha512 SRI、8 个第三方直接依赖与 `knownDependencyVersions` 一致且被满足 |
| `AndroidDshLock` 规则（主包 + 子包） | 归一化同版 pin 后全部一致；`isCompatible` / `validatePackageJson` 对 rc.4 主包成立 |
| `AndroidDshUpgrade._ManifestVerifier` 逐包模拟 | 377 / 379 通过；**2 个失败**为 `@deepseek-ai/dsh-cua-macos`（`os:["darwin"]`）与 `@deepseek-ai/dsh-cua-windows`（`os:["win32","linux"]`），因升级校验器拒绝非空 `os`/`cpu`。两包在 rc.3 元数据中同样带 `os`，**不是 rc.4 引入的差异**（见 §3.5） |
| 判断 | rc.3 → rc.4 在依赖声明层面**完全兼容**；rc.4 元数据满足 catalog/lock 校验规则，升级解析在依赖与元数据项上可接受 rc.4；唯一需注意的是全临时 lock 中两个平台限定 CUA 包与升级校验器的 `os` 拒绝规则冲突（与版本无关，取决于最终裁剪清单是否保留它们） |

## 2. 数据来源与可复现步骤

- 临时 lock（**非**最终 Android 裁剪清单）：系统临时目录 `%LOCALAPPDATA%\Temp\opencode\dsh-probe-20261224-a7f3\install\package-lock.json`，由 `{"name":"dsh-probe","private":true,"type":"module","dependencies":{"@deepseek-ai/dsh":"0.3.0-rc.3"}}` 解析得到；`lockfileVersion: 3`，`packages` 738 项（顶层 `node_modules/` 721 项，另含根与 1 个嵌套项 `node_modules/@deepseek-ai/libreoffice-kit/node_modules/fflate`）。其中提升到顶层的 `node_modules/@deepseek-ai/dsh*` 共 379 个（含主包），`version` 全部为 `0.3.0-rc.3`。
- 抓取：对上述 379 个包名请求 `https://registry.npmjs.org/<name>/0.3.0-rc.4`（`/` 编码为 `%2F`），`Accept: application/json`，并发 5，单请求超时 25 秒，最多 3 次尝试（404/400 不重试），响应上限 2 MiB，校验返回的 `name`/`version`。结果 379/379 成功，耗时约 254 秒。只取精确版本元数据，不下载 tarball。
- 比对（离线，读锁存 JSON）：
  1. **依赖声明归一化**：对每个包，把依赖表中"包名以 `@deepseek-ai/dsh-` 开头且值等于该包自身版本"的值替换为占位符，再逐字段比较 rc.3（lock 条目）与 rc.4（registry 元数据）的 `dependencies` / `optionalDependencies` / `peerDependencies`；同时统计非规范 pin（dsh-* 但值不等于自身版本）。
  2. **闭包**：以 rc.4 元数据从主包按依赖字段求可达集，与 lock 的 379 集合对比；并统计所有 dsh-* 引用名是否都在 lock 集合内。
  3. **第三方依赖**：列出 rc.4 所有非 dsh-* 的 `(包名, 字段)` 声明范围，与 rc.3 对比，并用 semver 范围检查 lock 中已安装版本是否满足。
  4. **规则模拟**：按 `apps/reader/lib/services/agent_host/android_dsh_upgrade.dart` 的 `_ManifestVerifier.verify`、`_parseBaselineDependencies`、`_verifyOptionalAware`、`_verifyPeerDependencies` 与 `android_dsh_catalog.dart` 的主包规则，对 379 个 rc.4 元数据逐项检查（见 §3.5 列表）。
- 临时产物（脚本、锁存 JSON、输出文本）仅位于系统临时目录，不入库；本文件不记录任何凭据或用户数据。

## 3. 核对数据

### 3.1 依赖声明差异：0

| 字段 | rc.3 边数（dsh 内部 / 第三方） | rc.4 边数（dsh 内部 / 第三方） | 归一化后差异 |
|---|---|---|---|
| `dependencies` | 872 / 414 | 872 / 414 | 0 |
| `optionalDependencies` | 4 / 0 | 4 / 0 | 0 |
| `peerDependencies` | 1012 / 409 | 1012 / 409 | 0 |

- 归一化后**没有任何包**在三个依赖字段上出现新增、删除或范围变化；dsh-* pin 重命名（`0.3.0-rc.3`→`0.3.0-rc.4`）在归一化比较中不计差异，但 1888 条 pin 在 rc.4 全部等于 `0.3.0-rc.4`，非规范 pin 0 条。
- 主包 `@deepseek-ai/dsh`：`dependencies` 98 项（90 个 dsh-* 精确 pin + 8 个第三方），`optionalDependencies` 为空，无 `peerDependencies`；rc.3 与 rc.4 依赖名集合与第三方范围完全一致。
- 主包 8 个第三方直接依赖（rc.4，均与 rc.3 相同）：`js-yaml ^4.3.2`、`commander ^15.0.0`、`@deepseek-ai/cordis ~4.2.1`、`@deepseek-ai/schemastery ~3.20.1`、`node-addon-require-builtin ^0.1.10`、`@deepseek-ai/cordis-plugin-timer ~1.3.1`、`@deepseek-ai/cordis-plugin-loader ~1.2.1`、`@deepseek-ai/cordis-plugin-include ~1.2.1`，与 `AndroidDshUpdatePolicy.knownDependencyVersions`（`android_dsh_catalog.dart`）的 8 个内置版本逐一对应且被满足。
- 仅有的 `optionalDependencies` 出现在 `@deepseek-ai/dsh-cua-mcp` 与 `@deepseek-ai/dsh-web-app`（均为 `dsh-cua-macos`、`dsh-cua-windows`，pin 到同版），rc.3/rc.4 一致。

### 3.2 主包元数据（对照 `AndroidDshCatalog` 主包校验）

| 字段 | rc.4 值 | 结论 |
|---|---|---|
| `name` / `version` | `@deepseek-ai/dsh` / `0.3.0-rc.4` | 符合 |
| `license` | `MIT` | 符合 |
| `deprecated` | 缺省 | 符合 |
| `type` | `module` | 符合（lock 不记录 `type`，rc.3 亦为 `module` 的规则前提） |
| `bin` | `{"dsh":"lib/bin.js"}` | 符合 |
| `exports` | `{"./lib/*":"./lib/*","./package.json":"./package.json","./profile-boot":{"default":"./lib/profile-boot.js","types":"./lib/types/profile-boot.d.ts"}}` | 含要求的三个映射，符合 |
| `engines.node` | `^24.22.3 \|\| >=26.13.1` | 被内置 Node `24.24.0` 满足 |
| `os` / `cpu` | 缺省 | 符合 |
| `bundledDependencies` | 无 | 符合 |
| `peerDependencies` | 无 | 符合（内置闭包不支持 peer） |
| `dist.tarball` | `https://registry.npmjs.org/@deepseek-ai/dsh/-/dsh-0.3.0-rc.4.tgz` | 官方规范地址 |
| `dist.integrity` | `sha512-oFCpk2UMNSwwVECCq7HIbOD7zwg7z9CXkaDKXhUd00AdsE7fG6WFd4P32AN+qmO+uwvloK5QqHMReu1823p37Q==` | 规范 sha512 SRI |
| `dist.fileCount` / `dist.unpackedSize` | `843` / `10885572` | 正整数 |
| `scripts` | 无 | 主包不声明生命周期脚本 |

### 3.3 与 `AndroidDshLock` 规则

- `validatePackageJson`（主包）：`version` 等于目标版本、`license=MIT`、`engines.node` 可满足、`bin` 恰为 `{"dsh":"lib/bin.js"}`、无 `bundledDependencies`、`dependencies`/`optionalDependencies` 经 `_expectedDependencyValue` 归一化后与 lock 基线一致——rc.4 主包全部成立。
- `isCompatible(package)`：主包 `dependencies`/`optionalDependencies` 的归一化闭包与 lock 基线一致——成立（98/98，optional 空）。
- 子包基线：`_parseBaselineDependencies` 把 lock 中等于基线的 dsh-* pin 映射为 `0.3.0-rc.4`、其余值保持不变；对 379 个包，映射后的基线 `dependencies`/`optionalDependencies`/`peerDependencies` 与 rc.4 元数据逐项相等（§3.1），即子包无需任何额外规则适配。

### 3.4 第三方依赖与闭包

- rc.4 中非 `@deepseek-ai/dsh-*` 的依赖声明：69 个唯一包名、74 个 `(包名, 字段)` 组合、823 条边；rc.3→rc.4 范围字符串零变化；对 lock 中已安装版本做 semver 范围检查全部满足（0 不满足/无法解析）。
- lock 中 dsh 条目字段分布：`version`/`resolved`/`integrity`/`license` 379、`dependencies` 263、`peerDependencies` 377、`peerDependenciesMeta` 32、`optionalDependencies` 2、`optional` 2、`os` 2、`bin` 1、`engines` 1、`hasInstallScript` 1；`license` 全为 `MIT`。
- rc.4 闭包：dsh-* 引用 378 个唯一子包，全部在 lock 集合内；从主包可达（仅 `dependencies`）359、（`dependencies`+`optionalDependencies`）361、（再加 `peerDependencies`）379，与 lock 的 379 集合双向相等。

### 3.5 与 `AndroidDshUpgrade._ManifestVerifier` 逐包模拟

对 379 个 rc.4 元数据逐项模拟升级校验器的检查：`name`/`version`/`license` 精确、`deprecated` 空或字符串空、无 `bundledDependencies`/`bundleDependencies`、`dist.tarball` 为规范官方 URL、`dist.integrity` 为规范 sha512 SRI、`unpackedSize`/`fileCount` 正整数、`os`/`cpu` 缺省或空列表、`engines` 结构及 `engines.node` 被 Node `24.24.0` 满足、依赖名合法、dsh-* 依赖为规范精确版本、第三方依赖满足 `_isRegistrySpec`、`peerDependenciesMeta` 结构（只允许已声明 peer 的 `optional` 布尔）、`dependencies`/`optionalDependencies` 的 optional 感知比较、`peerDependencies` 精确比较。

- 结果：**377 / 379 通过**；基线（lock 条目）解析错误 0。
- 失败 2 个，原因均为 `os` 限制被校验器拒绝：
  - `@deepseek-ai/dsh-cua-macos`：`os: ["darwin"]`，rc.4 `dist.unpackedSize=7730320`、`fileCount=173`；
  - `@deepseek-ai/dsh-cua-windows`：`os: ["win32","linux"]`，rc.4 `dist.unpackedSize=5290134`、`fileCount=86`。
- 这两包在 lock 中是 `dsh-cua-mcp` 与 `dsh-web-app` 的 `optionalDependencies`（lock 条目标 `optional: true` 并带相同 `os`），位于主包 deps+opt 闭包内。rc.3 元数据同样带上述 `os`（§3.1 元数据对比中 `os`/`cpu` 零差异），因此该失败**与 rc.4 无关**，任何目标版本都会触发。
- 其余元数据项：`engines.node` 仅主包声明；`peerDependenciesMeta` 32 个包结构合规；全部 379 包 dsh-* pin 均为规范版本 `0.3.0-rc.4`，无 `deprecated`、无 bundled 依赖。
- 对验收的影响：
  - 若最终 Android 裁剪清单不包含 `dsh-cua-macos` / `dsh-cua-windows`（Android 不使用 darwin/win32/linux 的 CUA 包），升级目标为 377 个，全部通过校验器，rc.4 升级在元数据层面无障碍。
  - 若最终裁剪清单保留这两个包，`AndroidDshUpgrade.resolve` 会在它们上抛出 `AndroidDshCatalogException`（`os restrictions are not allowed`）——这是既有校验规则与平台包的关系，rc.3 锁同样受影响，不是 rc.4 引入的回归；需由裁剪清单或规则决策处理。

### 3.6 其它元数据差异（非依赖，记录备查）

- `type`：lock 不记录该字段；rc.4 379/379 个包均为 `module`。
- `scripts`：rc.4 有 110 个包声明构建脚本（多为 `bundle`/`watch`），1 个包含安装生命周期脚本——`@deepseek-ai/dsh-subprocess-local` 的 `postinstall: node scripts/ensure-spawn-helper.mjs`。lock 的 `hasInstallScript` 在 rc.3 仅记录该包为 `true`；rc.4 全量元数据未带 `hasInstallScript` 字段，但 `scripts.postinstall` 仍在，因此由 rc.4 tarball 生成 lock 时该标记预期仍为 `true`。Android 解包不执行 npm 脚本（`android_npm_archive.dart` 规则），此项不影响校验。
- `bin`、`engines`、`license`、`os`、`cpu`、`deprecated`：rc.3↔rc.4 无差异（两个 CUA 包的 `os` 亦相同）。

## 4. 限制与注意事项

- **全临时 lock ≠ 最终裁剪清单**：本次比对基于完整的临时 npm 解析结果（738 包，含非 Android 平台可选包与全部 379 个 dsh 包）；最终随 APK 的 `assets/dsh/android-dsh-lock.json` 尚未生成且会裁剪平台/非必需包。本核对只证明"去同版 pin 后依赖声明零变化 + rc.4 元数据满足现有校验规则"，不替代最终裁剪清单的闭包、许可与完整性审计。
- 只核对 registry 公开元数据，未下载/解包 tarball，未验证 tarball 内 `package.json` 与元数据是否逐字节一致。
- 规则模拟以 Python 按源码逐项重写，不是实际运行 Dart/Flutter 测试；未执行构建或真机验收。
- 临时 lock 本身非仓库资产，本文件只记录其来源与统计口径，不复制其内容。

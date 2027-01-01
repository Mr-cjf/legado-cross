# AGENTS.md

## 项目定位
`legado-cross`：独立、非官方的跨平台阅读客户端（Flutter 重写），兼容 Legado 书源格式，集成外置 dsh Agent 与内嵌 dsh Agent 宿主。**当前 Wave 1–5 已完成，Wave 6 发布验收进行中（Android 模拟器已验证（现版三态面板见 `docs/evidence/wave-6/android-current.md`）、Windows 部分验证（隔离沙箱脚本 GUI 与渲染截图部分完成，原版人工签字仍缺）、iOS/macOS/Linux 待验证、HarmonyOS 条件可行（ohos 工程已随 main 入库；待 Flutter-OH/CLT 与真机验证）），Wave 7 内嵌 dsh 宿主 Windows 实现 + 本地 stub 自动验收与真实官方 DeepSeek 模型单次验收已完成（Android 内置 PRoot 未采纳；iOS/macOS/Linux/HarmonyOS 应用内嵌未验证）；Wave 7 验收后新增 Windows x64 受管运行时应用内独立更新/回退，已通过两版受管更新独立测试（`docs/evidence/wave-7/windows-update-smoke.md`，夹具旧基线 `0.2.2rc2`→官方 `0.3.0rc2`，仓库基线仍 `0.3.0rc2`）。**Android 单 APK 内嵌 dsh（模拟器专用 debug 入口已通过，正式入口 release APK 已通过模拟器 UI 验收，真实 API 模型与 ARM 真机待验收）**：生产代码走随包 digidem/nodejs-mobile v24.24.0-0（Node v24.24.0，`scripts/dsh/android_node/build_android_node.py` 生成）+ 官方 npm 纯 JS `@deepseek-ai/dsh`（`sdk-minimal`），rc.3 锁清单 `apps/reader/assets/dsh/android-dsh-lock.json` 已落盘（当前权威清单与依赖表见 `docs/evidence/wave-7/android-js-dependencies.md`，含 `sdk-minimal`、`undici`，`node-addon-*` 不安装）；阶段 4（最终锁）已在 Windows 临时副本通过 Android 安装/更新代码验证（非手机设备结果，见 `docs/evidence/wave-7/android-npm-install-smoke.md` 阶段 4；早期阶段 3 作为历史保留），支持独立检查更新与回退；用户只需安装阅读一个 APK，不另装 Termux/Ubuntu/伴侣、无配对，模型在应用内配置（可恢复默认 `DEEPSEEK_API_KEY` 凭据，不迁移/不删旧 Key），进程内可切换会话，重启后本地记录可看但上下文不可恢复、需新建会话，SDK 仅接阅读 MCP；Android 16 x86_64 模拟器（emulator-5556）已用专用 debug 入口通过真实 AppRuntime、内置 Node、官方 npm 干净安装、真实 MCP `list_sources`（本地模拟模型）、rc.3→rc.4→回退 rc.3 与退出释放 PID/端口（`docs/evidence/wave-7/android-single-app-smoke.md`）；正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、仅本地验收、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证）；新版构建 v3 APK 已通过静态检查（`docs/evidence/wave-7/android-single-app-build.md` 第 12 节），仍 debug 签名；现有 Android 设备实测证据单列，不构成官方 Android 支持，以往 Android 模拟器证据（旧版阅读/三态面板与独立 Node 探针）和旧 Termux + 伴侣实验与 PRoot 探针不作为本路线验收依据。** 详见 `docs/roadmap.md`、`docs/architecture.md` §2.5、`docs/agent-integration.md` §11、[dsh-updates.md](docs/dsh-updates.md)、[android-dsh.md](docs/android-dsh.md)。

本文件是所有 Agent 与贡献者共用的协作指引，维护查阅入口和协作流程；通用规则正文在 `docs/standards/` 与 `docs/versions/` 中单处维护，项目专属的工程命令、文件归属、构建入口、许可与验收规则在本文件下方维护。按下表加载本次任务适用的文档，多个条件同时满足时一并适用；已读取且仍有效的内容直接复用，任务或规则变化时补读相关部分。

| 任务 | 必读文档 |
| --- | --- |
| 修改文件、执行命令或仓库操作 | [工作区与信息保护规范](docs/standards/workspace.md) |
| 编写需求、调整功能、创建或合并分支 | [版本与功能分支规范](docs/versions/README.md)，以及当前分支对应的需求文档 |
| 提交、推送、合并或发起 PR | [Git 工作流规范](docs/standards/git-workflow.md)，核对操作授权 |
| 生成提交信息或提交代码 | [Git 提交 skill](.agents/skills/git-commit/SKILL.md) |
| 修改配置、环境变量或发布流程 | [配置与发布规范](docs/standards/configuration-release.md) |
| 接入外部服务或第三方集成 | [外部系统接入规范](docs/standards/external-integrations.md) |
| 验证改动、交付结果或评审 | [验证与交付规范](docs/standards/verification.md) |

项目现状与本机操作见根目录的 `README.md`；贡献者上手见 [CONTRIBUTING.md](CONTRIBUTING.md)，更多查阅说明见[规范索引](docs/standards/README.md)。需求文档定义范围，技术设计定义实现约束，实施计划记录任务与证据。

## 项目配置

分支角色、目标分支、保护名单、PR 对比基线、验证命令和发布命令必须由目标项目配置声明（见 `.project-standards.yml`）；没有声明时停在预览或要求确认，不得根据分支名称或目录名猜测。默认分支 `main` 是功能分支拉出与同步的基线；保护分支名单 `main` 中的分支受保护，命中时停止写操作，除非项目规范和用户授权都明确允许。验证命令 `pwsh -NoProfile -Command 'Set-Location -LiteralPath apps/reader && flutter analyze --no-pub'` 只记录在配置中（原 `flutter test --no-pub` 已不适用：Flutter 测试代码已于 2027-01-02 按用户要求删除，属历史记录），不在初始化或模板替换阶段执行，执行时按用户授权与项目规范。项目配置文件只允许非敏感的项目元数据和命令。

## UI 交互变更：设计稿先行（强制）

涉及 **UI 交互**（界面布局、组件、交互、动效、响应式、样式等；Web 原型 `docs/design/modu-ui-handoff/prototype/` 与 Flutter 客户端 `apps/reader/` 均算）的任何变更，必须按下列顺序执行，不得跳步：

1. **设计稿先行**：先在 `docs/design/modu-ui-handoff/<feature>/` 产出 UI 设计稿——`index.html`（可交互稿）+ `README.md`（设计依据、多端自适应、亮/暗主题、无障碍、待确认项），提交用户审阅。此时只允许写设计稿目录。
2. **用户确认**：只有用户明确确认「UI 稿没有问题」后，才能进入实现。
3. **实现**：确认后改 Web 原型 / Flutter 客户端 / 回写规范。
4. **禁止项**：用户确认前不得修改业务代码或原型（`apps/reader/`、`docs/design/modu-ui-handoff/prototype/` 均算），不得以「先实现、待确认」推进。
5. **不适用**：纯非 UI 改动（仅业务逻辑、数据、构建、文档等）不受本节约束。
6. **违反即返工**：未按本节流程的交付视为未完成，按返工处理，不进入验收。细则见 [UI 规范](docs/design/modu-ui-handoff/visual-spec.md) §14「UI 交互变更流程（强制）」。

## 执行工作流

主代理负责组织、审核、跟踪和最终交付。问答直接回答，文档等简单改动采用简短计划与自检；复杂或跨模块任务按以下五步推进。

1. **明确交付**：确定当前有效的目标、交付物、影响范围和验收标准，区分本次要完成的内容与后续事项。
2. **调查取证**：按需定位代码、文档和适用规范，复用仍有效的事实与已审方案；独立调查可并行，有数据依赖时顺序推进。
3. **形成方案**：依据当前需求、已核实事实和本次任务及阶段适用的规范，列出改动项和验证方式；在方案阶段就设计并行协作，明确识别可并发子任务、前置依赖与依赖关系、执行批次、共享资源与写入冲突及验收方式，不等到执行阶段才临时考虑；将规范约束、执行前提、授权范围和检查要求落实到对应步骤并引用来源。主代理审核需求覆盖、规范符合性、分工、并行条件与写入范围，再建立任务清单；规范冲突或前提缺失按“命令与 Git 操作限制”处理。
4. **按批执行**：前置依赖完成后启动下一批，状态按事实记录为 pending、in_progress、completed、blocked 或 cancelled，用工具或文字均可；任何阶段收到需求变化时，按下节同步修订当前正在执行的方案，再恢复受影响的工作。
5. **汇合验收**：执行者提供实际改动、关键证据、构建或测试等检查结果及未完成项；主代理对照当前有效的验收标准，按影响范围整合验证，公共接口、权限等边界按风险安排独立审查。失败先定位原因，再最小修复并复验；通过验收才标记完成。

结束前核对任务状态，交付改动、验证结果和剩余阻塞；待完成项标为 pending 或 blocked，已取消或被替代项注明原因和去向，不保留虚假的 in_progress。

## 需求新增与调整

用户在任何阶段追加消息时，主代理先判断其用途。进度询问或解释请求先回答，再继续当前任务；澄清、补充、修改、优先级调整或取消需求按以下流程处理，混合消息分别识别。只有用户明确取消或替代时才撤销原目标，其余消息结合原目标理解。

1. **明确变化**：同一事项以用户最新明确要求为准，列出新增、修改、取消的内容，确认仍有效的约束与新的验收条件。要求已清楚时直接推进；仅对会影响目标、范围或关键选择的未决歧义与冲突澄清，已有授权仍在覆盖范围内有效。
2. **评估影响**：检查变化对需求、设计、接口与数据、实现、配置部署、任务依赖及验证的影响，同时检查待执行、在执行和已完成的工作。说明哪些保留、修改、新增、取消或被替代；原有证据只在前提仍成立时复用。取消或替代时，确定已有代码、接口、数据和部署的保留、兼容、撤回或清理安排，按保护与授权要求执行。
3. **处理在途工作**：在安全边界暂停与新要求冲突的执行，阻止依赖旧结论的后续任务启动；无关工作继续。向受影响的执行者更新目标、约束和验收条件，确认其采用新范围，或停止旧任务后重派。更换写入者前确认旧执行者停止写入并完成交接，保留已有改动。无法即时停止的后台任务，其结果按新要求重新核验后才能纳入，不直接沿用旧结论。
4. **选择返回步骤**：返回最早失效的步骤，完成其必要后续检查后继续：目标、范围或验收变化回到“明确交付”；事实或约束不足回到“调查取证”；方案或依赖变化回到“形成方案”；仅实现偏差回到“按批执行”；仅验证证据不足回到“汇合验收”。无关步骤和仍有效成果保持，不要求整条流程重做。
5. **更新当前执行方案**：主代理将已明确的需求变化同步合入当前正在执行的方案，按“形成方案”重新核对新范围及阶段适用的规范，据此修订受影响的技术设计、执行步骤、任务依赖与批次、分工和验收条件；按版本规范同步需求正文、实施计划及实际使用的任务清单，并交接给相关执行者。方案正文与执行清单反映最新安排，变更记录保留调整依据。已完成但受影响的任务重新打开或建立关联后续任务；取消或被替代的任务明确标记，保留历史记录。工具缺少对应状态时用文字说明，不将取消记为完成。
6. **恢复执行并验收**：受影响工作恢复前，主代理核对当前方案、任务清单和执行者指令已同步一致，按更新后的方案继续执行；无关工作可持续推进，不增加固定的用户审批环节。按新条件验证变更及受影响的既有行为，依据验证规范判断旧结果是否仍适用；交付时说明变化、最终范围、实际验证与未完成项。

记录和评审深度按实际影响决定，不只看用户称其为“补充”还是“修改”。不改变行为、范围和验收的文案或澄清可简要处理与自检，无需另建需求、设计和计划；跨模块、接口、数据或验收变化须保留可追溯的影响与处理记录。需求的文档和分支归属按版本规范处理，新增需求不自动扩大 Git 写操作、发布或外部操作的授权；仅暂停超出授权的操作，其余已授权工作继续。

## 并行协作

- 主代理按职责和实际可用能力选择执行者，不绑定工具、名称或人数；接到多步骤或多交付任务时，必须先拆解为边界清楚、可独立验收的子任务，并标明依赖关系、输入、允许写入范围、交付物和验收标准；不要为了并行而拆碎本来不可独立完成的工作。
- **必须并发**：存在两个或两个以上当前即可启动、彼此没有输入依赖且不会争用同一可变资源的子任务时，主代理必须并发委派，不得仅因习惯或方便而串行处理。按依赖关系分批：先并发执行当前可启动的任务，依赖满足后再启动后续任务；不依赖某项结果的工作不得无故等待。
- **写入冲突**：同一文件、共享生成物或可变环境同时只允许一个写入者。能够隔离的工作应明确分配不同文件或工作区；无法隔离时，相关任务必须串行交接。
- **委派交接**：每项任务都要提供目标、已有证据、相关路径、允许修改范围、约束、预期交付物和验收标准。不要只给子代理一个宽泛标题。
- **跟踪与验收**：主代理负责追踪所有子任务，区分已委派、已返回、待验收和已完成；自动通知只触发结果检查，不代表验收通过，不轮询。子代理报告完成不等于验收通过，主代理必须检查结果、处理冲突并验证整体交付。只有当前确实没有可推进的独立工作时才等待，不重复委派仍在运行的任务；等待时继续独立工作，关键任务失败先调整或重派，说明阻塞，不越过未完成依赖。
- **例外**：只有任务确实不可拆分、存在依赖或写入冲突，或宿主的子代理能力/并发额度确实不可用时，才串行处理；说明具体原因，不要默默退回串行。

## 命令与 Git 操作限制

- 命令遵守工作区与信息保护规范；Git 写操作按 Git 工作流规范核对用户已有明确授权。已有授权内继续推进，仅缺少关键目标、范围决策或需要扩大授权范围时澄清，文档和 skill 入口不自动授权操作。
- Git 提交、推送、合并、创建 PR 等写操作须用户明确授权；生成提交信息或执行提交前读取 [Git 提交 skill](.agents/skills/git-commit/SKILL.md)，skill 入口本身不授权 Git 写操作，未获授权时仅提供预览或建议。
- 主题规范定义约束，skill 提供执行步骤，按任务及阶段同时适用。冲突或前提缺失时报告依据，停止依赖该前提的操作，继续可独立完成的工作。
- 保留已有修改与运行数据，保护敏感信息，按事实报告状态。工具专用入口只引用本文件；主题规则或技能正文单处维护，新增或变更时同步查阅入口与相关引用。

### 提交前清理无关测试代码（强制）

提交、推送前必须审查本次全部测试代码改动：只保留与当前工作分支业务（本次需求及其受影响的回归面）相关的测试；**与当前分支业务无关的测试代码必须直接删除，不得随提交带入**。

- **保留**：验证本次需求、或验证本次改动所影响回归面的测试（含其专属测试夹具与数据）。
- **删除**：其他业务 / 其他分支的测试、与本改动无关的测试夹具、无意义走过场的测试；不得以「顺手保留」「以后可能有用」为由随提交带入。
- **删除后复验**：删除后重跑受影响测试，并记录实际执行的命令与结果。
- **提交信息**：注明本次删除了哪些无关测试（文件或用例名）。

## 工程命令
在 `apps/reader` 目录执行：
```powershell
flutter pub get
flutter analyze
flutter run -d windows
```
- **Flutter 测试代码已按用户要求删除（2027-01-02）**：`apps/reader/test`、`apps/reader/test_driver` 不再存在，不再运行 `flutter test`；`flutter analyze`（`flutter analyze --no-pub`）仍是静态门禁。Python 测试（仓库根 `test/`、`scripts/` 下，如 `python3 -m unittest discover -s scripts/dsh -p 'test_mobile*.py' -v`）不受影响，按下方命令运行。
- 本机 Flutter：PowerShell 下为 `$env:USERPROFILE\sdk\flutter-3.50.1\bin\flutter.bat`（cmd 为 `%USERPROFILE%\sdk\flutter-3.50.1\bin\flutter.bat`），PATH 可用；scoop 侧另有旧版 3.44.7，默认使用 3.50.1。
- 构建锁被占用时不要删除锁文件或并发硬跑；等待 30–60 秒重试一次，仍失败则报告。
- 默认离线 Python 测试不联网、不调用模型；下列 Flutter 验收测试文件与命令均为历史记录（Flutter 测试代码已于 2027-01-02 按用户要求删除，不再运行）：各自有独立开关、默认 skip，不要在任何命令或文件中填写真实密钥：
  - stub 验收 `apps/reader/test/integration/embedded_agent_acceptance_test.dart`（测试文件已删除，历史记录）：仅 `LEGADO_ACCEPTANCE=1` 时运行（会联网从官方 PyPI 下载 runtime，用本地 stub 模型，不触碰真实数据目录）。
  - 真实模型验收 `apps/reader/test/integration/embedded_agent_real_model_test.dart`（测试文件已删除，历史记录）：后续新版脚本**必须显式 `LEGADO_REAL_ACCEPTANCE=1` 且由进程环境注入 `LEGADO_REAL_API_KEY`**（缺失直接失败，不读取任何本机凭据文件，也已移除 `LEGADO_REAL_CREDENTIALS_FILE` 路径开关）；测试内存 store 只读、经 dsh 子进程 `DEEPSEEK_API_KEY` 使用，正式 App 凭据流程不变。2026-12-23 的 7M 历史实测为旧版脚本行为（从 dsh 的 `~/.dsh/.credentials.yaml` 只读进测试进程内存，属当次执行事实，未证明来自 CC Switch），与后续运行方式不同。
  - Windows 双版本验收 `apps/reader/test/integration/runtime_update_acceptance_test.dart`（测试文件已删除，历史记录）：仅 `LEGADO_RUNTIME_UPDATE_ACCEPTANCE=1` 时运行（原在 `apps/reader` 下执行 `flutter test test/integration/runtime_update_acceptance_test.dart`，现已不再执行）；用临时旧版 `0.2.2rc2` 夹具与真实官方新版 `0.3.0rc2` wheel 覆盖 stage/activate/回退，会访问官方 PyPI 并真实启动 runtime，只做 `--version` 与 `initialize`→`shutdown`，不发送 session/query、不调用模型；可用 `LEGADO_RUNTIME_UPDATE_WORK`、`LEGADO_RUNTIME_UPDATE_CACHE`、`LEGADO_RUNTIME_UPDATE_EVIDENCE_DIR` 指定独占工作目录、已验证 wheel 缓存与报告目录。已通过两版受管更新独立测试（证据 `docs/evidence/wave-7/windows-update-smoke.md`，旧版仅测试夹具，不代表 App 已发布更新）。
  - 旧伴侣互通验收（历史存档，非 Android 单 APK 路线）`apps/reader/test/integration/mobile_bridge_interop_test.dart`（测试文件已删除，历史记录）：默认 skip；由仓库根执行 `python3 scripts/dsh/mobile_interop_smoke.py --run-dart` 创建独立沙箱并设置 `LEGADO_MOBILE_INTEROP=1`、`LEGADO_MOBILE_INTEROP_SANDBOX` 后触发。使用真实 `mobile_bridge.py` + 假 runtime 验证 Flutter 与 Python 伴侣的 TLS/配对/启动/更新回退互通，不联网、不调用模型、不读取用户数据或真实密钥；Android 单 APK 路线无需配对（旧伴侣证据 `docs/evidence/wave-7/legacy-mobile-bridge.md`、`mobile-runtime-update-smoke.md` 仅作历史存档）。
  - Python 手机脚本测试（Ubuntu/仓库根）：`python3 -m unittest discover -s scripts/dsh -p 'test_mobile*.py' -v`；默认全部离线（假 wheel，网络与版本探测由 mock 注入），桥测试需要 `openssl`。在线核对官方 PyPI 仅在显式开关下运行：`LEGADO_TEST_PYPI=1 python3 -m unittest scripts/dsh/test_mobile_runtime.py -v`。
  - 详见 `docs/agent-integration.md` §11.6、`docs/dsh-updates.md` §7.1；证据 `docs/evidence/wave-7/acceptance-k.md`、`acceptance-real-model.md`、`mobile-linux-smoke.md`。
- Android 单 APK 内嵌 dsh 的离线单元测试（历史记录；Flutter 测试代码已于 2027-01-02 按用户要求删除，不再运行 `flutter test`）：原 `android_dsh_catalog_test.dart`、`android_dsh_dependencies_test.dart`、`android_dsh_lock_test.dart`、`android_dsh_tree_test.dart`、`android_node_launcher_test.dart`、`android_npm_archive_test.dart`、`android_npm_dsh_packages_test.dart` 覆盖范围不联网、不调用模型、不启动 Node；真机端到端与真实 npm 下载/更新/回退未纳入默认测试。构建脚本 `scripts/dsh/android_node/build_android_node.py` 只依赖 Python 标准库。
- `apps/reader/assets/dsh/runtime-manifest.json` 与 `scripts/dsh/runtime-manifest.json` 须保持逐字节一致（原由测试校验；测试代码已于 2027-01-02 按用户要求删除，改人工核对）；桌面内嵌 runtime 不随仓库/安装包分发。Android 不读取该清单，改用 APK 内置 Node v24.24.0 与官方 npm `@deepseek-ai/dsh`（`sdk-minimal`）；rc.3 锁清单 `apps/reader/assets/dsh/android-dsh-lock.json` 已落盘（基线 `0.3.0-rc.3`，当前权威清单与依赖表见 `docs/evidence/wave-7/android-js-dependencies.md`，含 `sdk-minimal`、`undici`，`node-addon-*` 不安装）；阶段 4（最终锁）已在 Windows 临时副本通过 Android 安装/更新代码验证（非手机设备结果，见 `docs/evidence/wave-7/android-npm-install-smoke.md` 阶段 4；早期阶段 3 作为历史保留）；规则见 `docs/dsh-updates.md` §7，证据 `docs/evidence/wave-7/android-js-dependencies.md`）。

## 文件归属
- `apps/reader/`：Flutter 客户端工程（UI、平台壳、本地服务接入）。
- `docs/`：架构、许可、平台矩阵、路线图等设计文档；`docs/standards/` 协作规范；`docs/versions/` 版本与功能分支需求文档；`docs/evidence/` 验收证据。
- `scripts/`：六端构建入口（`build.ps1` Windows/PowerShell、`build.sh` macOS/Linux/Git Bash）。
- `.github/workflows/`：CI 定义（`ci.yml`：只在 push `main` 与手动 `workflow_dispatch` 触发发行构建（非文档改动全量五端发行，含 iOS 安装包；纯文档不打包），不运行任何测试与静态检查，Android 正式签名复用 `android-signing.yml`；`release-auto.yml`：自动发布正式版 Release，其中 `notarize-macos` 对自动构建产出的 unsigned macOS 包做签名与公证；`flutter analyze` 与 Python `unittest` 测试仍在仓库中，需本地手动运行；Flutter 测试代码已于 2027-01-02 按用户要求删除，`flutter test` 不可用）。
- `docs/standards/`、`docs/versions/`、`.agents/skills/git-commit/`、`CONTRIBUTING.md`、`.project-standards.yml`、工具入口 `CLAUDE.md`/`GEMINI.md`/`CODEX.md`/`OPENCODE.md`：引入自 `project-standards-template` 的协作规范、需求规范、提交技能与配置（详见 `THIRD_PARTY_NOTICES.md`）。带上游托管标记（`managed-by` 为 `project-standards-template`）的文件按上游版本维护；根 `AGENTS.md`、`README.md`、`.gitignore` 为项目融合改写、不带该标记。
- 根目录：`LICENSE`、`README.md`、`THIRD_PARTY_NOTICES.md`、`AGENTS.md`、`CONTRIBUTING.md`、`.project-standards.yml`、`.gitignore`、`.editorconfig`、`.gitattributes`。
- 后续引擎代码建议放在 `packages/`（纯 Dart），与 UI 解耦；新增顶层目录需同步更新 README 与本文件。

## 构建入口
```powershell
pwsh scripts/build.ps1 -Platform android   # Android debug APK；engine 制品源缺失时自动回退官方源
pwsh scripts/build.ps1 -Platform windows   # Windows debug
# 平台取值：android | ios | windows | macos | linux | harmony（-Mode debug|release，-TargetPlatform 透传）
```
- macOS/Linux：`scripts/build.sh <platform> [debug|release] [target-platform]`。
- HarmonyOS：需 Flutter-OH SDK（`FLUTTER_OHOS_SDK`）+ DevEco 工具链（`DEVECO_SDK_HOME`/hvigorw/ohpm）+ `apps/reader/ohos` 工程，当前条件可行（ohos 工程已随 main 入库；待 Flutter-OH/CLT 与真机验证），详见 `docs/platform-matrix.md`。
- Android 注意：本机 `FLUTTER_STORAGE_BASE_URL` 指向的清华镜像缺少 3.50.1 engine 制品，构建脚本会自动回退 `https://storage.googleapis.com`；手工执行 `flutter build apk` 时需临时设置该环境变量。
- Android 内置 Node 运行器构建依赖（Gradle 任务 `buildEmbeddedNode`，preBuild 前调用 `scripts/dsh/android_node/build_android_node.py`，只依赖 Python 标准库）：
  - Python 3.10+：`LEGADO_PYTHON` 或 PATH 中 `python`/`python3`；缺失或版本过低时 `scripts/build.ps1` 给出警告提示，Gradle 侧同样失败提示。
  - Android NDK：`ANDROID_NDK_HOME` / `ANDROID_NDK_ROOT` / `NDK_HOME`，或 `ANDROID_HOME`/`ANDROID_SDK_ROOT`/`local.properties` `sdk.dir` 下的 `ndk/`（优先 28.2.13676358，其余按版本倒序）；脚本用它编译 `liblegado_node.so` 并取 `libc++_shared.so`。
  - Node 缓存：nodejs-mobile 归档 `v24.24.0-0`（固定大小与 SHA-256，从 GitHub Releases 下载）；默认缓存在 `%LOCALAPPDATA%\legado-cross\nodejs-mobile`（非 Windows 为 `~/.cache/legado-cross/nodejs-mobile`），可用 `LEGADO_NODEJS_MOBILE_CACHE` 覆盖，支持 `--download-only` 预取；下载需联网，未缓存时首次构建会下载约 75 MB。
  - ABI 默认 `arm64-v8a`/`x86_64`/`armeabi-v7a`（minSdk 24）；`libc++_shared.so` 与 `liblegado_node.so` 通过 `jniLibs` 以 legacy packaging 随 APK 打包。
- `apps/reader/pubspec.lock` 需要入库；签名材料、`local.properties`、`.env*` 不入库。

## 试用版发布
- 一个独立可验收的功能或 Bug 修复通过相关验证后，就单独发一个 GitHub 试用版（pre-release），不攒多项一起发；发版仍按现有流程与授权人工执行，不自动发版（`ci.yml` 只产出 CI artifact，不含 `gh release` 步骤）。
- 发布前按 [app-self-update 发布与维护说明](docs/versions/app-self-update/README.md) 与 [background-app-update](docs/versions/background-app-update/README.md) 的检查项执行：`preview-<7位提交>` 与独占行版本标记、Android 版本与构建号递增、同包名与签名、五端发行产物与校验、公开链接实测、同步 `updates/preview.json` 和下载入口。
- **五端发行产物**（Android/Windows/Linux/macOS/iOS；Release 资产名固定，均由 CI 各 release job 产出 artifact 并各自附带 `SHA256SUMS.txt`；多端发布时用 `python3 scripts/merge_checksums.py --output SHA256SUMS.txt INPUT...` 合并为单一 `SHA256SUMS.txt`）：
  - `legado-cross-android.apk`（Android，正式签名由 `android-signing.yml` 门禁）；
  - `legado-cross-windows-x64.zip`（Windows x64，平铺结构、无顶层目录、解压即用；打包脚本 `scripts/package_windows.py`）；
  - `legado-cross-macos-universal.zip`（macOS，顶层为 `legado_cross.app/`；打包脚本 `scripts/package_macos.py`；`ci.yml` 的 `build-macos-release` 只产出未签名包，artifact 名带 `-unsigned`，正式发行前由 `release-auto.yml` 的 `notarize-macos` 签名、公证并重打包）；
  - `legado-cross-linux-x64.tar.gz`（Linux x64，无顶层目录、保留可执行权限；打包脚本 `scripts/package_linux.py`）；
  - `legado-cross-ios.ipa`（iOS，未签名 IPA 需自行用 AltStore/Sideloadly 等重签安装；打包脚本 `scripts/package_ios.py`；未签名时 artifact 追加 `-unsigned`）；
  - `SHA256SUMS.txt`（覆盖全部已发布资产）。
- **CI 触发与产物**（`.github/workflows/ci.yml`，仅 `refs/heads/main` 允许发行打包）：
  - push 到 `main`：由 `python3 scripts/ci_changed_targets.py "$BEFORE" "$AFTER"` 判断本次推送是否属于打包范围，并按改动路径逐端选择平台（`android`/`windows`/`linux`/`macos`/`ios` 五个开关，其中 iOS 产出安装包 IPA），随后由自动发布创建 Release：只有共有代码（`lib/`、`packages/`、`assets/`、`pubspec.*` 等）的改动才五端全选构建；单平台原生目录与专属脚本（含 `apps/reader/ios/`、`scripts/package_ios.py`）只构建对应平台；`scripts/build.sh` 因包含 android/ios/windows/macos/linux 五个平台分支，改动它映射五端；纯文档、测试、清单等不打包的改动五端全部跳过（不打包、不发版）。
  - 自动发版已包含 macOS 与 iOS：macOS 由 `release-auto.yml` 的 `notarize-macos` 在凭据齐全时签名、公证并重打包后发布，凭据缺失时以未签名 ZIP 发布（仅用于测试）；iOS 缺凭据时为未签名 IPA，供用户自行重签；Android/Windows/Linux 资产规则不变。
  - 不再有 PR 触发：`on` 中已移除 `pull_request`，5 个 PR debug 构建（`build-android`、`build-windows`、`build-linux`、`build-macos`、`build-ios`）与 `pr-targets` 已删除；PR 不跑 CI，需在本地完成验证。
  - 不再运行测试与静态检查：`analyze-test`、`test-shards` 已从 `ci.yml` 删除；`flutter analyze` 与两组 Python 离线测试（`python3 -m unittest discover -s scripts -p 'test_*.py'`、`python3 -m unittest discover -s scripts/dsh -p 'test_mobile*.py'`）仍在仓库中，需本地手动运行；Flutter 测试代码已于 2027-01-02 按用户要求删除，`flutter test` 不可用。
  - 手动 `workflow_dispatch`：`target` 取 `both`（`android`+`windows`，默认）、`android`、`windows`、`linux`、`macos`、`ios`（iOS 安装包）、`desktop`（`linux`+`macos`）、`all`（全部五端，含 iOS）。
  - `build-windows-release`：`pwsh -NoProfile -File scripts/build.ps1 -Platform windows -Mode release` 后 `python scripts/package_windows.py --release-dir apps/reader/build/windows/x64/runner/Release --output build/windows-artifact`，artifact `legado-cross-windows-<版本>-<sha>`。
  - `build-linux-release`：`bash scripts/build.sh linux release` 后 `python3 scripts/package_linux.py --release-dir apps/reader/build/linux/x64/release/bundle --output build/linux-artifact`，artifact `legado-cross-linux-<版本>-<sha>`。
  - `build-macos-release`：`bash scripts/build.sh macos release`（产物 `apps/reader/build/macos/Build/Products/Release/legado_cross.app`），实测缓存 Xcode `Intermediates.noindex` 增量编译未带来提速，已移除该缓存步骤（保留删除无效 SPM 缓存的优化）；构建前另缓存 Xcode 内容寻址 compilation cache（`actions/cache@v4` 路径 `${{ runner.temp }}/xcode-compilation-cache`，key 含文件 hash 与 `github.run_id`，构建 env `FLUTTER_XCODE_COMPILATION_CACHE_ENABLE_CACHING: 'YES'`/`FLUTTER_XCODE_COMPILATION_CACHE_CAS_PATH`（Flutter 只转发 `FLUTTER_XCODE_` 前缀），与历史回退的 `Intermediates.noindex` 目录缓存不同，回退时删除缓存步骤与两个 env）；本 job 不再做签名/公证，只产出未签名包：`python3 scripts/package_macos.py --release-dir apps/reader/build/macos/Build/Products/Release --output build/macos-artifact`，artifact 名为 `legado-cross-macos-<版本>-<sha>-unsigned`；签名与公证由 `release-auto.yml` 的 `notarize-macos` 完成。
  - `build-ios-release`：无 Apple 证书凭据时 `flutter build ios --release --no-codesign` 后 `python3 scripts/package_ios.py --app-dir apps/reader/build/ios/iphoneos/Runner.app --output build/ios-artifact --unsigned`；提供 `LEGADO_IOS_CERTIFICATE_BASE64`/`LEGADO_IOS_CERTIFICATE_PASSWORD`/`LEGADO_IOS_PROVISIONING_PROFILE_BASE64` 时构建签名 IPA（`vars.LEGADO_IOS_TEAM_ID`、`vars.LEGADO_IOS_EXPORT_METHOD` 可选）；构建前缓存 Xcode 内容寻址 compilation cache（同款 `actions/cache@v4`（key 含 `github.run_id`）与 `FLUTTER_XCODE_COMPILATION_CACHE_ENABLE_CACHING`/`FLUTTER_XCODE_COMPILATION_CACHE_CAS_PATH` env，回退时删除缓存步骤与两个 env）；artifact `legado-cross-ios-<版本>-<sha>`，未签名时追加 `-unsigned`。
  - `build-summary`：工作流共 8 个 job，其中 `build-summary` 汇总 7 个上游 job（`select-targets`、`build-android-test-artifact`、`sign-android`、`build-windows-release`、`build-linux-release`、`build-macos-release`、`build-ios-release`）的平台选择与各端 release 产物（含 iOS 安装包）结果；同时在步骤前部内嵌原 `merge-checksums` job 的下载五端附件、合并并逐条校验 `SHA256SUMS.txt`、上传 `legado-cross-release-checksums-<版本>-<sha>` 的步骤（独立 `merge-checksums` job 已删除），合并步骤失败由汇总步骤结果表与退出码反映。未选中的平台记作「已按条件跳过」而非异常，汇总行按 `select-targets` 的逐端输出（`E_ANDROID_TEST`/`E_WINDOWS_RELEASE`/`E_LINUX_RELEASE`/`E_MACOS_RELEASE`/`E_IOS_RELEASE`）判定。
- **macOS 签名/公证凭据**（GitHub Actions secrets/vars，不入库；由 `.github/workflows/release-auto.yml` 的 `notarize-macos` job 对 `build-macos-release` 产出的 unsigned 包依次执行 `codesign`、`xcrun notarytool submit --wait --timeout 30m`、`xcrun stapler staple` 与 `spctl --assess`，随后重打包并把已公证产物与更新后的合并校验和交给 `release` job，`release` job 用 `auto_release.py --extra-run-id` 取用已公证产物）：
  - secrets：`LEGADO_MACOS_CERTIFICATE_BASE64`、`LEGADO_MACOS_CERTIFICATE_PASSWORD`、`LEGADO_MACOS_KEYCHAIN_PASSWORD`、`LEGADO_MACOS_NOTARY_APPLE_ID`、`LEGADO_MACOS_NOTARY_PASSWORD`、`LEGADO_MACOS_NOTARY_TEAM_ID`；
  - vars：`LEGADO_MACOS_SIGNING_IDENTITY`；
  - 任一凭据缺失时 `notarize-macos` 给出警告并跳过签名/公证（不产出已公证包），macOS 包保持 unsigned；未签名产物仅用于测试，**不得作为正式发行**；正式 macOS 发行必须等签名与公证凭据齐全且 `spctl` 校验通过。
- **iOS 签名凭据（可选）**（GitHub Actions secrets/vars，不入库；当前用户无 Apple 开发者账号，默认走未签名路径）：
  - secrets：`LEGADO_IOS_CERTIFICATE_BASE64`、`LEGADO_IOS_CERTIFICATE_PASSWORD`、`LEGADO_IOS_PROVISIONING_PROFILE_BASE64`；
  - vars：`LEGADO_IOS_TEAM_ID`、`LEGADO_IOS_EXPORT_METHOD`（默认 `app-store`）；
  - 三者缺失时 `build-ios-release` 构建未签名 IPA 并给出警告，产物仅用于自行重签（见 [ci-agile-release 需求文档](docs/versions/ci-agile-release/README.md)）。
- **人工发布顺序**（不预填虚构资产，不自动发版）：
  1. 在 `main` 触发 CI（push 或 `workflow_dispatch` 选择目标平台），等待各 release job 与 `build-summary` 完成；
  2. 下载对应 artifact，核对产物名、`SHA256SUMS.txt` 与校验和（多端用 `scripts/merge_checksums.py` 合并）；
  3. 人工执行 `gh release create preview-<7位提交> ...` 上传资产，并在发布说明写入独占行版本标记；
  4. 实测公开下载链接与 `SHA256SUMS.txt` 摘要；
  5. 同步更新 `updates/preview.json`、README 下载入口与相关文档；
  6. 复核各端验证状态标注，不把待验证项写成已验证。
- 每个试用版反馈给用户时包含：直接下载入口、本次更新点、最短验证路径；不改动已发布版本与历史标记。

## 正式版发布
- 通过全部验证的版本可发 GitHub 正式版（Latest Release）：tag 用 `v<版本>`（如 `v1.0.19`），标题用 `<应用名> <版本>`（如「映想 1.0.19」），**不带 `--prerelease`**；可由下方「自动发布（release-auto workflow）」在「自动构建」成功后自动创建，也可人工执行 `gh release create v<版本> --latest …` 补发或回退。
- release body 首行仍写独占一行的版本标记 `<!-- legado-cross-version: X.Y.Z+build -->`（如 `<!-- legado-cross-version: 1.0.19+20 -->`，构建号按实际填写）：App 内更新检查按该标记解析版本号；标记带前缀但格式非法（行内混排、跨行、版本非法）时报「更新信息格式错误」（`app_update_catalog.dart:174-179`）。
- **`updates/preview.json` 随每次发布同步为最新已发布版本**（2027-01-01 调整，原「正式版不改 `updates/preview.json`」规则废止）：该文件是公开 API 403/429、超时或连接失败时的回退清单，首条记录必须是当前最新的已发布正式版（`v<版本>`）或试用版（`preview-<7 位提交>`）条目，`draft=false`、`prerelease` 按实际取值（正式版 `false`、试用版 `true`），并带齐该版本的全部已上传资产（至少 `legado-cross-android.apk`，`state=uploaded`、官方下载地址/大小/SHA-256 有效）；正式版发布后同样要把它更新为最新正式版条目，否则限流回退时最高候选低于当前版本、误报「已是最新版本」。`scripts/compare_android_signers.py` 校验首条 `draft=false`、tag 为 `v<版本>` 或 `preview-<7 位提交>`、APK 唯一且已上传、地址/大小/SHA-256 有效，并以该条目的旧 APK 作为签名基线；正式版的条目、下载入口与校验记录同时写在 `README.md` 与对应文档里。自动发布流程（release-auto / docs-sync）会把 `updates/releases.json` 与 `updates/preview.json` 同步为最新正式版条目，见「自动发布」。
- 资产命名不变：`legado-cross-android.apk`、`legado-cross-windows-x64.zip`、`SHA256SUMS.txt`（与试用版同名，下载链接按 `releases/download/v<版本>/<资产名>` 区分）。可另提供带版本号副本（`legado-cross-android-<版本>.apk`、`legado-cross-windows-x64-<版本>.zip`、`legado-cross-linux-x64-<版本>.tar.gz`，以及存在对应产物时的 `legado-cross-macos-universal-<版本>.zip`、`legado-cross-ios-<版本>.ipa`，另加 `SHA256SUMS-<版本>.txt`）；旧名保留，App 内更新仍按旧名取资产。
- 检查更新行为：版本检查只在非 draft 发布中按解析出的版本号取最大者（`app_update_catalog.dart:299-312`），正式版版本号高于既有试用版时会被优先选中；Android/Windows/macOS/Linux 接受 `v1.0.19` 这类 semver tag（`app_update_transport.dart:174`），但各自仍要求该 release 内含唯一、状态为已上传的对应平台资产（`app_update_catalog.dart:344`、`401-403`），缺资产时报「新版本缺少 …」。
- 已知限制：**iOS 端 App 内更新检查只认 `preview-[0-9a-f]{7}` tag**（`app_update_transport.dart:155,192`），`v1.0.19` 在 iOS 上不会被视为可更新版本——iOS 选中该候选后因 tag 不合规报「新版本标签信息无效」（`app_update_catalog.dart:383-384`），发布正式版时不要把它当作 iOS 端更新入口。
- 发布后同步文档与回退清单：`updates/preview.json`（最新正式版条目，见上条）、`README.md`、`docs/windows-install.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md`；检查更新行为的变化回写 [app-self-update 发布与维护说明](docs/versions/app-self-update/README.md)。自动发布创建的正式版由下方 docs-sync 任务自动完成文档与更新清单（`updates/releases.json`、`updates/preview.json`）同步（见「自动发布」）。

### 自动发布（release-auto workflow）

- **触发**：`.github/workflows/release-auto.yml` 通过 `workflow_run` 监听「自动构建」完成事件；只有 `conclusion == 'success'`、`event == 'push'`、`head_branch == 'main'` 的构建，或在 `main` 上手动 `workflow_dispatch`（填运行 ID）时才进入 `release` job。`scripts/auto_release.py` 读取该次构建提交的 `apps/reader/pubspec.yaml` 版本（`X.Y.Z+B` → tag `vX.Y.Z`），下载该运行的 Actions 产物、校验后创建 GitHub Release（`--latest`、标题「映想 X.Y.Z」、正文首行独占 `<!-- legado-cross-version: X.Y.Z+B -->`、`--target` 指向该提交），并输出 `created=true` 与 `version` 供 docs-sync job 判断。上游 `notarize-macos` job 对「自动构建」产出的 unsigned macOS 包做 `codesign` + `notarytool` + `stapling` + 重打包，并把已公证产物与更新后的合并校验和交给 `release` job（`release` job 通过 `auto_release.py --extra-run-id` 使用已公证产物）。
- **文档同步（docs-sync job）**：`release` job 成功创建 Release（`created=true`）后运行 `scripts/docs_sync.py`：读取 Release 全部资产（旧名与带版本号副本；核心三端 8 个，含 macOS/iOS 时最多 12 个）的大小与 SHA-256，更新 `README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、`docs/versions/README.md`，推分支 `docs/release-<版本>-auto` 并开 PR（`--base main`）；仓库启用 auto-merge 时 `gh pr merge --auto`，否则轮询 `gh pr checks` 通过后直接 `--merge`。文档已同步当前版本（README 当前正式版已是该版本）则跳过；同步失败只打印警告、退出码 0，不阻塞已创建的 Release；并把 `updates/releases.json` 与 `updates/preview.json` 同步为最新正式版条目；不改 `AGENTS.md`。
- **跳过规则**：`vX.Y.Z` 的 Release 或 tag 已存在（版本号未变化）→ 跳过；本次构建缺少核心三端（Android/Windows/Linux）完整产物（只跑检查或未选打包平台）→ 跳过；Android 只有调试签名测试附件或缺少任一核心三端产物 → 跳过；任一产物与自带 `SHA256SUMS.txt` 或合并校验和不一致 → 失败退出且不创建 Release。macOS 与 iOS 产物为可选：本次构建产出了（macOS 优先使用 `notarize-macos` 产出的已公证包，无则用未签名 ZIP；含未签名 ZIP/IPA）就随本版发布，未产出仅提示、不阻断发布。
- **发布资产**（按实际发布平台动态：核心三端 8 个，含 macOS/iOS 时每端 +2，共 10～12 个）：固定旧名 `legado-cross-android.apk`、`legado-cross-windows-x64.zip`、`legado-cross-linux-x64.tar.gz`（有对应产物时再加 `legado-cross-macos-universal.zip`、`legado-cross-ios.ipa`），带版本号副本 `legado-cross-android-<版本>.apk`、`legado-cross-windows-x64-<版本>.zip`、`legado-cross-linux-x64-<版本>.tar.gz`（以及 `legado-cross-macos-universal-<版本>.zip`、`legado-cross-ios-<版本>.ipa`），`SHA256SUMS.txt`（本次实际发布的旧名资产）与 `SHA256SUMS-<版本>.txt`（对应副本）；旧名不变，App 内更新仍按旧名取资产。macOS ZIP 优先发布 `notarize-macos` 产出的已公证包；未签名的 macOS ZIP 与未签名 iOS IPA 同样会随 Release 发布，并在发布说明附安装提示（macOS 手动允许、iOS 需自签安装）。`updates/preview.json` 已由 docs-sync 自动同步为本次正式版条目。
- **手动补发 / 重试**：Actions 页运行「自动发布」→ `workflow_dispatch` → 填「自动构建」的运行 ID；脚本会重新校验该运行是成功的 main 分支 push 或手动 `workflow_dispatch` 构建，再走同一套校验与发布逻辑（已发布则跳过）。也可对失败的「自动发布」运行点 Re-run。
- **禁用 / 回退到人工**：删除 `.github/workflows/release-auto.yml`、把 `release` job 的 `if` 设为 `false`，或执行 `gh workflow disable "自动发布"`，即回到「正式版发布」的人工顺序；已发布的 Release 不受影响。
- **权限**：该工作流声明 `permissions: { actions: read, contents: write, pull-requests: write }`，只使用仓库自带的 `GITHUB_TOKEN`（`secrets.GITHUB_TOKEN`）读取本仓库运行产物、创建 Release、推送文档分支并创建/合并文档 PR；不读取其它 secret；除 docs-sync 自动提交的文档与更新清单 PR 外不修改仓库文件；`updates/releases.json` 与 `updates/preview.json` 由 docs-sync 同步为最新正式版条目。

## 许可与合规红线
- 自有代码 MIT。
- **禁止复制上游 Legado 的 Kotlin 代码、界面资源、字体图标等**；净室实现，只以公开格式与外部行为为输入。
- **禁止引入 GPL/AGPL 代码**；引入任何新依赖前检查许可并登记到 `THIRD_PARTY_NOTICES.md`。
- 详细规则见 `docs/licensing.md`。

## 占位配置
- Flutter org 占位为 `dev.example`，发布前必须替换为真实组织标识。
- 不配置发布密钥、不默认 `git commit`、不建远程仓库（除非任务明确要求）。

## 六端平台能力验收规则
- 目标端：Android / iOS / Windows / macOS / Linux / HarmonyOS。
- 标记"已验证"必须提供构建/运行证明：构建命令与实际输出、产物路径、启动证据（日志/截图）。
- 未实际构建或运行的一律标"待验证"，禁止以推断代替验证；状态同步记录到 `docs/platform-matrix.md`。
- 仅编译未运行标"部分验证"。
- 外置 Agent 接入约定（参考）：MCP `127.0.0.1:1236/mcp`（15 工具）、调试 WebSocket `1235`、Web 服务 `1234`；本地服务默认仅绑定回环地址。内嵌 dsh 模式（Wave 7）共用同一 MCP/调试 WS，启动官方 runtime 子进程（`DSH_HOME` 隔离、遥测关闭）；现行「AI 助手」为主导航第 4 个 tab，以 WebView 渲染 dsh 官方 Web UI（`dsh --profile web --patch <legado-mcp patch> --port 0 --no-open`，解析 stdout 的带 token 本地 URL `http://127.0.0.1:<port>/?token=…`；Windows 走 `webview_windows` 0.4.0 / WebView2，Android 走内置 Node 的 `--profile web` + 兼容补丁与系统 WebView，iOS/macOS 代码层走 `webview_flutter` 4.14.1，其他平台中文占位），宿主由接入控制器经统一 Web 宿主串行启停（单个 Web 进程、串行切换，不并存第二个宿主）；旧 `--profile sdk --patch` 自绘会话界面已无入口（停用，待清理），生产不再创建 `SdkAgentHost`；实测证据仅 Linux 兼容树（Android Web 兼容树只在 Linux 环境启动验证），**Android 真机与系统 WebView、真实模型、Windows 真机运行与 WebView2 实际渲染、正式签名均待验证**；详见 `docs/agent-integration.md` §11。Android 单 APK 内嵌模式以 APK 内置 Node v24.24.0 运行器（`libnode.so` + `liblegado_node.so`）执行 npm 落位的纯 JS `dsh`（生产用官方 `web` profile + `android-web-compat.patch.yml` 兼容补丁；rc.3 锁清单已落盘：当前权威清单与依赖表见 `docs/evidence/wave-7/android-js-dependencies.md`，依赖闭包含 `sdk-minimal`、`undici`，`node-addon-*` 不安装），不下载/执行桌面 runtime 二进制，也不读取 `LEGADO_DSH_PATH` 或 PATH；仅支持默认凭据变量 `DEEPSEEK_API_KEY`（可恢复默认凭据，不迁移/不删旧 Key）；以下 Android 模拟器与 release APK 验收属旧 SDK 路线历史记录（进程内可切换会话、重启后上下文不可恢复等旧 SDK 行为不适用于现行 Web UI）：Android 16 x86_64 模拟器专用 debug 入口已通过（`docs/evidence/wave-7/android-single-app-smoke.md`），正式入口 release APK 已在 Android 16 x86_64 干净 AVD（5558）通过 UI 验收（`docs/evidence/wave-7/android-release-ui.md`；debug 证书、不可商店发布；无真人模型/密钥，真实 API 模型与 ARM 真机未在 Android 验证）；旧 Termux + 伴侣与 PRoot 探针不作验收依据（详见 `docs/android-dsh.md`、`docs/dsh-updates.md` §7）。

## 设计稿原型结构（docs/design/modu-ui-handoff/prototype/）

**预览入口**（相对仓库根）：[三端预览器](docs/design/modu-ui-handoff/index.html) · [离线交互原型](docs/design/modu-ui-handoff/prototype/discovery.html) · [圆形主题揭示](docs/design/modu-ui-handoff/circular-theme-reveal/index.html) · [左右手侧边栏](docs/design/modu-ui-handoff/sidebar-navigation/index.html) · [搜索框下联想](docs/design/modu-ui-handoff/search-suggest/index.html) · [悬浮导航抽屉](docs/design/modu-ui-handoff/sidebar-overlay/index.html) · [漫画图片旋转](docs/design/modu-ui-handoff/comic-image-rotate/index.html) · [统一设置与 Agent 安装](docs/design/modu-ui-handoff/settings-module/index.html)。

改动交互或 UI 时须先完成「UI 交互变更：设计稿先行（强制）」流程（设计稿 → 用户确认 → 实现），确认后同样须同步更新对应设计稿与 [UI 规范](docs/design/modu-ui-handoff/visual-spec.md)，不得只改代码不改稿。

原型**不是单文件**，按职责拆成多文件，便于多个子代理并行修改：

- `discovery.html`：骨架（head + CSP + 内联 SVG sprite + body 标记）+ 末尾按序 `<script src>`
- `art/*.svg`：12 张（11 张书封 `01`–`11` + `fog-harbor.svg` 书架 hero 960×360），全部走 `<img>`，相对路径依赖 `discovery.html` 位置不变
- `css/*.css`：`tokens-base`（变量 token / reset / shell）/ `shelf-discover` / `search-detail` / `sources` / `reader` / `assistant-connect` / `responsive`（含 `@media (prefers-reduced-motion)`，**必须最后加载**）
- `js/*.js`：`01-data`（工具 + 数据 + 状态）/ `02-nav` / `03-discover` / `04-search` / `05-detail` / `06-sources` / `07-reader-text` / `08-reader-image` / `09-theme-connect` / `10-assistant` / `11-app`（事件绑定 + 启动链，**必须最后加载**）

### CSP 精确值

```
default-src 'none'; img-src 'self' file: data:; style-src 'self' file: 'unsafe-inline'; script-src 'self' file: 'unsafe-inline'; connect-src 'none'; base-uri 'none'; form-action 'none'
```

- `file:` **必须显式写**（`'self'` 在 `file:` 协议下各浏览器行为不一致）
- `'unsafe-inline'` **不能删**（JS 生成大量内联 `style` 属性）
- `connect-src 'none'` 保证零网络请求（离线自包含的核心约束，不要放宽）

### 修改约束

- 必须是**经典脚本**：`file://` 下 ES module 会被 CORS 拦截。不得改成 IIFE / ES module / `window.NS` 挂载（会引入数百处引用改动）
- 每个顶层符号（`function` / `const` / `let`）**只在一个 js 文件里声明一次**（经典脚本共享全局词法环境，重复声明会 SyntaxError）
- 每个 js 文件开头保留 `'use strict';`
- `<script src>` 放在 `</body>` 前，顺序严格 `01` → `02` → … → `11`（无 `DOMContentLoaded`、无 `defer`，启动链依赖最后执行）
- SVG sprite 留在 `discovery.html` 内联，**不要外置**（`<use href="art/icons.svg#i-x">` 在 `file://` 下同源判定未确认）
- 纯结构重排时：不得改变任何逻辑、标识符、类名、`data-*`、元素 id、样式规则内容与顺序、样例数据

### 文档锚点约定

四份配套文档**不用行号引用 prototype**：

- `flows.json`：457 条源码子串断言（不是行号），由 `validate_flows.py` 读取 `discovery.html` + `css/*.css` + `js/*.js` 的**合并文本**后做子串断言
- `visual-spec.md`：CSS 选择器 / `data-*` / `.class`
- `verification.md`：元素 id / `VIEW-*`
- `flutter-map.md`：`:NNN` 全部指 **Dart 源码**（`reader_page.dart`、`add_source_dialog.dart` 等），与 prototype 无关

因此 prototype 拆分或增删文件**不需要改文档锚点**，只需保持 `validate_flows.py` 的合并读取逻辑。

### 已知基线状态

`validate_flows.py` 当前实测通过（2026-12-25，0 失败；真实 DOM 锚点 76/76、源码定位 355/355）；早期记录的 `t-source-switch-open-detail` 锚点 `"sourceIds.length<2?'disabled':''"` 缺失问题已随 `flows.json` 改用 `sourceAnchors` 消除，不再是当前基线缺陷。

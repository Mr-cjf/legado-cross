<!-- managed-by: project-standards-template -->
# 工程探测决策表

用于第 4 节的展开：先定位受影响工程，再决定检查命令。探测只读，不执行构建，不安装工具。

## 识别顺序

1. **项目规范**：入口文档及其指向的验证、构建规范，常常已经指定命令或阶段门禁。
2. **受影响工程的既有脚本或任务**：清单脚本、Makefile、任务运行器、构建预设。
3. **同阶段 CI 证据**：CI 配置中与当前阶段相同的步骤及其实际命令。
4. **生态惯例候选命令**：仅当前三步无结论时使用，且必须先核实适配性。

高优先级来源存在时不得跳过它改用惯例命令。候选命令不同时按高优先级执行并报告冲突，前提是该要求已核实适配当前工程；规范要求与实际工程或引用不符时，按[主文冲突规则](../SKILL.md)报告具体依据并停止依赖该前提的检查。

## 判定停止条件

- 改动跨多个工程时，分别列出已确定的目录与依据，不合并成一个虚构工程；尚未定位的部分标明待确认。
- 只剩惯例命令可用时，先读脚本确认它不是 watch、自动修复、联网安装或会改写仓库的入口；无法确认则不执行。
- 必需检查（项目规范或阶段门禁要求的）无法确定时停在预览，输出待确认项。

## 各生态识别与命令选择

| 工程 | 识别依据 | 命令选择 | 常见陷阱 |
| --- | --- | --- | --- |
| JavaScript / TypeScript | `package.json`、workspace 配置、`packageManager`、`pnpm-lock.yaml`／`package-lock.json`／`yarn.lock`、CI | 优先项目脚本：`lint:check`、`typecheck`、`test:run`、`build` | `lint` 常带 `--fix`，`test` 常为 watch；包管理器声明与锁文件不一致时先报告冲突 |
| Java / Kotlin | `pom.xml`、`build.gradle(.kts)`、`mvnw`／`gradlew`、模块定义、CI | wrapper 优先：编译、测试编译、单元测试、完整验证分级执行 | 不默认 Maven；无 wrapper 时核对本机工具版本与项目要求 |
| Go | `go.mod`、`go.work`、`Makefile`、构建标签、CI | 按包范围：`go build ./...`、`go test ./...`、`go vet ./...`、项目 lint 任务 | 标签（`unit`／`integration`／`e2e`）不同则检查范围不同；生成代码可能要求先 `go generate` |
| Python | `pyproject.toml`、`requirements*.txt`、锁文件、`tox.ini`、`noxfile.py`、`Makefile` | 复用项目已配置的 pytest／mypy／ruff 入口 | 不默认 `pip install`，不更换环境管理器，不在仓库内生成新虚拟环境 |
| Rust | `Cargo.toml`／workspace、`Cargo.lock`、`rust-toolchain*`、CI | `cargo check`／`test`／`clippy`／`fmt --check`，按受影响包 `-p` | 不擅自 `cargo update`；`fmt` 无 `--check` 会改写文件 |
| .NET | `*.sln`、`*.csproj`、`global.json`、`packages.lock.json`、CI | `dotnet build`／`test`，按受影响项目 | `restore` 可能联网并写 `obj/`；先确认是否允许 |
| C/C++ 等 | `CMakePresets.json`、`CMakeLists.txt`、`Makefile`、任务文件 | 只用已存在的 preset 或目标 | 不猜构建目录、不重新生成配置、不覆盖已有产物 |
| 文档、技能、配置 | 文件性质与项目校验器 | 内容、相对链接、格式、frontmatter 解析、`git diff --check`；配置核对是否参与构建或部署 | Markdown 链接大小写、相对路径基准目录；未跟踪文件 `git diff` 不展示 |

## 多工程与多锁文件

- 改动跨前端与后端时，两端各自探测，不把一端的命令套到另一端。
- 同一生态出现多个锁文件或包管理器声明时，先按 CI 与项目规范确定唯一有效入口；无法确定则报告冲突并停在预览。
- monorepo 中按受影响 workspace 选择命令；不能确认受影响范围时，说明依据并扩大检查范围或请求确认，不静默只测一个包。

## 危险命令形态

以下入口默认不用于候选验证，除非项目规范明确要求并说明影响：

- watch／server 模式（不会退出，无法给出结果）。
- 自动修复模式（`--fix`、`fmt`、`gofmt -w`、`prettier --write`），会把验证变成对候选的修改。
- 联网安装或升级（`install`、`restore` 未确认、`update`、`add`）。
- 部署、发布、付费调用或操作外部环境的命令，即使 CI 中也存在。
- 会写仓库内生成物的命令；确需执行时先确认生成物已纳入或已忽略。

## 探测记录格式

每条候选检查记录：候选标识、整轮预算、工具探测预算、检查项、工程目录、命令、来源位置（规范路径／脚本名／CI 作业）、适用阶段、必需性、单项超时、结果。示例：

```text
检查项：前端 Lint（只读形态）
工程目录：app/frontend
命令：pnpm run lint:check
来源位置：package.json scripts.lint:check
适用阶段：提交前；必需性：必需
单项超时：项目规范或工具配置取值（示例 120s）
整轮预算：项目规范取值（示例 180s）；工具探测预算：按规范取值
候选标识：<候选 tree OID>（对应 HEAD <SHA>）
结果：<待执行>
```

识别失败时按以下五项输出，再决定是否继续或停在预览：

```text
工程目录：<已确定路径或“待确认”>
已发现依据：<清单／脚本／CI 的具体位置>
缺失或冲突：<缺少脚本、锁文件冲突、命令形态危险>
拟执行检查：<命令与理由；无则写“无，需确认”>
受影响结论：<可以继续给候选摘要 / 必需门禁未定，停在预览>
```

## 回退与降级

- 命令不存在时，先确认是否改名（例如脚本键名变化），不回落成生态默认命令。
- 工具缺失、版本不符时说明缺失项与影响，记为“阻塞未执行”，不写“通过”。
- 无法分割受影响范围时说明原因，选择更保守的检查集或请求确认；不因成本省略必需门禁。

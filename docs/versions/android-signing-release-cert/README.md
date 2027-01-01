# android-signing-release-cert：Android APK 正式发布签名与首次迁移

| 字段 | 内容 |
| --- | --- |
| 需求标识 | android-signing-release-cert |
| 需求名称 | Android APK 正式发布签名与首次迁移 |
| 绑定功能分支 | fix/android-signing-release-cert |
| 目标合并分支 | main |
| 需求状态 | 已合并（PR #6 合并提交 `46596df741b487629ef8987ce6a554f7ec71350c`，MERGED 2026-12-29T08:18:44Z；真实签名 run `52480352742` success，1.0.6+7 / `preview-6f1b942` 已发布并同步清单与下载入口，迁移变量 `LEGADO_ANDROID_MIGRATION_FROM` 已撤下；Android 真机迁移安装验收无记录待补；main 分支保护未开启） |
| 创建日期 | 2026-12-29 |
| 更新日期 | 2026-12-30 |

## 背景与目标

2026-12-28 的 push 触发 CI run #33（run id `52332367104`，head `dca3f13b`），其中「Android APK 正式签名 / 签署并校验 Android APK」失败，annotation 为 `android-signing 缺少签名配置：LEGADO_ANDROID_KEYSTORE_BASE64 LEGADO_ANDROID_STORE_PASSWORD LEGADO_ANDROID_KEY_ALIAS LEGADO_ANDROID_KEY_PASSWORD`。

根因有两层：

- `ci.yml` 的 `sign-android` job 调用 reusable workflow 时未传 secrets，且 `android-signing.yml` 的 `on.workflow_call` 未声明 secrets。按 GitHub 规则，被调用 workflow 中调用方未传入的 secrets 解析为空字符串，即使 job 绑定了 environment，也必须由调用方显式传入。
- 下游问题：`android-signing.yml` 校验步骤硬编码了旧 debug 证书指纹 `b93f6fbe5181e133e1bc8e0b7fa31be71691c69e0e440096c11b97931fb826d1`；同时 `updates/preview.json` 当前首条旧版 `preview-db15d36`（`1.0.4+5`）使用测试/debug 签名，切换到正式证书后 `compare_android_signers.py` 会判定签名者不兼容。

目标：切入正式发布证书，公开指纹由 environment variable `LEGADO_ANDROID_CERT_SHA256` 提供（不硬编码）；首次迁移使用 `LEGADO_ANDROID_MIGRATION_FROM` 限定当前公开旧版的一份一次例外；同步更新测试与文档。密钥材料不入库、不入日志、不进文档。

## 交付范围

- `.github/workflows/ci.yml`：`sign-android` job 显式按名传入 4 个 secret。
- `.github/workflows/android-signing.yml`：`on.workflow_call.secrets` 声明 4 个 secret（`required: true`），签名步骤解码前校验公开指纹，`3` 退出码视为带警告通过。
- `scripts/compare_android_signers.py`：新增可选参数 `--allow-debug-migration-from=<tag>` 与退出码 `3`。
- `scripts/test_android_signing_workflow.py`：同步现有工作流测试。
- 新增 `scripts/test_compare_android_signers.py`：覆盖比较脚本新行为。
- `docs/android-dsh.md`、`docs/versions/app-self-update/README.md`：同步签名与迁移说明。
- 本需求文档与 `docs/versions/README.md` 索引。

明确排除：

- 本次不修改 `updates/preview.json`；首次正式签名版发布后再更新，并撤下迁移变量。
- 不包含密钥材料本身、不写入任何真实凭据。
- 公开发布需另行授权，不在本分支自动执行。

## 功能与行为

- **调用方显式传参**：`ci.yml` 的 `sign-android` job 在调用 reusable workflow 时，按名传入 `LEGADO_ANDROID_KEYSTORE_BASE64`、`LEGADO_ANDROID_STORE_PASSWORD`、`LEGADO_ANDROID_KEY_ALIAS`、`LEGADO_ANDROID_KEY_PASSWORD` 4 个 secret。
- **被调用方声明**：`android-signing.yml` 的 `on.workflow_call.secrets` 声明上述 4 个 `required: true`，保留现有「缺少签名配置」兜底检查。
- **公开指纹校验**：签名步骤在解码前校验 `LEGADO_ANDROID_CERT_SHA256` 为 64 位十六进制，并拒绝已知 debug 指纹；规范化后写入 `$GITHUB_ENV`，传给 `check_android_artifact.py --expected-signer-sha256`。
- **迁移放行**：`compare_android_signers.py` 新增可选参数 `--allow-debug-migration-from=<tag>` 与退出码 `3`。仅当参数等于旧版 tag（`preview-db15d36`）、旧 signer 精确为 debug 指纹、新 signer 为单个非 debug 证书时返回 `3`；其余 `0/1/2` 及意外退出仍阻止上传。工作流把 `3:首次正式签名迁移：*` 视为带警告通过并写 Job Summary，提示备份、卸载与手动安装。2026-12-29 main push run `52480352742` 已实际触发该迁移告警并上传 signed 附件。
- **清单与迁移变量**：本分支实现时未改 `updates/preview.json`；首次正式签名版发布后已更新 `updates/preview.json` 与 `README.md` 下载入口，并把 `LEGADO_ANDROID_MIGRATION_FROM` 撤下（见阶段 3）。

## 阶段成果

- 阶段 1（2026-12-29，已完成）：建立隔离 worktree（`legado-android-signing-release-cert`）与功能分支 `fix/android-signing-release-cert`，登记需求文档与索引。
- 阶段 2（2026-12-29，已完成）：实现工作流、脚本、测试与文档改动，并完成本地离线验证。改动清单：
  - `.github/workflows/ci.yml`：`sign-android` job 显式按名传入 4 个 secret。
  - `.github/workflows/android-signing.yml`：`on.workflow_call.secrets` 声明 4 项 required secrets；签名前校验 `LEGADO_ANDROID_CERT_SHA256`（64 位十六进制、拒绝已知 debug 指纹）并规范化；`compare_android_signers.py` 退出码 `3` 视为带警告通过并写 Job Summary。
  - `scripts/compare_android_signers.py`：新增可选参数 `--allow-debug-migration-from=<tag>` 与退出码 `3`（迁移例外）。
  - `scripts/test_compare_android_signers.py`（新增）、`scripts/test_android_signing_workflow.py`：覆盖新行为。
  - `docs/android-dsh.md`、`docs/versions/app-self-update/README.md`：同步签名与迁移说明。
  - 本需求文档与 `docs/versions/README.md` 索引。
  - 本地验证（2026-12-29，Windows PowerShell，Python 3.12.10，worktree `legado-android-signing-release-cert`）：
    - `python -m unittest discover -s scripts -p 'test_*.py' -v` → Ran 70 tests, failures=10, errors=0, skipped=1。
    - `scripts/test_android_signing_workflow.py`：21/21 通过（含缺失/非法/旧调试指纹、规范化、迁移警告、意外状态、失败不上传等用例）。
    - `scripts/test_compare_android_signers.py`：21 通过 + 1 skipped（`test_download_has_a_wall_clock_deadline`，Windows 无 SIGALRM）。
    - 剩余 10 项失败为既有 Windows 环境基线问题、涉及文件未改动：`scripts/test_check_android_artifact.py` 9 项（aapt 替身无扩展名在 Windows 不可执行，`Could not run aapt`）、`scripts/test_ci_changed_targets.py` 1 项（非 ASCII 路径/编码）；Linux CI（Ubuntu）预期全绿。
    - `git diff --check` 无空白错误；改动路径均在允许清单内。
    - `actionlint` 本机不可用，未执行。
  - Flutter 验证（2026-12-29，Windows PowerShell，worktree `legado-android-signing-release-cert`，`apps/reader` 下；新 worktree 缺 `.dart_tool/package_config.json`，先 `flutter pub get`，exit 0，未改 `pubspec.lock`/`pubspec.yaml`）：
    - `flutter analyze --no-pub`：`No issues found! (ran in 120.0s)`，exit 0（耗时 128.1s）。
    - `flutter test --no-pub`：exit 1，`+2967 ~10 -3`（通过 2967、跳过 10、失败 3），耗时 358.9s。
    - 3 项失败均为既有 Windows/Node 环境基线问题，本次改动未触碰任何 `apps/reader` 文件（`git diff --name-only origin/main -- apps/reader` 为空）：`test/services/agent_host/dsh_web_host_test.dart:276` 与 `:377`（Windows 路径分隔符期望 `C:\...` vs 实际 `C:/...`）、`test/services/agent_host/android_web_flock_test.dart:15`（本机 Node v26.15.1 下 `resolved.url` 为 undefined，该用例按 Node 24 验证）。
    - 完整日志：`C:/Users/14023/AppData/Local/Temp/opencode/flutter_verify_wave33.log`；Linux CI 的 `analyze-test` 将复核（**历史记录/已变更**：`analyze-test` 已从 CI 删除，测试改为本地手动运行）。
- 阶段 3（2026-12-29 至 2026-12-30，真实环境验收，部分完成）：
  - 已完成：维护者在 GitHub `Settings → Environments → android-signing` 配置 4 个 Environment Secrets 与 variable `LEGADO_ANDROID_CERT_SHA256=b0579983c42ab2769e3e429172eb0fb58d12ea48446196b7f39117740056c3ec`；Environment 当前仅保留这 1 个 variable，`LEGADO_ANDROID_MIGRATION_FROM` 已于 2026-12-30 删除并复核。
  - 已完成：PR #6 已合并（merge commit `46596df741b487629ef8987ce6a554f7ec71350c`，父 `dca3f13b`、`ffef7798`，MERGED 2026-12-29T08:18:44Z）。main push run `52480352742` success：sign job 全步骤 success，日志 `APK signer certificate SHA-256: b0579983c42ab2769e3e429172eb0fb58d12ea48446196b7f39117740056c3ec`，迁移告警「首次正式签名迁移：旧试用版无法直接覆盖更新。」触发，signed 附件上传成功。
  - 已完成：`1.0.6+7` 已发布（`f96d187` 升版本；release `preview-6f1b942`「墨读 1.0.6 试用版」为 pre-release，2026-12-30T06:37:23Z；资产 APK 104,640,284 字节 `sha256:397455f399cdc5014408107c6bd829b266b406ee8c3028ac267ddec2494a4734`、Windows ZIP 16,665,962 字节 `sha256:b2b998526f197ee6284902c42d6dd74e3f56871525c228b4433e68d0dea60bf8`、`SHA256SUMS.txt` 186 字节；run `52686976157` sign job success，迁移警告路径，signed 附件 103,781,869 字节）。同步提交 `44aa900` 更新 `updates/preview.json`、`README.md`、`docs/windows-install.md`、`docs/versions/README.md`、`docs/versions/discovery-source-selection/README.md`；`updates/preview.json` 仅 1 条 `preview-6f1b942` 记录且与 release 资产逐项一致，README 下载入口已指向 `preview-6f1b942`。
  - 未完成/待补：Android 真机迁移安装验收无记录（备份 → 卸载 → 干净安装 → 启动，以及后续正式版覆盖安装保留数据），待补设备证据。
  - 未完成/注意：main 分支保护未开启（`protected=false`）。

## 验收标准

- [ ] Python 离线回归通过（含现有 `scripts/test_android_signing_workflow.py` 与新增 `scripts/test_compare_android_signers.py`）。
- [ ] PR 前项目验证命令通过：`flutter analyze --no-pub` 与 `flutter test --no-pub`。
- [ ] GitHub Actions 真实运行验证（需维护者配置 environment secrets/variables）：首次迁移按备份 → 卸载 → 干净安装 → 启动验证执行；后续正式版覆盖安装保留数据。（Actions 侧已通过 run `52480352742`、`52686976157`；真机迁移安装与后续覆盖安装验收无记录，待补）
- [ ] 签名配置缺失时仍有明确报错；公开指纹缺失、格式非法或为 debug 指纹时拒绝签名。
- [ ] 迁移例外仅在参数等于 `preview-db15d36`、旧 signer 为 debug 指纹且新 signer 为单个非 debug 证书时放行，否则阻止上传。
- [ ] 密钥材料不入库、不入日志、不进文档。

## 依赖与待确认事项

- 维护者已在 GitHub `Settings → Environments → android-signing` 配置 4 个 Environment Secrets，以及 variable `LEGADO_ANDROID_CERT_SHA256=b0579983c42ab2769e3e429172eb0fb58d12ea48446196b7f39117740056c3ec`。
- 首次迁移使用的 `LEGADO_ANDROID_MIGRATION_FROM=preview-db15d36` 已于 2026-12-30 撤下并复核；workflow 支持机制保留，当前不再配置该变量。
- PR #6 已合并，合并前 secrets 就绪检查已完成。
- 剩余待补：Android 真机迁移安装验收记录；main 分支保护未开启。
- 公开发布另需用户授权。

## 关联文档

- [Android 内嵌 dsh 说明](../../android-dsh.md)
- [应用自更新需求](../app-self-update/README.md)
- [dsh 更新说明](../../dsh-updates.md)
- [配置与发布规范](../../standards/configuration-release.md)
- [版本与功能分支规范](../README.md)

## 变更记录

| 日期 | 来源或原因 | 原要求与新要求的差异 | 受影响范围 | 处理结果 |
| --- | --- | --- | --- | --- |
| 2026-12-29 | 依据 2026-12-28 CI run #33（run id `52332367104`）签名失败与迁移需求建立文档 | 新增正式发布签名与首次迁移需求 | CI 工作流、比较脚本、测试与相关文档 | 新建本需求文档并登记索引；实现与真实 Actions 验证待后续阶段 |
| 2026-12-29 | 记录阶段 2 实现与本地验证结果，更新状态为待验收 | 需求范围与验收标准不变 | 需求状态、阶段成果、索引状态列 | 阶段 1–2 已完成并记录本地验证（70 tests, 10 项既有 Windows 基线失败）；PR、真实 Actions 与设备验收待执行 |
| 2026-12-29 | 记录 Flutter 验证结果并提交、推送、开 PR（不合并） | 需求范围与验收标准不变 | 需求状态、阶段成果、验证记录、索引状态列 | 阶段 2 补充 `flutter analyze --no-pub` 通过（No issues found!，exit 0）与 `flutter test --no-pub` 实测（+2967 ~10 -3，3 项为既有 Windows/Node 环境基线失败、日志已保存）；状态更新为 PR 已开待验收；PR CI、真实 Actions 与设备验收待执行 |
| 2026-12-30 | 记录 PR #6 合并、真实签名 run、`1.0.6+7` 发布同步与迁移变量撤下 | 需求范围与验收标准不变 | 需求状态、更新日期、功能与行为、阶段成果、验收标准、依赖与待确认事项、索引状态列 | PR #6 已合并（`46596df7`）；run `52480352742`、`52686976157` success；`preview-6f1b942` 已发布并同步 `updates/preview.json` 与 README；`LEGADO_ANDROID_MIGRATION_FROM` 已撤下；真机迁移验收无记录待补，main 分支保护未开启 |

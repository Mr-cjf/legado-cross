# 1.0.16+17 发布证据（preview-b306b7d）

- 日期：2027-01-01
- 说明：本文件记录 1.0.16+17 首版预发布 `preview-b306b7d` 的发布证据（PR #26 合并 `b306b7d` 后发布，4 资产，macOS unsigned 未上传）。其后 PR #27 合并 `3356371` 发布了 `preview-3356371`（同版本 1.0.16+17，5 资产含 `legado-cross-macos-universal.zip`，Release id `505821074`，CI run `53034363454` success），PR #28 合并 `d0b1b26` 发布了当前预发布 `preview-d0b1b26`（3 资产：Android / Windows / `SHA256SUMS.txt`，Release id `505825344`，CI run `53034589886` success），下载入口已由 PR #32 / PR #33 同步；本文件作为 `preview-b306b7d` 的历史发布证据保留。
- 发布对象：GitHub 预发布 [preview-b306b7d](https://github.com/Mr-cjf/legado-cross/releases/tag/preview-b306b7d)（`映想 1.0.16 试用版`，prerelease，Release id `505814072`）
- 代码基线：`b306b7de6a8bcca6ec843bd0f046b1550874f74b`（PR #26 合并提交）
- 结论：发布已完成；CI run `53031899616` 为 `success`；4 个资产 `state=uploaded`，digest / size 与 `SHA256SUMS.txt` 一致；macOS unsigned 未上传；真机验收未做，验收项保持未勾选。

## 提交与 CI

- PR：#26（`feature/background-app-update` → `main`）。首次静态检查因既有 flaky `dart_io_source_http_client_retry_test` 失败，重跑通过后合并。
- 合并提交：`b306b7de6a8bcca6ec843bd0f046b1550874f74b`（7 位 `b306b7d`）。
- 关联提交：`451261f`、`cdf1c51`、`678a5dc`、`6cec3bf`。
- main CI run：[`53031899616`](https://github.com/Mr-cjf/legado-cross/actions/runs/53031899616)，`success`（12 success / 2 skipped），headSha `b306b7de6a8bcca6ec843bd0f046b1550874f74b`，event `push`，displayTitle `Merge pull request #26 from Mr-cjf/feature/background-app-update`。

## Release 资产

| 资产 | 大小（B） | sha256 | 下载 |
| --- | ---: | --- | --- |
| `legado-cross-android.apk` | 105366788 | `03a8a5b99cd8648d877a64a3f25b518f90b69800ce31be619c3acb6145ecb7c3` | [链接](https://github.com/Mr-cjf/legado-cross/releases/download/preview-b306b7d/legado-cross-android.apk) |
| `legado-cross-linux-x64.tar.gz` | 14339508 | `a9b1b03b640d0c5b25899955e58c6d98fec2a05f25272f9294ae1e9a631ba91a` | [链接](https://github.com/Mr-cjf/legado-cross/releases/download/preview-b306b7d/legado-cross-linux-x64.tar.gz) |
| `legado-cross-windows-x64.zip` | 16890833 | `cf93b49b3d264f1da39da2a41af7b2e9227b99d97040334071f801181377516c` | [链接](https://github.com/Mr-cjf/legado-cross/releases/download/preview-b306b7d/legado-cross-windows-x64.zip) |
| `SHA256SUMS.txt` | 282 | `dc14a30ccb4ab64597bf36656e6d109e0d407dda6946359d9a79283e8512d948` | [链接](https://github.com/Mr-cjf/legado-cross/releases/download/preview-b306b7d/SHA256SUMS.txt) |

- `gh release view preview-b306b7d --json name,tagName,targetCommitish,isPrerelease,url,body,assets` 确认：tag `preview-b306b7d`，name `映想 1.0.16 试用版`，`isPrerelease=true`，targetCommitish `b306b7de6a8bcca6ec843bd0f046b1550874f74b`，created_at `2026-12-31T20:16:52Z`，published_at `2026-12-31T20:39:06Z`。
- 4 个资产均 `state=uploaded`；Release 内顺序为 android → linux → windows → SHA256SUMS。
- `SHA256SUMS.txt` 下载内容为 3 行（仅 Android / Linux / Windows 三资产，与上表 digest 一致）；不含 macOS 行。
- APK 元数据：versionCode `17` / versionName `1.0.16` / label `映想`，签名证书 SHA-256 `b0579983c42ab2769e3e429172eb0fb58d12ea48446196b7f39117740056c3ec`（见 Release body）。

## 公开链接验证摘要

- `curl -I -L`（2027-01-01，本机）：
  - `https://github.com/Mr-cjf/legado-cross/releases/download/preview-b306b7d/legado-cross-android.apk` → 200
  - `https://github.com/Mr-cjf/legado-cross/releases/download/preview-b306b7d/legado-cross-linux-x64.tar.gz` → 200
  - `https://github.com/Mr-cjf/legado-cross/releases/download/preview-b306b7d/SHA256SUMS.txt` → 200，下载内容 3 行与资产 digest 一致
  - `https://github.com/Mr-cjf/legado-cross/releases/download/preview-b306b7d/legado-cross-windows-x64.zip` → 000（本机 curl 超时，重试仍超时）
  - `https://github.com/Mr-cjf/legado-cross/releases/tag/preview-b306b7d` → 000（同上）
- 本机对 github.com:443 存在间歇超时（`git fetch origin` 亦两次超时）；Windows zip 与 tag 页未能在本机直连验证，改由 GitHub API（`gh release view`）确认 release 存在、`isPrerelease=true`、4 资产 `state=uploaded` 且 digest / size 与 `SHA256SUMS.txt` 一致。Android / Linux / SHA256SUMS 直链已验证 200（重定向到 release-assets.githubusercontent.com）。

## 未包含项与后续

- macOS unsigned 未上传：本 Release 仅 4 资产，`SHA256SUMS.txt` 无 macOS 行；四端合并校验和中的 macOS 行未随本 Release 发布，`legado-cross-macos-universal.zip` 后由 `preview-3356371`（5 资产，Release id `505821074`，PR #27 合并 `3356371`）上传发布；当前预发布 `preview-d0b1b26` 仅 3 资产（Android / Windows / `SHA256SUMS.txt`）。
- 真机验收未做：Android 真机安装 / 升级、Windows 真实链路、Linux 实机、macOS 签名公证、iOS 均待验证；`docs/versions/background-app-update/README.md` 验收项未勾选部分保持未勾选。
- 已知限制（详见 Release body）：Windows / Linux 更新脚本 60s 超时；自动检查仅提示；五端真机未验收。

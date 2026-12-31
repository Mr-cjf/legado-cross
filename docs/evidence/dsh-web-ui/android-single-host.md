# Android dsh Web 单宿主：阶段验收记录

## 当前结论与证据边界

主分支基线为 `5ffed1a`。生产入口使用 `WebAgentHost` 单宿主；本轮已提供的 Linux 运行与离线测试结果如下。**这些结果不等于 Android 设备、系统 WebView 或正式 APK 已验收。** 本记录整理已有结果，未因编写文档而重新运行这些实验。

| 验证项 | 已验证结果 | 适用范围 |
| --- | --- | --- |
| Dart 实际宿主启停 | Linux ARM64，dsh `0.3.0rc2`；启动 3384 ms、重启 4321 ms、停止 906 ms | 实际 Linux 宿主运行，不是 Android 内置 Node 的设备结果 |
| 单实例与清理 | 采样 `maxConcurrent=1`，退出码 `0`，所检端口均可重新绑定 | 本次采样与退出检查；不外推所有生命周期场景 |
| 兼容前端 | `0.3.0-rc.3`，Linux Node `24.22.3` 独立扁平包实验；认证重定向 `303` 后页面 `200` | 独立兼容包实验，不是 Android 最终锁表或 APK 安装结果 |
| 静态资源与连接 | 91 个插件共 96 个资源均为 `200`；WebSocket 握手 `101` | 未验证 WebSocket 业务帧、模型请求或会话业务 |
| 启动器与迁移 | 26 项测试通过 | 对应测试范围内通过 |
| 单进程等回归 | 5 套、92 项测试通过 | 对应测试范围内通过，不等于完整平台验收 |

`0.3.0rc2` 是上述实际宿主实验版本，`0.3.0-rc.3` 是兼容前端实验版本，不应混写为同一套 Android 制品。独立扁平包成功不能证明 Android 最终依赖闭包、锁表、哈希或 APK 已经定版。

## 独立 adb 验证方法（待执行）

使用专用入口 [android_dsh_web_smoke.dart](../../../apps/reader/test_driver/android_dsh_web_smoke.dart)，不替换产品 `main`。该入口使用生产 Android 后端与独占临时数据目录，不读取产品数据、不使用真实凭据、不发送模型请求；首次准备运行时可能需要联网下载依赖。

前提：准备独立、可丢弃的 Android AVD 或测试设备，启用 adb，具备 Flutter、Android SDK/NDK 与构建所需缓存或网络。先记录系统版本、ABI、系统 WebView 提供方与版本；以下为操作说明，**不是已执行记录**。

在仓库根目录执行构建：

```bash
cd apps/reader
flutter build apk --debug --target test_driver/android_dsh_web_smoke.dart
adb devices -l
export ANDROID_SERIAL='<本次专用设备序列号>'
adb -s "$ANDROID_SERIAL" shell getprop ro.build.version.release
adb -s "$ANDROID_SERIAL" shell getprop ro.product.cpu.abi
adb -s "$ANDROID_SERIAL" shell dumpsys webviewupdate
adb -s "$ANDROID_SERIAL" shell pm path dev.example.legado_cross
```

若最后一步显示已安装同包名应用，停止并换用干净测试设备，不能覆盖现有阅读 App。仅在确认该包未安装后执行：

```bash
adb -s "$ANDROID_SERIAL" install build/app/outputs/flutter-apk/app-debug.apk
adb -s "$ANDROID_SERIAL" logcat -T 1 -s flutter:I '*:S' \
  | grep -F 'ANDROID_DSH_WEB_SMOKE'
```

保持日志监听，在另一终端设置同一 `ANDROID_SERIAL` 并启动专用 APK：

```bash
export ANDROID_SERIAL='<同一专用设备序列号>'
adb -s "$ANDROID_SERIAL" shell monkey -p dev.example.legado_cross \
  -c android.intent.category.LAUNCHER 1
```

保持 App 前台、设备解锁；运行时准备最长等待 20 分钟，页面可见性检查最长 90 秒。仅记录当轮固定阶段日志与布尔结论，不采集带 token 的 URL、页面正文、原始异常或凭据。应依次出现：

1. `[STAGE] runtime productionAndroid=true isolatedData=true`。
2. `[STAGE] host_ready webUriReady=true loopback=true`。
3. `[STAGE] webview_ok`，包括登录壳排除、非空前端、DOM 可见、命中测试和原生视图可见等固定布尔项。
4. `[STAGE] close_ok webUriCleared=true webPortFree=true servicePortsFree=true`。
5. 最终 `[RESULT] PASS webview=verified close=verified`。

脚本卸载 WebView 后走生产关闭流程，并以重新绑定检查 Web/MCP/调试端口释放；失败只输出固定阶段与 `FAIL`。验收时还须人工确认当轮真实页面可见，保存脱敏日志、设备/WebView 版本及构建对象；不能只凭历史 `PASS`、HTTP `200` 或认证页截图判成功。本入口不替代 [android_dsh_smoke.dart](../../../apps/reader/test_driver/android_dsh_smoke.dart) 的 MCP、升级与回退验收。

## 未验项与交付限制

- 当前未提供本轮 Android 真机或 AVD 的上述专用入口运行证据；系统 WebView 实际渲染、返回键、前后台、进程回收与缺失/过低版本提示均待验。
- WebSocket 业务帧、真实模型、真实会话及 Web 端 MCP 工具（至少 `list_sources` 与一个读写类工具）待验。
- Web 宿主下 Android 运行时更新、回退、对话保护及操作后的重连与端口释放待独立设备验收。
- Android 最终锁表、依赖闭包与哈希不在本轮既有实验结论内，不宣称已定版；新 APK 的构建、安装、正式入口与签名均不能据此判为通过。
- 正式签名、商店发布、Windows WebView2 真正渲染及其他未提供的平台结果均未由本记录验证；旧 SDK 路线的设备或 APK 证据不自动适用于当前 Web 路线。

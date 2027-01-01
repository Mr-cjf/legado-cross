import Flutter
import Foundation
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private static let appUpdateChannelName = "legado/app_update"
  private static let keepAliveChannelName = "legado/keep_alive"
  private static let releasePagePrefix = "https://github.com/Mr-cjf/legado-cross/releases/tag/"
  private static let releaseTagCharacters = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
  )
  private var keepAliveBackgroundTask: UIBackgroundTaskIdentifier = .invalid

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // 应用使用 UIScene 生命周期时系统不回调 AppDelegate 的后台方法，
    // 额外监听应用通知保证有限后台延长生效；begin/end 均有幂等保护，不会重复申请。
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(keepAliveDidEnterBackground(_:)),
      name: UIApplication.didEnterBackgroundNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(keepAliveWillEnterForeground(_:)),
      name: UIApplication.willEnterForegroundNotification,
      object: nil
    )
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // This app uses the UIScene lifecycle with the implicit Flutter engine: the
    // FlutterViewController's engine is owned by the scene, so the update channel is
    // registered here on the engine's own binary messenger.
    let channel = FlutterMethodChannel(
      name: AppDelegate.appUpdateChannelName,
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      self?.handleAppUpdateCall(call, result: result)
    }

    let keepAliveChannel = FlutterMethodChannel(
      name: AppDelegate.keepAliveChannelName,
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    keepAliveChannel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      self?.handleKeepAliveCall(call, result: result)
    }
  }

  private func handleKeepAliveCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "status":
      // 省略 apiLevel（Dart 侧解析为 null，避免被当成 Android API level 0）；
      // running 反映当前是否持有有限的后台任务。
      result([
        "supported": true,
        "running": keepAliveBackgroundTask != .invalid,
        "notificationsAllowed": true,
        "ignoringBatteryOptimizations": false,
        "platform": "ios",
        "mode": "limitedBackground",
      ] as [String: Any])
    case "start":
      result(["started": false] as [String: Any])
    case "stop":
      result(["stopped": false] as [String: Any])
    case "requestNotificationPermission":
      result(["requested": false, "granted": true] as [String: Any])
    case "openNotificationSettings":
      result(false)
    case "requestIgnoreBatteryOptimization":
      result(["requested": false, "ignoring": false] as [String: Any])
    case "openAppSettings":
      result(false)
    case "openAutoStartSettings":
      result(["opened": false] as [String: Any])
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // UIScene 生命周期下系统只回调 SceneDelegate 的 sceneDidEnterBackground 等，
  // AppDelegate 的 applicationDidEnterBackground/WillEnterForeground 不再被调用，
  // 因此后台任务只由 didFinishLaunchingWithOptions 注册的应用通知驱动。
  @objc private func keepAliveDidEnterBackground(_ note: Notification) {
    beginKeepAliveBackgroundTask()
  }

  @objc private func keepAliveWillEnterForeground(_ note: Notification) {
    endKeepAliveBackgroundTask()
  }

  // 进入后台时申请一段有限的后台运行时间，回前台或过期后立即结束。
  private func beginKeepAliveBackgroundTask() {
    guard keepAliveBackgroundTask == .invalid else { return }
    keepAliveBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "legado.keepalive") { [weak self] in
      self?.endKeepAliveBackgroundTask()
    }
  }

  private func endKeepAliveBackgroundTask() {
    guard keepAliveBackgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(keepAliveBackgroundTask)
    keepAliveBackgroundTask = .invalid
  }

  private func handleAppUpdateCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "currentVersion":
      result(currentVersion())
    case "openReleasePage":
      guard let rawUrl = call.arguments as? String,
            let url = AppDelegate.allowedReleasePageURL(rawUrl) else {
        result(FlutterError(code: "invalidUrl", message: "Release page URL is not allowed", details: nil))
        return
      }
      UIApplication.shared.open(url, options: [:]) { opened in
        if opened {
          result(nil)
        } else {
          result(FlutterError(code: "openFailed", message: "Unable to open release page", details: nil))
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func currentVersion() -> String {
    let info = Bundle.main.infoDictionary
    let shortVersion = info?["CFBundleShortVersionString"] as? String ?? ""
    let buildNumber = info?["CFBundleVersion"] as? String ?? ""
    return "\(shortVersion)+\(buildNumber)"
  }

  private static func allowedReleasePageURL(_ rawUrl: String) -> URL? {
    guard rawUrl.hasPrefix(releasePagePrefix) else {
      return nil
    }
    let tag = String(rawUrl.dropFirst(releasePagePrefix.count))
    guard tag.hasPrefix("preview-"),
          isAllowedReleaseTag(tag),
          let url = URL(string: rawUrl) else {
      return nil
    }
    return url
  }

  private static func isAllowedReleaseTag(_ tag: String) -> Bool {
    return tag.unicodeScalars.allSatisfy { releaseTagCharacters.contains($0) }
  }
}

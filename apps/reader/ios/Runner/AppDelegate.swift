import Flutter
import Foundation
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private static let appUpdateChannelName = "legado/app_update"
  private static let appUpdateNotificationChannelName = "legado/app_update_notification"
  private static let keepAliveChannelName = "legado/keep_alive"
  private static let releasePagePrefix = "https://github.com/Mr-cjf/legado-cross/releases/tag/"
  private static let releaseTagCharacters = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
  )
  private var keepAliveBackgroundTask: UIBackgroundTaskIdentifier = .invalid

  /// 应用更新通知桥（保持强引用：UNUserNotificationCenter.delegate 本身是弱引用）。
  private var appUpdateNotificationBridge: LegadoAppUpdateNotificationBridge?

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
    let messenger = engineBridge.applicationRegistrar.messenger()

    // This app uses the UIScene lifecycle with the implicit Flutter engine: the
    // FlutterViewController's engine is owned by the scene, so the update channel is
    // registered here on the engine's own binary messenger.
    let channel = FlutterMethodChannel(
      name: AppDelegate.appUpdateChannelName,
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      self?.handleAppUpdateCall(call, result: result)
    }

    // 应用更新通知通道（文本进度的本地通知；不依赖第三方通知插件）。
    let notificationChannel = FlutterMethodChannel(
      name: AppDelegate.appUpdateNotificationChannelName,
      binaryMessenger: messenger
    )
    let notificationBridge = LegadoAppUpdateNotificationBridge(channel: notificationChannel)
    notificationChannel.setMethodCallHandler { [weak notificationBridge] call, result in
      guard let notificationBridge = notificationBridge else {
        result(FlutterMethodNotImplemented)
        return
      }
      notificationBridge.handle(call, result: result)
    }
    notificationBridge.activate()
    appUpdateNotificationBridge = notificationBridge

    // 后台保活通道：iOS 仅提供系统允许的有限后台时间，不提供常驻服务。
    let keepAliveChannel = FlutterMethodChannel(
      name: AppDelegate.keepAliveChannelName,
      binaryMessenger: messenger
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

// ---------------------------------------------------------------------------
// 应用更新通知（UNUserNotificationCenter）
//
// 通道 `legado/app_update_notification`（Dart 侧见
// apps/reader/lib/services/app_update/app_update_notifier.dart）：
// - showProgress：文本进度通知（固定 identifier 原位替换；iOS 通知没有系统进度条，
//   进度文案由 Dart 侧组装，例如「24% · 24.3/101.8 MB」）；
// - showComplete / showFailed：完成 / 失败通知，复用同一 identifier 替换进度通知；
// - dismiss：撤回本功能发出的通知；
// - 用户点通知上的「取消下载」动作（cancellable 为 true 时出现）→
//   invokeMethod("cancelRequested")。
//
// 参数兼容 Map（title/body/progress/indeterminate/cancellable）与位置参数列表
// （title, body, progress, indeterminate, cancellable）两种传参方式。
// Live Activity 暂未实现（待确认）。
// ---------------------------------------------------------------------------
private final class LegadoAppUpdateNotificationBridge: NSObject, UNUserNotificationCenterDelegate {
  /// 所有更新通知共用一个 identifier：系统按 identifier 原地替换，避免进度通知堆积。
  private static let updateNotificationIdentifier = "legado.app_update"
  private static let progressCategoryIdentifier = "legado.app_update.progress"
  private static let resultCategoryIdentifier = "legado.app_update.result"
  private static let cancelActionIdentifier = "legado.app_update.cancel"

  private let channel: FlutterMethodChannel
  private var hasRequestedAuthorization = false
  private var authorizationReady = false
  private var authorizationWaiters: [() -> Void] = []

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
  }

  /// 注册通知分类（「取消下载」动作）并把本桥接对象设为通知中心代理。
  ///
  /// 本应用未接入其他通知类 Flutter 插件，因此接管 delegate 不影响既有能力；
  /// 若后续引入通知插件，需要在此处转发 delegate 回调。
  func activate() {
    let center = UNUserNotificationCenter.current()
    let cancelAction = UNNotificationAction(
      identifier: LegadoAppUpdateNotificationBridge.cancelActionIdentifier,
      title: "取消下载",
      options: []
    )
    let progressCategory = UNNotificationCategory(
      identifier: LegadoAppUpdateNotificationBridge.progressCategoryIdentifier,
      actions: [cancelAction],
      intentIdentifiers: [],
      options: []
    )
    let resultCategory = UNNotificationCategory(
      identifier: LegadoAppUpdateNotificationBridge.resultCategoryIdentifier,
      actions: [],
      intentIdentifiers: [],
      options: []
    )
    center.setNotificationCategories([progressCategory, resultCategory])
    center.delegate = self
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = Arguments(call.arguments)
    switch call.method {
    case "showProgress":
      post(
        title: arguments.resolvedTitle(fallback: "正在下载更新"),
        body: arguments.resolvedProgressBody,
        categoryIdentifier: arguments.cancellable
          ? LegadoAppUpdateNotificationBridge.progressCategoryIdentifier
          : nil,
        sound: nil
      )
    case "showComplete":
      post(
        title: arguments.resolvedTitle(fallback: "下载完成"),
        body: arguments.resolvedBody(fallback: "点击打开应用确认安装"),
        categoryIdentifier: LegadoAppUpdateNotificationBridge.resultCategoryIdentifier,
        sound: .default
      )
    case "showFailed":
      post(
        title: arguments.resolvedTitle(fallback: "下载失败"),
        body: arguments.resolvedBody(fallback: "点击打开应用重试"),
        categoryIdentifier: LegadoAppUpdateNotificationBridge.resultCategoryIdentifier,
        sound: .default
      )
    case "dismiss":
      removeNotification()
    default:
      result(FlutterMethodNotImplemented)
      return
    }
    // 通知是尽力而为的增强能力：同步返回 nil，投递在授权完成后异步进行，
    // 不因通知权限或投递失败阻塞 / 打断 Dart 侧的下载流程。
    result(nil)
  }

  // MARK: - 通知投递

  private func post(
    title: String,
    body: String,
    categoryIdentifier: String?,
    sound: UNNotificationSound?
  ) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = sound
    if let categoryIdentifier = categoryIdentifier {
      content.categoryIdentifier = categoryIdentifier
    }
    // trigger 为 nil 时立即投递；同 identifier 的请求会替换已展示 / 待投递的同名通知。
    let request = UNNotificationRequest(
      identifier: LegadoAppUpdateNotificationBridge.updateNotificationIdentifier,
      content: content,
      trigger: nil
    )
    whenAuthorized {
      UNUserNotificationCenter.current().add(request) { error in
        if let error = error {
          NSLog("Failed to post app update notification: %@", error.localizedDescription)
        }
      }
    }
  }

  private func removeNotification() {
    let center = UNUserNotificationCenter.current()
    let identifiers = [LegadoAppUpdateNotificationBridge.updateNotificationIdentifier]
    center.removePendingNotificationRequests(withIdentifiers: identifiers)
    center.removeDeliveredNotifications(withIdentifiers: identifiers)
  }

  // MARK: - 授权

  /// 首次发通知前请求系统授权；请求结果不阻塞投递（拒绝时系统静默丢弃通知）。
  /// 授权完成前的投递请求按调用顺序排队，保证最后一条进度通知生效。
  private func whenAuthorized(_ completion: @escaping () -> Void) {
    if authorizationReady {
      completion()
      return
    }
    authorizationWaiters.append(completion)
    guard !hasRequestedAuthorization else { return }
    hasRequestedAuthorization = true
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) {
      [weak self] _, _ in
      DispatchQueue.main.async {
        guard let self = self else { return }
        self.authorizationReady = true
        let waiters = self.authorizationWaiters
        self.authorizationWaiters = []
        for waiter in waiters {
          waiter()
        }
      }
    }
  }

  // MARK: - UNUserNotificationCenterDelegate

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    // 应用在前台时也展示通知；进度通知不带 sound，避免反复响铃。
    var options: UNNotificationPresentationOptions = [.banner, .list]
    if notification.request.content.sound != nil {
      options.formUnion(.sound)
    }
    completionHandler(options)
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        completionHandler()
        return
      }
      if response.actionIdentifier == LegadoAppUpdateNotificationBridge.cancelActionIdentifier {
        // 先撤回进行中的通知，再交由 Dart 侧更新管理器取消下载。
        self.removeNotification()
        self.channel.invokeMethod("cancelRequested", arguments: nil)
      }
      // 点击进度 / 完成 / 失败通知（默认动作）由系统把应用带到前台，无需额外处理。
      completionHandler()
    }
  }

  // MARK: - 参数解析

  private struct Arguments {
    let title: String
    let body: String
    let progress: Double?
    let indeterminate: Bool
    let cancellable: Bool

    init(_ raw: Any?) {
      var title = ""
      var body = ""
      var progress: Double?
      var indeterminate = false
      var cancellable = false

      if let map = raw as? [String: Any] {
        title = map["title"] as? String ?? ""
        body = map["body"] as? String ?? ""
        progress = (map["progress"] as? NSNumber)?.doubleValue
        indeterminate = (map["indeterminate"] as? NSNumber)?.boolValue ?? false
        cancellable = (map["cancellable"] as? NSNumber)?.boolValue ?? false
      } else if let list = raw as? [Any] {
        if list.count > 0, let value = list[0] as? String { title = value }
        if list.count > 1, let value = list[1] as? String { body = value }
        if list.count > 2 { progress = (list[2] as? NSNumber)?.doubleValue }
        if list.count > 3 { indeterminate = (list[3] as? NSNumber)?.boolValue ?? false }
        if list.count > 4 { cancellable = (list[4] as? NSNumber)?.boolValue ?? false }
      } else if let text = raw as? String {
        title = text
      }

      self.title = title
      self.body = body
      self.progress = progress
      self.indeterminate = indeterminate
      self.cancellable = cancellable
    }

    func resolvedTitle(fallback: String) -> String {
      return title.isEmpty ? fallback : title
    }

    func resolvedBody(fallback: String) -> String {
      return body.isEmpty ? fallback : body
    }

    /// 进度通知正文：优先使用 Dart 侧组装的完整文案（如「24% · 24.3/101.8 MB」），
    /// 缺省时在确定进度下回退为百分比文案；不确定进度保留空正文（与 macOS 实现一致）。
    var resolvedProgressBody: String {
      if !body.isEmpty { return body }
      guard !indeterminate, let progress = progress else { return "" }
      let clamped = min(max(progress, 0), 1)
      return "\(Int((clamped * 100).rounded()))%"
    }
  }
}

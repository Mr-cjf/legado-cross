import Cocoa
import FlutterMacOS
import UserNotifications

@main
class AppDelegate: FlutterAppDelegate, UNUserNotificationCenterDelegate {
  // 应用更新通知（Dart 侧：apps/reader/lib/services/app_update/app_update_notifier.dart）。
  // 通道协议：showProgress / showComplete / showFailed / dismiss；
  // 原生 → Dart：invokeMethod("cancelRequested")（用户点击通知上的「取消下载」）。
  private static let updateNotificationChannelName = "legado/app_update_notification"
  // 所有更新通知共用同一个 identifier：系统按 identifier 原地替换旧通知，避免进度通知堆积。
  // 也用于 dismiss 时撤回进行中与已展示的通知。
  private static let updateNotificationIdentifier = "legado.app_update"
  private static let progressCategoryIdentifier = "legado.app_update.progress"
  private static let resultCategoryIdentifier = "legado.app_update.result"
  private static let cancelActionIdentifier = "legado.app_update.cancel"

  private var updateNotificationChannel: FlutterMethodChannel?
  private var hasRequestedUpdateNotificationAuthorization = false

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func applicationDidFinishLaunching(_ notification: Notification) {
    // 父类 FlutterAppDelegate 未实现 applicationDidFinishLaunching，无需调用 super。
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    registerUpdateNotificationCategories(center)
    registerUpdateNotificationChannel()
  }

  // MARK: - FlutterMethodChannel

  private func registerUpdateNotificationChannel() {
    // MainMenu.xib 已将 mainFlutterWindow 出口连到主窗口（含 FlutterViewController）。
    let controller: FlutterViewController? =
      (mainFlutterWindow?.contentViewController as? FlutterViewController)
      ?? NSApp.windows.compactMap { $0.contentViewController as? FlutterViewController }.first
    guard let flutterViewController = controller else { return }

    let channel = FlutterMethodChannel(
      name: AppDelegate.updateNotificationChannelName,
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      self?.handleUpdateNotificationCall(call, result: result)
    }
    updateNotificationChannel = channel
  }

  private func handleUpdateNotificationCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments: [String: Any] = call.arguments as? [String: Any] ?? [:]

    switch call.method {
    case "showProgress":
      let title = arguments["title"] as? String ?? "正在下载更新"
      let progress = (arguments["progress"] as? NSNumber)?.doubleValue
      let indeterminate = arguments["indeterminate"] as? Bool ?? false
      let cancellable = arguments["cancellable"] as? Bool ?? false
      var body = arguments["body"] as? String ?? ""
      if body.isEmpty, let progress = progress, !indeterminate {
        body = "\(AppDelegate.percentText(progress))%"
      }
      // Dock 角标显示下载百分比；校验中（indeterminate）无百分比时保留上一次角标。
      updateDockBadge(progress: progress, indeterminate: indeterminate)
      postUpdateNotification(
        title: title,
        body: body,
        categoryIdentifier: cancellable ? AppDelegate.progressCategoryIdentifier : nil,
        sound: nil
      )
      result(nil)

    case "showComplete":
      let title = arguments["title"] as? String ?? "下载完成"
      let body = arguments["body"] as? String ?? "点击打开应用。"
      clearDockBadge()
      postUpdateNotification(
        title: title,
        body: body,
        categoryIdentifier: AppDelegate.resultCategoryIdentifier,
        sound: .default
      )
      result(nil)

    case "showFailed":
      let title = arguments["title"] as? String ?? "下载失败"
      let body = arguments["body"] as? String ?? "点击打开应用。"
      clearDockBadge()
      postUpdateNotification(
        title: title,
        body: body,
        categoryIdentifier: AppDelegate.resultCategoryIdentifier,
        sound: .default
      )
      result(nil)

    case "dismiss":
      clearDockBadge()
      removeUpdateNotification()
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Dock 角标

  private func updateDockBadge(progress: Double?, indeterminate: Bool) {
    guard !indeterminate, let progress = progress else { return }
    let label = "\(AppDelegate.percentText(progress))%"
    runOnMain {
      NSApp.dockTile.badgeLabel = label
      NSApp.dockTile.display()
    }
  }

  private func clearDockBadge() {
    runOnMain {
      NSApp.dockTile.badgeLabel = nil
      NSApp.dockTile.display()
    }
  }

  private static func percentText(_ progress: Double) -> Int {
    let clamped = min(max(progress, 0.0), 1.0)
    return Int((clamped * 100.0).rounded())
  }

  // MARK: - UNUserNotificationCenter

  private func registerUpdateNotificationCategories(_ center: UNUserNotificationCenter) {
    let cancelAction = UNNotificationAction(
      identifier: AppDelegate.cancelActionIdentifier,
      title: "取消下载",
      options: []
    )
    let progressCategory = UNNotificationCategory(
      identifier: AppDelegate.progressCategoryIdentifier,
      actions: [cancelAction],
      intentIdentifiers: [],
      options: []
    )
    let resultCategory = UNNotificationCategory(
      identifier: AppDelegate.resultCategoryIdentifier,
      actions: [],
      intentIdentifiers: [],
      options: []
    )
    center.setNotificationCategories([progressCategory, resultCategory])
  }

  private func postUpdateNotification(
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
    // trigger 为 nil 时立即投递；同 identifier 的请求会替换已展示/待投递的同名通知。
    let request = UNNotificationRequest(
      identifier: AppDelegate.updateNotificationIdentifier,
      content: content,
      trigger: nil
    )
    requestUpdateNotificationAuthorizationIfNeeded {
      UNUserNotificationCenter.current().add(request) { error in
        if let error = error {
          NSLog("Failed to post app update notification: %@", error.localizedDescription)
        }
      }
    }
  }

  private func removeUpdateNotification() {
    let center = UNUserNotificationCenter.current()
    let identifiers = [AppDelegate.updateNotificationIdentifier]
    center.removePendingNotificationRequests(withIdentifiers: identifiers)
    center.removeDeliveredNotifications(withIdentifiers: identifiers)
  }

  /// 首次发通知前请求系统授权；请求结果不阻塞投递（拒绝时系统静默丢弃通知）。
  private func requestUpdateNotificationAuthorizationIfNeeded(_ completion: @escaping () -> Void) {
    guard !hasRequestedUpdateNotificationAuthorization else {
      completion()
      return
    }
    hasRequestedUpdateNotificationAuthorization = true
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
      DispatchQueue.main.async {
        completion()
      }
    }
  }

  // MARK: - UNUserNotificationCenterDelegate

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    // 应用在前台时也要显示通知；进度通知不带 sound，避免反复响铃。
    var options: UNNotificationPresentationOptions = [.banner, .list]
    if notification.request.content.sound != nil {
      options.insert(.sound)
    }
    completionHandler(options)
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if response.actionIdentifier == AppDelegate.cancelActionIdentifier {
      notifyCancelRequested()
      completionHandler()
      return
    }
    // 点击进度/完成/失败通知（默认动作）：把应用与主窗口带到前台。
    activateAppForNotification()
    completionHandler()
  }

  // MARK: - 原生 → Dart

  private func notifyCancelRequested() {
    runOnMain { [weak self] in
      self?.updateNotificationChannel?.invokeMethod("cancelRequested", arguments: nil)
    }
  }

  private func activateAppForNotification() {
    runOnMain { [weak self] in
      if #available(macOS 14.0, *) {
        NSApp.activate()
      } else {
        NSApp.activate(ignoringOtherApps: true)
      }
      let window: NSWindow? =
        self?.mainFlutterWindow
        ?? NSApp.windows.first { $0.contentViewController is FlutterViewController }
      window?.makeKeyAndOrderFront(nil)
    }
  }

  private func runOnMain(_ work: @escaping () -> Void) {
    if Thread.isMainThread {
      work()
    } else {
      DispatchQueue.main.async(execute: work)
    }
  }
}

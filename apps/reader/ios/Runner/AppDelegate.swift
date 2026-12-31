import Flutter
import Foundation
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private static let appUpdateChannelName = "legado/app_update"
  private static let releasePagePrefix = "https://github.com/Mr-cjf/legado-cross/releases/tag/"
  private static let releaseTagCharacters = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"
  )

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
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

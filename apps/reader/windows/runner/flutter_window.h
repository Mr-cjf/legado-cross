#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"

namespace legado {
class AppUpdateNotifier;
}  // namespace legado

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // Registers the app-update channel with the current Flutter engine.
  void RegisterAppUpdateChannel();

  // Unregisters the app-update channel before the engine is destroyed.
  void UnregisterAppUpdateChannel();

  // Handles method calls on the app-update channel.
  void HandleAppUpdateCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // Registers the app-update notification channel with the current engine.
  void RegisterAppUpdateNotificationChannel();

  // Unregisters the app-update notification channel before the engine goes.
  void UnregisterAppUpdateNotificationChannel();

  // Handles method calls on the app-update notification channel.
  void HandleAppUpdateNotificationCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // Tells Dart that the user cancelled the update from a notification.
  void SendUpdateCancelRequested();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // The app-update channel; valid only while |flutter_controller_| is alive.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      app_update_channel_;

  // The app-update notification channel; valid only while
  // |flutter_controller_| is alive.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      app_update_notification_channel_;

  // Native Windows notification backend for update progress. Kept behind a
  // pimpl so WinRT and COM headers stay out of this header.
  std::unique_ptr<legado::AppUpdateNotifier> update_notifier_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_

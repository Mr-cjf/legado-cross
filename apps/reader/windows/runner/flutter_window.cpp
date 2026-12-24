#include "flutter_window.h"

#include <flutter/method_call.h>
#include <flutter/method_result.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <cstddef>
#include <cstdint>
#include <memory>
#include <optional>
#include <string>
#include <utility>

#include "flutter/generated_plugin_registrant.h"

namespace {

constexpr char kAppUpdateChannelName[] = "legado/app_update";
constexpr char kDownloadUrlPrefix[] =
    "https://github.com/Mr-cjf/legado-cross/releases/download/";
constexpr char kDownloadUrlSuffix[] = "/legado-cross-windows-x64.zip";
constexpr char kDownloadUnavailableCode[] = "downloadUnavailable";
constexpr char kDownloadUnavailableMessage[] =
    "Unable to open the download page. Please try again later.";
constexpr std::size_t kMaxTagLength = 100;

bool IsAsciiAlphanumeric(char character) {
  return (character >= '0' && character <= '9') ||
         (character >= 'A' && character <= 'Z') ||
         (character >= 'a' && character <= 'z');
}

bool IsAllowedTagCharacter(char character) {
  return IsAsciiAlphanumeric(character) || character == '-' ||
         character == '_' || character == '.' || character == '+';
}

// Accepts only the official release download URL. The tag segment must be a
// plain ASCII token with no path traversal, query, fragment, or escapes.
bool IsAllowedDownloadUrl(const std::string& url) {
  constexpr std::size_t prefix_size = sizeof(kDownloadUrlPrefix) - 1;
  constexpr std::size_t suffix_size = sizeof(kDownloadUrlSuffix) - 1;
  if (url.size() <= prefix_size + suffix_size) {
    return false;
  }
  if (url.compare(0, prefix_size, kDownloadUrlPrefix) != 0) {
    return false;
  }
  if (url.compare(url.size() - suffix_size, suffix_size, kDownloadUrlSuffix) !=
      0) {
    return false;
  }
  const std::string tag =
      url.substr(prefix_size, url.size() - prefix_size - suffix_size);
  if (tag.empty() || tag.size() > kMaxTagLength) {
    return false;
  }
  if (!IsAsciiAlphanumeric(tag.front())) {
    return false;
  }
  for (const char character : tag) {
    if (!IsAllowedTagCharacter(character)) {
      return false;
    }
  }
  return tag.find("..") == std::string::npos;
}

std::wstring WideFromUtf8(const std::string& text) {
  if (text.empty()) {
    return std::wstring();
  }
  const int length = ::MultiByteToWideChar(
      CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0);
  if (length <= 0) {
    return std::wstring();
  }
  std::wstring wide(static_cast<std::size_t>(length), L'\0');
  if (::MultiByteToWideChar(CP_UTF8, 0, text.data(),
                            static_cast<int>(text.size()), wide.data(),
                            length) != length) {
    return std::wstring();
  }
  return wide;
}

// Opens |url| in the default browser via ShellExecuteW without a shell.
bool OpenUrlInDefaultBrowser(const std::string& url) {
  const std::wstring wide_url = WideFromUtf8(url);
  if (wide_url.empty()) {
    return false;
  }
  const HINSTANCE instance = ::ShellExecuteW(nullptr, L"open", wide_url.c_str(),
                                             nullptr, nullptr, SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(instance) > 32;
}

std::string CurrentVersionString() {
  return std::to_string(FLUTTER_VERSION_MAJOR) + "." +
         std::to_string(FLUTTER_VERSION_MINOR) + "." +
         std::to_string(FLUTTER_VERSION_PATCH);
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  RegisterAppUpdateChannel();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  UnregisterAppUpdateChannel();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::RegisterAppUpdateChannel() {
  UnregisterAppUpdateChannel();
  app_update_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), kAppUpdateChannelName,
          &flutter::StandardMethodCodec::GetInstance());
  app_update_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HandleAppUpdateCall(call, std::move(result));
      });
}

void FlutterWindow::UnregisterAppUpdateChannel() {
  if (app_update_channel_) {
    app_update_channel_->SetMethodCallHandler(nullptr);
    app_update_channel_ = nullptr;
  }
}

void FlutterWindow::HandleAppUpdateCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method == "currentVersion") {
    flutter::EncodableMap version;
    version[flutter::EncodableValue("version")] =
        flutter::EncodableValue(CurrentVersionString());
    version[flutter::EncodableValue("build")] =
        flutter::EncodableValue(static_cast<int32_t>(FLUTTER_VERSION_BUILD));
    result->Success(flutter::EncodableValue(std::move(version)));
    return;
  }
  if (method == "openDownload") {
    const flutter::EncodableValue* arguments = call.arguments();
    const flutter::EncodableMap* map =
        arguments ? std::get_if<flutter::EncodableMap>(arguments) : nullptr;
    const flutter::EncodableValue* url_value = nullptr;
    if (map) {
      const auto entry = map->find(flutter::EncodableValue("url"));
      if (entry != map->end()) {
        url_value = &entry->second;
      }
    }
    const std::string* url =
        url_value ? std::get_if<std::string>(url_value) : nullptr;
    if (!url || !IsAllowedDownloadUrl(*url) ||
        !OpenUrlInDefaultBrowser(*url)) {
      result->Error(kDownloadUnavailableCode, kDownloadUnavailableMessage);
      return;
    }
    result->Success();
    return;
  }
  result->NotImplemented();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

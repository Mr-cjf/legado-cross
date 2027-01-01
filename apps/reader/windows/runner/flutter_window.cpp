#include "flutter_window.h"

#include <flutter/method_call.h>
#include <flutter/method_result.h>
#include <flutter/standard_method_codec.h>
#include <objbase.h>
#include <roapi.h>
#include <shellapi.h>
#include <winstring.h>

#pragma warning(push, 0)
#include <windows.data.xml.dom.h>
#include <windows.foundation.h>
#include <windows.ui.notifications.h>
#include <wrl/client.h>
#pragma warning(pop)

#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cwchar>
#include <memory>
#include <new>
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
constexpr char kAppUpdateNotificationChannelName[] =
    "legado/app_update_notification";
constexpr char kNotificationUnavailableCode[] = "notificationUnavailable";
constexpr char kNotificationUnavailableMessage[] =
    "Unable to show the update notification.";
constexpr wchar_t kUpdateAppUserModelId[] = L"LegadoCross.Update";
constexpr wchar_t kUpdateNotificationGroup[] = L"legado-cross-update";
constexpr wchar_t kUpdateNotificationTag[] = L"legado-cross-update-progress";
constexpr wchar_t kUpdateOpenArgument[] = L"legado-cross-update-open";
constexpr wchar_t kUpdateCancelArgument[] = L"legado-cross-update-cancel";
constexpr wchar_t kUpdateActivatorClsid[] =
    L"{3F1C8D1B-6A0E-4E00-9B9A-2E4A0F3F3D77}";
constexpr wchar_t kUpdateRegistrationMessage[] =
    L"LegadoCross.UpdateNotificationCancel";
// This target is not compiled with /utf-8, so non-ASCII text stays escaped:
// U+6620 U+60F3 is the app display name and U+53D6 U+6D88 is "cancel".
constexpr wchar_t kUpdateNotificationDisplayName[] = L"\u6620\u60F3";
constexpr wchar_t kUpdateCancelLabel[] = L"\u53D6\u6D88";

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

// ---------------------------------------------------------------------------
// Windows toast notification backend for app-update progress.
//
// Built on the WinRT ABI headers with WRL smart pointers instead of C++/WinRT:
// this target compiles with C++17, /WX and _HAS_EXCEPTIONS=0, which the
// C++/WinRT projection cannot satisfy.
// ---------------------------------------------------------------------------

// Owns an HSTRING created with WindowsCreateString.
class HStringValue {
 public:
  HStringValue() = default;
  ~HStringValue() { Reset(); }
  HStringValue(const HStringValue&) = delete;
  HStringValue& operator=(const HStringValue&) = delete;

  HRESULT Set(const std::wstring& text) {
    Reset();
    return ::WindowsCreateString(text.c_str(), static_cast<UINT32>(text.size()),
                                 &value_);
  }

  HRESULT Set(const wchar_t* text) { return Set(std::wstring(text)); }

  HSTRING Get() const { return value_; }

  void Reset() {
    if (value_ != nullptr) {
      ::WindowsDeleteString(value_);
      value_ = nullptr;
    }
  }

 private:
  HSTRING value_ = nullptr;
};

// Resolves the activation factory of |class_id| as |Interface|.
template <typename Interface>
HRESULT ActivationFactoryFor(const wchar_t* class_id,
                             Microsoft::WRL::ComPtr<Interface>& factory) {
  HStringValue class_name;
  const HRESULT created = class_name.Set(class_id);
  if (FAILED(created)) {
    return created;
  }
  Interface* raw = nullptr;
  const HRESULT hr = ::RoGetActivationFactory(
      class_name.Get(), __uuidof(Interface), reinterpret_cast<void**>(&raw));
  if (FAILED(hr)) {
    return hr;
  }
  factory.Attach(raw);
  return S_OK;
}

// Escapes |text| for use as Toast XML character data or attribute value.
std::wstring EscapeXmlText(const std::wstring& text) {
  std::wstring escaped;
  escaped.reserve(text.size());
  for (const wchar_t character : text) {
    switch (character) {
      case L'&':
        escaped += L"&amp;";
        break;
      case L'<':
        escaped += L"&lt;";
        break;
      case L'>':
        escaped += L"&gt;";
        break;
      case L'"':
        escaped += L"&quot;";
        break;
      case L'\'':
        escaped += L"&apos;";
        break;
      default:
        escaped += character;
        break;
    }
  }
  return escaped;
}

double ClampProgress(double progress) {
  if (!(progress > 0.0)) {
    // Also maps NaN to 0.
    return 0.0;
  }
  return progress > 1.0 ? 1.0 : progress;
}

std::wstring ProgressValueText(double progress) {
  wchar_t buffer[16] = {};
  ::swprintf_s(buffer, L"%.4f", ClampProgress(progress));
  return std::wstring(buffer);
}

std::wstring ProgressPercentText(double progress) {
  const int percent = static_cast<int>(ClampProgress(progress) * 100.0 + 0.5);
  return std::to_wstring(percent) + L"%";
}

// Returns the full path of the running executable, or an empty string.
std::wstring ExecutablePath() {
  std::wstring path(static_cast<std::size_t>(MAX_PATH), L'\0');
  for (int attempt = 0; attempt < 4; ++attempt) {
    const DWORD length = ::GetModuleFileNameW(
        nullptr, path.data(), static_cast<DWORD>(path.size()));
    if (length == 0) {
      return std::wstring();
    }
    if (static_cast<std::size_t>(length) + 1 < path.size()) {
      path.resize(length);
      return path;
    }
    path.assign(path.size() * 2, L'\0');
  }
  return std::wstring();
}

bool SetRegistryString(HKEY key, const wchar_t* value_name,
                       const std::wstring& value) {
  return ::RegSetValueExW(
             key, value_name, 0, REG_SZ,
             reinterpret_cast<const BYTE*>(value.c_str()),
             static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t))) ==
         ERROR_SUCCESS;
}

// Registers the unpackaged app identity the Windows toast platform needs and
// the COM activator that receives toast button clicks. Best effort: a failure
// only drops cancel-from-notification, never the download itself.
void RegisterUpdateNotificationIdentity() {
  const std::wstring app_id_path =
      std::wstring(L"Software\\Classes\\AppUserModelId\\") +
      kUpdateAppUserModelId;
  HKEY app_id_key = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, app_id_path.c_str(), 0, nullptr, 0,
                        KEY_SET_VALUE, nullptr, &app_id_key,
                        nullptr) == ERROR_SUCCESS) {
    SetRegistryString(app_id_key, L"DisplayName",
                      kUpdateNotificationDisplayName);
    // CustomActivator is the value the shell reads; ToastActivatorCLSID is
    // written as well so either spelling resolves to the same class.
    SetRegistryString(app_id_key, L"CustomActivator", kUpdateActivatorClsid);
    SetRegistryString(app_id_key, L"ToastActivatorCLSID",
                      kUpdateActivatorClsid);
    ::RegCloseKey(app_id_key);
  }

  const std::wstring executable = ExecutablePath();
  if (executable.empty()) {
    return;
  }
  const std::wstring server_path =
      std::wstring(L"Software\\Classes\\CLSID\\") + kUpdateActivatorClsid +
      L"\\LocalServer32";
  HKEY server_key = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, server_path.c_str(), 0, nullptr, 0,
                        KEY_SET_VALUE, nullptr, &server_key,
                        nullptr) == ERROR_SUCCESS) {
    SetRegistryString(server_key, nullptr, L"\"" + executable + L"\"");
    ::RegCloseKey(server_key);
  }
}

// Layout of NOTIFICATION_USER_INPUT_DATA; redeclared so the runner does not
// depend on NotificationActivationCallback.h.
struct UpdateNotificationUserInputData {
  LPCWSTR key;
  LPCWSTR value;
};

// {53E31837-6600-4A81-9395-75CFE94E7612} is the IID of
// INotificationActivationCallback, the interface the toast platform calls on a
// registered COM activator.
// COM objects keep their ABI vtable layout, so none of these types may gain a
// virtual destructor (C4265).
#pragma warning(push)
#pragma warning(disable : 4265)
struct __declspec(uuid("53e31837-6600-4a81-9395-75cfe94e7612"))
    UpdateNotificationActivationCallback : public IUnknown {
  virtual HRESULT STDMETHODCALLTYPE Activate(
      LPCWSTR app_user_model_id, LPCWSTR invoked_args,
      const UpdateNotificationUserInputData* data, ULONG data_count) = 0;
};

// Receives toast activations and forwards "cancel" to the runner window.
class UpdateCancelActivator final : public UpdateNotificationActivationCallback {
 public:
  UpdateCancelActivator(HWND window, UINT cancel_message)
      : window_(window), cancel_message_(cancel_message) {}

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void** object) override {
    if (object == nullptr) {
      return E_POINTER;
    }
    if (riid == IID_IUnknown ||
        riid == __uuidof(UpdateNotificationActivationCallback)) {
      *object = static_cast<UpdateNotificationActivationCallback*>(this);
      AddRef();
      return S_OK;
    }
    *object = nullptr;
    return E_NOINTERFACE;
  }

  ULONG STDMETHODCALLTYPE AddRef() override {
    return static_cast<ULONG>(::InterlockedIncrement(&references_));
  }

  ULONG STDMETHODCALLTYPE Release() override {
    const LONG remaining = ::InterlockedDecrement(&references_);
    if (remaining == 0) {
      delete this;
    }
    return static_cast<ULONG>(remaining);
  }

  HRESULT STDMETHODCALLTYPE Activate(LPCWSTR /*app_user_model_id*/,
                                     LPCWSTR invoked_args,
                                     const UpdateNotificationUserInputData*,
                                     ULONG) override {
    if (invoked_args != nullptr &&
        ::wcsstr(invoked_args, kUpdateCancelArgument) != nullptr) {
      ::PostMessageW(window_, cancel_message_, 0, 0);
    }
    return S_OK;
  }

 private:
  ~UpdateCancelActivator() = default;

  LONG references_ = 1;
  HWND window_;
  UINT cancel_message_;
};

// COM class factory that hands out |UpdateCancelActivator| instances.
class UpdateCancelActivatorFactory final : public IClassFactory {
 public:
  UpdateCancelActivatorFactory(HWND window, UINT cancel_message)
      : window_(window), cancel_message_(cancel_message) {}

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void** object) override {
    if (object == nullptr) {
      return E_POINTER;
    }
    if (riid == IID_IUnknown || riid == IID_IClassFactory) {
      *object = static_cast<IClassFactory*>(this);
      AddRef();
      return S_OK;
    }
    *object = nullptr;
    return E_NOINTERFACE;
  }

  ULONG STDMETHODCALLTYPE AddRef() override {
    return static_cast<ULONG>(::InterlockedIncrement(&references_));
  }

  ULONG STDMETHODCALLTYPE Release() override {
    const LONG remaining = ::InterlockedDecrement(&references_);
    if (remaining == 0) {
      delete this;
    }
    return static_cast<ULONG>(remaining);
  }

  HRESULT STDMETHODCALLTYPE CreateInstance(IUnknown* outer, REFIID riid,
                                           void** object) override {
    if (object == nullptr) {
      return E_POINTER;
    }
    *object = nullptr;
    if (outer != nullptr) {
      return CLASS_E_NOAGGREGATION;
    }
    auto* activator =
        new (std::nothrow) UpdateCancelActivator(window_, cancel_message_);
    if (activator == nullptr) {
      return E_OUTOFMEMORY;
    }
    const HRESULT hr = activator->QueryInterface(riid, object);
    activator->Release();
    return hr;
  }

  HRESULT STDMETHODCALLTYPE LockServer(BOOL) override { return S_OK; }

 private:
  ~UpdateCancelActivatorFactory() = default;

  LONG references_ = 1;
  HWND window_;
  UINT cancel_message_;
};
#pragma warning(pop)

// Reads a named argument, falling back to |index| so the channel accepts both
// a map and a positional list.
const flutter::EncodableValue* FindArgument(
    const flutter::EncodableValue* arguments, const char* name,
    std::size_t index) {
  if (arguments == nullptr) {
    return nullptr;
  }
  if (const auto* map = std::get_if<flutter::EncodableMap>(arguments)) {
    const auto entry = map->find(flutter::EncodableValue(std::string(name)));
    return entry == map->end() ? nullptr : &entry->second;
  }
  if (const auto* list = std::get_if<flutter::EncodableList>(arguments)) {
    return index < list->size() ? &(*list)[index] : nullptr;
  }
  return nullptr;
}

std::wstring ReadTextArgument(const flutter::EncodableValue* arguments,
                              const char* name, std::size_t index) {
  const flutter::EncodableValue* value = FindArgument(arguments, name, index);
  const std::string* text = value ? std::get_if<std::string>(value) : nullptr;
  return text ? WideFromUtf8(*text) : std::wstring();
}

bool ReadBoolArgument(const flutter::EncodableValue* arguments, const char* name,
                      std::size_t index) {
  const flutter::EncodableValue* value = FindArgument(arguments, name, index);
  if (value == nullptr) {
    return false;
  }
  if (const auto* flag = std::get_if<bool>(value)) {
    return *flag;
  }
  // Windows SDK headers (rpcndr.h) define |small| as a macro for char, so the
  // integer locals must not use that name.
  if (const auto* int32_value = std::get_if<int32_t>(value)) {
    return *int32_value != 0;
  }
  if (const auto* int64_value = std::get_if<int64_t>(value)) {
    return *int64_value != 0;
  }
  return false;
}

bool ReadProgressArgument(const flutter::EncodableValue* arguments,
                          double* progress) {
  const flutter::EncodableValue* value = FindArgument(arguments, "progress", 2);
  if (value == nullptr) {
    return false;
  }
  if (const auto* number = std::get_if<double>(value)) {
    *progress = *number;
    return true;
  }
  if (const auto* int32_value = std::get_if<int32_t>(value)) {
    *progress = static_cast<double>(*int32_value);
    return true;
  }
  if (const auto* int64_value = std::get_if<int64_t>(value)) {
    *progress = static_cast<double>(*int64_value);
    return true;
  }
  return false;
}

}  // namespace

namespace legado {

using ABI::Windows::Data::Xml::Dom::IXmlDocument;
using ABI::Windows::Data::Xml::Dom::IXmlDocumentIO;
using ABI::Windows::UI::Notifications::IToastNotification;
using ABI::Windows::UI::Notifications::IToastNotification2;
using ABI::Windows::UI::Notifications::IToastNotificationFactory;
using ABI::Windows::UI::Notifications::IToastNotificationHistory;
using ABI::Windows::UI::Notifications::IToastNotificationManagerStatics;
using ABI::Windows::UI::Notifications::IToastNotificationManagerStatics2;
using ABI::Windows::UI::Notifications::IToastNotifier;
using Microsoft::WRL::ComPtr;

namespace {

// Loads |xml| into the XML document the toast API consumes.
HRESULT CreateXmlDocument(HSTRING xml, ComPtr<IXmlDocument>& document) {
  ComPtr<IXmlDocument> loaded;
  const HRESULT factory_result =
      ActivationFactoryFor(L"Windows.Data.Xml.Dom.XmlDocument", loaded);
  if (FAILED(factory_result)) {
    return factory_result;
  }
  ComPtr<IXmlDocumentIO> document_io;
  const HRESULT io_result = loaded.As(&document_io);
  if (FAILED(io_result)) {
    return io_result;
  }
  const HRESULT load_result = document_io->LoadXml(xml);
  if (FAILED(load_result)) {
    return load_result;
  }
  document = loaded;
  return S_OK;
}

}  // namespace

// Owns the Windows toast shown for an in-app update download.
//
// Every toast reuses one tag and group, so refreshing the progress replaces the
// previous notification instead of stacking new ones. All calls are best
// effort: a platform or app-identity failure returns false and the update flow
// keeps working.
class AppUpdateNotifier {
 public:
  AppUpdateNotifier() = default;
  ~AppUpdateNotifier() { Shutdown(); }

  AppUpdateNotifier(const AppUpdateNotifier&) = delete;
  AppUpdateNotifier& operator=(const AppUpdateNotifier&) = delete;

  // Registers WinRT, the unpackaged app identity and the toast activator.
  void Initialize(HWND window) {
    if (window_ != nullptr) {
      return;
    }
    window_ = window;
    // The runner already called CoInitializeEx(COINIT_APARTMENTTHREADED) on
    // this thread, so RoInitialize returns S_FALSE here. RPC_E_CHANGED_MODE
    // still leaves WinRT usable, but then this class must not call
    // RoUninitialize.
    const HRESULT ro_result = ::RoInitialize(RO_INIT_SINGLETHREADED);
    if (SUCCEEDED(ro_result)) {
      ro_initialized_ = true;
    } else if (ro_result != RPC_E_CHANGED_MODE) {
      return;
    }
    cancel_message_ = ::RegisterWindowMessageW(kUpdateRegistrationMessage);
    RegisterUpdateNotificationIdentity();
    RegisterActivator();
  }

  void Shutdown() {
    Dismiss();
    if (activator_cookie_ != 0) {
      ::CoRevokeClassObject(activator_cookie_);
      activator_cookie_ = 0;
    }
    if (activator_factory_ != nullptr) {
      activator_factory_->Release();
      activator_factory_ = nullptr;
    }
    last_notification_.Reset();
    toast_notifier_.Reset();
    manager_statics_.Reset();
    if (ro_initialized_) {
      ::RoUninitialize();
      ro_initialized_ = false;
    }
    window_ = nullptr;
    cancel_message_ = 0;
  }

  bool IsCancelMessage(UINT message) const {
    return cancel_message_ != 0 && message == cancel_message_;
  }

  bool ShowProgress(const std::wstring& title, const std::wstring& body,
                    bool has_progress, double progress, bool cancellable) {
    std::wstring xml = L"<toast launch=\"";
    xml += kUpdateOpenArgument;
    xml += L"\"><visual><binding template=\"ToastGeneric\"><text>";
    xml += EscapeXmlText(title);
    xml += L"</text><text>";
    xml += EscapeXmlText(body);
    xml += L"</text>";
    if (has_progress) {
      xml += L"<progress value=\"";
      xml += ProgressValueText(progress);
      xml += L"\" valueStringOverride=\"";
      xml += ProgressPercentText(progress);
      xml += L"\"/>";
    } else {
      // Omitting value makes the progress bar indeterminate.
      xml += L"<progress/>";
    }
    xml += L"</binding></visual><audio silent=\"true\"/>";
    if (cancellable) {
      xml += L"<actions><action content=\"";
      xml += kUpdateCancelLabel;
      xml += L"\" arguments=\"";
      xml += kUpdateCancelArgument;
      xml += L"\" activationType=\"background\"/></actions>";
    }
    xml += L"</toast>";
    // Only the first progress toast may pop up; later refreshes replace the
    // same tag quietly.
    const bool shown = ShowToast(xml, progress_visible_);
    if (shown) {
      progress_visible_ = true;
    }
    return shown;
  }

  bool ShowResult(const std::wstring& title, const std::wstring& body) {
    std::wstring xml = L"<toast launch=\"";
    xml += kUpdateOpenArgument;
    xml += L"\"><visual><binding template=\"ToastGeneric\"><text>";
    xml += EscapeXmlText(title);
    xml += L"</text><text>";
    xml += EscapeXmlText(body);
    xml += L"</text></binding></visual></toast>";
    progress_visible_ = false;
    return ShowToast(xml, false);
  }

  void Dismiss() {
    if (manager_statics_.Get() != nullptr) {
      ComPtr<IToastNotificationManagerStatics2> statics2;
      if (SUCCEEDED(manager_statics_.As(&statics2))) {
        ComPtr<IToastNotificationHistory> history;
        if (SUCCEEDED(statics2->get_History(history.GetAddressOf()))) {
          HStringValue group;
          HStringValue tag;
          HStringValue app_id;
          if (SUCCEEDED(group.Set(kUpdateNotificationGroup)) &&
              SUCCEEDED(tag.Set(kUpdateNotificationTag)) &&
              SUCCEEDED(app_id.Set(kUpdateAppUserModelId))) {
            // Remove(tag, group, applicationId) clears the toast from both the
            // screen and Action Center.
            history->Remove(tag.Get(), group.Get(), app_id.Get());
          }
        }
      }
    }
    if (toast_notifier_.Get() != nullptr &&
        last_notification_.Get() != nullptr) {
      toast_notifier_->Hide(last_notification_.Get());
    }
    last_notification_.Reset();
    progress_visible_ = false;
  }

 private:
  // Creates (or reuses) the toast notifier bound to the app identity.
  bool EnsureToastNotifier() {
    if (toast_notifier_.Get() != nullptr) {
      return true;
    }
    ComPtr<IToastNotificationManagerStatics> statics;
    if (FAILED(ActivationFactoryFor(
            L"Windows.UI.Notifications.ToastNotificationManager", statics))) {
      return false;
    }
    HStringValue app_id;
    if (FAILED(app_id.Set(kUpdateAppUserModelId))) {
      return false;
    }
    ComPtr<IToastNotifier> notifier;
    // The overload taking an application id is projected as
    // CreateToastNotifierWithId in the ABI header.
    if (FAILED(statics->CreateToastNotifierWithId(
            app_id.Get(), notifier.GetAddressOf()))) {
      return false;
    }
    manager_statics_ = statics;
    toast_notifier_ = notifier;
    return true;
  }

  bool ShowToast(const std::wstring& xml, bool suppress_popup) {
    if (!EnsureToastNotifier()) {
      return false;
    }
    HStringValue xml_text;
    if (FAILED(xml_text.Set(xml))) {
      return false;
    }
    ComPtr<IXmlDocument> document;
    if (FAILED(CreateXmlDocument(xml_text.Get(), document))) {
      return false;
    }
    ComPtr<IToastNotificationFactory> factory;
    if (FAILED(ActivationFactoryFor(
            L"Windows.UI.Notifications.ToastNotification", factory))) {
      return false;
    }
    ComPtr<IToastNotification> notification;
    if (FAILED(factory->CreateToastNotification(document.Get(),
                                                notification.GetAddressOf()))) {
      return false;
    }
    HStringValue tag;
    HStringValue group;
    if (SUCCEEDED(tag.Set(kUpdateNotificationTag)) &&
        SUCCEEDED(group.Set(kUpdateNotificationGroup))) {
      ComPtr<IToastNotification2> notification2;
      if (SUCCEEDED(notification.As(&notification2))) {
        notification2->put_Tag(tag.Get());
        notification2->put_Group(group.Get());
        notification2->put_SuppressPopup(suppress_popup);
      }
    }
    if (FAILED(toast_notifier_->Show(notification.Get()))) {
      return false;
    }
    last_notification_ = notification;
    return true;
  }

  void RegisterActivator() {
    if (activator_factory_ != nullptr || window_ == nullptr ||
        cancel_message_ == 0) {
      return;
    }
    GUID clsid = {};
    if (FAILED(::CLSIDFromString(kUpdateActivatorClsid, &clsid))) {
      return;
    }
    auto* factory = new (std::nothrow)
        UpdateCancelActivatorFactory(window_, cancel_message_);
    if (factory == nullptr) {
      return;
    }
    DWORD cookie = 0;
    // REGCLS_MULTIPLEUSE lets the running process serve toast activations
    // instead of starting a second copy of the app.
    const HRESULT hr = ::CoRegisterClassObject(
        clsid, factory, CLSCTX_LOCAL_SERVER, REGCLS_MULTIPLEUSE, &cookie);
    if (FAILED(hr)) {
      factory->Release();
      return;
    }
    activator_factory_ = factory;
    activator_cookie_ = cookie;
  }

  HWND window_ = nullptr;
  UINT cancel_message_ = 0;
  bool ro_initialized_ = false;
  bool progress_visible_ = false;
  DWORD activator_cookie_ = 0;
  IClassFactory* activator_factory_ = nullptr;
  ComPtr<IToastNotificationManagerStatics> manager_statics_;
  ComPtr<IToastNotifier> toast_notifier_;
  ComPtr<IToastNotification> last_notification_;
};

}  // namespace legado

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
  RegisterAppUpdateNotificationChannel();
  update_notifier_ = std::make_unique<legado::AppUpdateNotifier>();
  update_notifier_->Initialize(GetHandle());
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
  UnregisterAppUpdateNotificationChannel();
  if (update_notifier_) {
    update_notifier_->Shutdown();
    update_notifier_ = nullptr;
  }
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

void FlutterWindow::RegisterAppUpdateNotificationChannel() {
  UnregisterAppUpdateNotificationChannel();
  app_update_notification_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          kAppUpdateNotificationChannelName,
          &flutter::StandardMethodCodec::GetInstance());
  app_update_notification_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HandleAppUpdateNotificationCall(call, std::move(result));
      });
}

void FlutterWindow::UnregisterAppUpdateNotificationChannel() {
  if (app_update_notification_channel_) {
    app_update_notification_channel_->SetMethodCallHandler(nullptr);
    app_update_notification_channel_ = nullptr;
  }
}

void FlutterWindow::HandleAppUpdateNotificationCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (!update_notifier_) {
    result->Error(kNotificationUnavailableCode,
                  kNotificationUnavailableMessage);
    return;
  }
  const std::string& method = call.method_name();
  const flutter::EncodableValue* arguments = call.arguments();
  if (method == "dismiss") {
    update_notifier_->Dismiss();
    result->Success();
    return;
  }
  const std::wstring title = ReadTextArgument(arguments, "title", 0);
  const std::wstring body = ReadTextArgument(arguments, "body", 1);
  if (method == "showProgress") {
    const bool indeterminate = ReadBoolArgument(arguments, "indeterminate", 3);
    double progress = 0.0;
    const bool has_progress =
        !indeterminate && ReadProgressArgument(arguments, &progress);
    const bool cancellable = ReadBoolArgument(arguments, "cancellable", 4);
    if (update_notifier_->ShowProgress(title, body, has_progress, progress,
                                       cancellable)) {
      result->Success();
    } else {
      result->Error(kNotificationUnavailableCode,
                    kNotificationUnavailableMessage);
    }
    return;
  }
  if (method == "showComplete" || method == "showFailed") {
    if (update_notifier_->ShowResult(title, body)) {
      result->Success();
    } else {
      result->Error(kNotificationUnavailableCode,
                    kNotificationUnavailableMessage);
    }
    return;
  }
  result->NotImplemented();
}

void FlutterWindow::SendUpdateCancelRequested() {
  if (app_update_notification_channel_) {
    // InvokeMethod takes the arguments as a unique_ptr; a default constructed
    // EncodableValue encodes as null, matching invokeMethod('cancelRequested').
    app_update_notification_channel_->InvokeMethod(
        "cancelRequested", std::make_unique<flutter::EncodableValue>());
  }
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

  // Toast button clicks arrive through the COM activator, which posts this
  // registered message so the channel is called on the platform thread.
  if (update_notifier_ && update_notifier_->IsCancelMessage(message)) {
    SendUpdateCancelRequested();
    return 0;
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

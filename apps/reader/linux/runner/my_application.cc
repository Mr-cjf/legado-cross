#include "my_application.h"

#include <flutter_linux/flutter_linux.h>

#include <gio/gio.h>

#include "flutter/generated_plugin_registrant.h"

// 应用更新通知（Dart 侧 MethodChannel `legado/app_update_notification`）：
// 用 GNotification 发送纯文本更新通知。进度、完成、失败共用同一个固定通知
// id，同 id 再次发送即原位替换，避免每次进度刷新都弹出新通知。
// 协议：showProgress(title, body, progress, indeterminate, cancellable)、
// showComplete(title, body)、showFailed(title, body)、dismiss；
// 用户点击通知上的「取消下载」按钮时回调 invokeMethod('cancelRequested')。
static constexpr char kUpdateNotificationChannel[] =
    "legado/app_update_notification";
static constexpr char kUpdateNotificationId[] = "app-update";
static constexpr char kUpdateNotificationIcon[] = APPLICATION_ID;
static constexpr char kUpdateCancelAction[] = "cancel-update";
static constexpr char kUpdateCancelActionTarget[] = "app.cancel-update";
static constexpr char kUpdateCancelActionLabel[] = "取消下载";

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* update_notification_channel;
  GSimpleAction* update_cancel_action;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// 从方法参数（Map）里取一项；参数不是 Map 时返回 nullptr。
static FlValue* update_notification_lookup(FlValue* args, const gchar* key) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return nullptr;
  }
  return fl_value_lookup_string(args, key);
}

// 读取字符串参数；缺失或类型不符返回 nullptr（调用方负责 g_free）。
// 兼容把整个参数直接写成字符串的调用方：此时字符串视为 body，标题保留默认。
static gchar* update_notification_string_arg(FlValue* args, const gchar* key) {
  if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_STRING &&
      g_strcmp0(key, "body") == 0) {
    const gchar* text = fl_value_get_string(args);
    return text == nullptr ? nullptr : g_strdup(text);
  }
  FlValue* value = update_notification_lookup(args, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
    return nullptr;
  }
  const gchar* text = fl_value_get_string(value);
  return text == nullptr ? nullptr : g_strdup(text);
}

static gboolean update_notification_bool_arg(FlValue* args,
                                             const gchar* key,
                                             gboolean fallback) {
  FlValue* value = update_notification_lookup(args, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_BOOL) {
    return fallback;
  }
  return fl_value_get_bool(value) ? TRUE : FALSE;
}

// 读取进度并归一化为 0–100 的百分比：Dart 侧传 0–1 的浮点视为比例，
// 其余（整数或大于 1 的浮点）视为百分比。
static gboolean update_notification_percent_arg(FlValue* args,
                                                const gchar* key,
                                                gdouble* out_percent) {
  FlValue* value = update_notification_lookup(args, key);
  if (value == nullptr) {
    return FALSE;
  }
  gdouble raw = 0;
  FlValueType type = fl_value_get_type(value);
  if (type == FL_VALUE_TYPE_INT) {
    raw = static_cast<gdouble>(fl_value_get_int(value));
  } else if (type == FL_VALUE_TYPE_FLOAT) {
    raw = fl_value_get_float(value);
    if (raw <= 1.0) {
      raw *= 100.0;
    }
  } else {
    return FALSE;
  }
  if (raw < 0) {
    raw = 0;
  }
  if (raw > 100) {
    raw = 100;
  }
  *out_percent = raw;
  return TRUE;
}

// 通知标题：优先用调用方传入的 title，缺失或为空时用默认文案。
static gchar* update_notification_resolve_title(FlValue* args,
                                                const gchar* fallback) {
  gchar* title = update_notification_string_arg(args, "title");
  if (title == nullptr || title[0] == '\0') {
    g_free(title);
    return g_strdup(fallback);
  }
  return title;
}

// 用当前应用发送/替换文本更新通知（固定通知 id）。
static void send_update_notification(MyApplication* self,
                                     const gchar* title,
                                     const gchar* body,
                                     gboolean cancellable,
                                     gboolean high_priority) {
  g_autoptr(GNotification) notification = g_notification_new(title);
  if (body != nullptr && body[0] != '\0') {
    g_notification_set_body(notification, body);
  }
  g_autoptr(GIcon) icon = G_ICON(g_themed_icon_new(kUpdateNotificationIcon));
  g_notification_set_icon(notification, icon);
  g_notification_set_priority(
      notification, high_priority ? G_NOTIFICATION_PRIORITY_HIGH
                                  : G_NOTIFICATION_PRIORITY_NORMAL);
  if (cancellable) {
    g_notification_add_button(notification, kUpdateCancelActionLabel,
                              kUpdateCancelActionTarget);
  }
  g_application_send_notification(G_APPLICATION(self), kUpdateNotificationId,
                                  notification);
}

static void update_notification_respond_success(FlMethodCall* method_call) {
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond_success(method_call, nullptr, &error)) {
    g_warning("Failed to respond to update notification call: %s",
              error != nullptr ? error->message : "unknown error");
  }
}

// 通知「取消下载」按钮 → Dart 侧 invokeMethod('cancelRequested')。
static void update_notification_cancel_action_cb(GSimpleAction* /*action*/,
                                                 GVariant* /*parameter*/,
                                                 gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->update_notification_channel == nullptr) {
    return;
  }
  fl_method_channel_invoke_method(self->update_notification_channel,
                                  "cancelRequested", nullptr, nullptr, nullptr,
                                  nullptr);
}

// 处理 Dart 侧 `legado/app_update_notification` 通道调用。
static void update_notification_method_call_cb(FlMethodChannel* /*channel*/,
                                               FlMethodCall* method_call,
                                               gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);

  if (g_strcmp0(method, "showProgress") == 0) {
    g_autofree gchar* title =
        update_notification_resolve_title(args, "正在下载更新");
    g_autofree gchar* body = update_notification_string_arg(args, "body");
    if (body == nullptr || body[0] == '\0') {
      g_free(body);
      gdouble percent = 0;
      if (!update_notification_bool_arg(args, "indeterminate", FALSE) &&
          update_notification_percent_arg(args, "progress", &percent)) {
        body = g_strdup_printf("%d%%", static_cast<gint>(percent + 0.5));
      } else {
        body = g_strdup("正在下载更新…");
      }
    }
    gboolean cancellable =
        update_notification_bool_arg(args, "cancellable", FALSE);
    send_update_notification(self, title, body, cancellable, FALSE);
    update_notification_respond_success(method_call);
    return;
  }
  if (g_strcmp0(method, "showComplete") == 0) {
    g_autofree gchar* title =
        update_notification_resolve_title(args, "下载完成");
    g_autofree gchar* body = update_notification_string_arg(args, "body");
    send_update_notification(self, title, body, FALSE, TRUE);
    update_notification_respond_success(method_call);
    return;
  }
  if (g_strcmp0(method, "showFailed") == 0) {
    g_autofree gchar* title =
        update_notification_resolve_title(args, "下载失败");
    g_autofree gchar* body = update_notification_string_arg(args, "body");
    send_update_notification(self, title, body, FALSE, TRUE);
    update_notification_respond_success(method_call);
    return;
  }
  if (g_strcmp0(method, "dismiss") == 0) {
    g_application_withdraw_notification(G_APPLICATION(self),
                                        kUpdateNotificationId);
    update_notification_respond_success(method_call);
    return;
  }

  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond_not_implemented(method_call, &error)) {
    g_warning("Failed to respond to update notification call: %s",
              error != nullptr ? error->message : "unknown error");
  }
}

// 注册更新通知通道与通知「取消下载」动作（重复 activate 时不重复注册动作）。
static void update_notification_register(MyApplication* self, FlView* view) {
  GApplication* application = G_APPLICATION(self);
  if (g_action_map_lookup_action(G_ACTION_MAP(application),
                                 kUpdateCancelAction) == nullptr) {
    GSimpleAction* action =
        g_simple_action_new(kUpdateCancelAction, nullptr);
    g_signal_connect(action, "activate",
                     G_CALLBACK(update_notification_cancel_action_cb), self);
    g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(action));
    g_clear_object(&self->update_cancel_action);
    self->update_cancel_action = action;
  }
  g_clear_object(&self->update_notification_channel);
  FlEngine* engine = fl_view_get_engine(view);
  FlBinaryMessenger* messenger = fl_engine_get_binary_messenger(engine);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->update_notification_channel = fl_method_channel_new(
      messenger, kUpdateNotificationChannel, FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->update_notification_channel, update_notification_method_call_cb,
      self, nullptr);
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  gtk_window_set_default_size(window, 1280, 720);

  // If you want to use a header bar, uncomment the following lines.
  // Header bars are commonly used in GNOME based desktop environments and
  // allow additional widgets to be added to the title bar.
  // See https://docs.gtk.org/gtk3/class.HeaderBar.html
  // GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  // gtk_widget_show(GTK_WIDGET(header_bar));
  // gtk_header_bar_set_show_close_button(header_bar, TRUE);
  // gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  gtk_window_set_title(window, "映想");

  // 窗口图标：按 .desktop 的 Icon 名从 hicolor 主题解析。GTK 3.24 起窗口图标
  // 加载 API 已不推荐在 Wayland 上使用，桌面集成一律走 .desktop + hicolor 安装。
  gtk_window_set_icon_name(window, APPLICATION_ID);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  update_notification_register(self, view);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_object(&self->update_notification_channel);
  g_clear_object(&self->update_cancel_action);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);
  g_set_application_name("映想");

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}

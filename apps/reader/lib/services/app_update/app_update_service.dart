/// 应用内更新的统一公共入口：数据模型、服务接口、可注入传输抽象与生产实现。
///
/// 外部只应从本文件导入；`createAppUpdateService()` 按平台返回生产实例
/// （Android / Windows），其它平台返回 `null`。构造不联网。
library;

import 'dart:io';

import 'app_update_impl.dart';
import 'app_update_models.dart';

export 'app_update_catalog.dart';
export 'app_update_impl.dart'
    show AndroidAppUpdateService, WindowsAppUpdateService;
export 'app_update_models.dart';
export 'app_update_transport.dart';

/// 创建当前平台的更新服务；不支持的平台返回 `null`。构造不联网。
AppUpdateService? createAppUpdateService() {
  if (Platform.isAndroid) {
    return AndroidAppUpdateService();
  }
  if (Platform.isWindows) {
    return WindowsAppUpdateService();
  }
  return null;
}

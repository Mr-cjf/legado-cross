
import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import { AbilityConstant, Want } from '@kit.AbilityKit';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import { AppUpdateNotificationPlugin } from '../appupdate/AppUpdateNotificationPlugin';

export default class EntryAbility extends FlutterAbility {
  private appUpdateNotificationPlugin: AppUpdateNotificationPlugin | null = null;
  private pendingCancelRequest: boolean = false;

  configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    GeneratedPluginRegistrant.registerWith(flutterEngine)
    // 应用更新通知通道（Dart 侧 legado/app_update_notification）。
    const plugin = new AppUpdateNotificationPlugin(this.context);
    this.appUpdateNotificationPlugin = plugin;
    flutterEngine.getPlugins().add(plugin);
    if (this.pendingCancelRequest) {
      this.pendingCancelRequest = false;
      plugin.notifyCancelRequested();
    }
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // 通知上的「取消下载」动作通过 Want 唤起本 Ability；配置引擎前先记录。
    this.pendingCancelRequest = AppUpdateNotificationPlugin.isCancelWant(want);
    super.onCreate(want, launchParam);
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onNewWant(want, launchParam);
    if (!AppUpdateNotificationPlugin.isCancelWant(want)) {
      return;
    }
    const plugin = this.appUpdateNotificationPlugin;
    if (plugin === null) {
      this.pendingCancelRequest = true;
      return;
    }
    plugin.notifyCancelRequested();
  }
}

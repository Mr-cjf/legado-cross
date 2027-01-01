/// 应用更新通知通道（ArkTS 实现）。
///
/// 协议见 Dart 侧 apps/reader/lib/services/app_update/app_update_notifier.dart：
/// - Dart → 原生：showProgress / showComplete / showFailed / dismiss；
/// - 原生 → Dart：cancelRequested（用户点击通知上的「取消下载」）。
///
/// 所有通知共用固定 id，进度原位刷新，避免逐条堆积。通知是尽力而为的体验增强：
/// 未授权、系统通知服务异常或模板不可用时只记录日志，仍向 Dart 返回成功，
/// 不阻断应用内下载流程。
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { common, Want, wantAgent, WantAgent } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const CHANNEL_NAME: string = 'legado/app_update_notification';
const NOTIFICATION_ID: number = 1001;
const CONTENT_REQUEST_CODE: number = 1001;
const CANCEL_REQUEST_CODE: number = 1002;
const CANCEL_ACTION_PARAMETER: string = 'legado.app_update.cancel';
const LOG_DOMAIN: number = 0x0000;
const LOG_TAG: string = 'AppUpdateNotification';

export class AppUpdateNotificationPlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private context: common.UIAbilityContext;
  private enableRequested: boolean = false;
  private disposed: boolean = false;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  getUniqueClassName(): string {
    return 'AppUpdateNotificationPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.disposed = true;
    const channel = this.channel;
    this.channel = null;
    if (channel !== null) {
      channel.setMethodCallHandler(null);
    }
    // 引擎销毁后不再保留更新通知。
    notificationManager.cancel(NOTIFICATION_ID).catch((err: BusinessError) => {
      this.logFailure('cancel on detach', err);
    });
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (this.disposed) {
      // 引擎已销毁：通知属尽力而为能力，不让 Dart 侧因生命周期竞态收到异常。
      result.success(null);
      return;
    }
    switch (call.method) {
      case 'showProgress':
        this.handleShowProgress(this.normalizeArguments(call), result);
        return;
      case 'showComplete':
        this.handleResult(
          this.normalizeArguments(call),
          '下载完成',
          '点击打开应用确认安装',
          'showComplete',
          result,
        );
        return;
      case 'showFailed':
        this.handleResult(
          this.normalizeArguments(call),
          '下载失败',
          '点击打开应用重试',
          'showFailed',
          result,
        );
        return;
      case 'dismiss':
        this.handleDismiss(result);
        return;
      default:
        result.notImplemented();
        return;
    }
  }

  /// 通知「取消下载」动作点击后由 EntryAbility 调用：先撤回通知，再通知 Dart 取消下载。
  notifyCancelRequested(): void {
    if (this.disposed) {
      return;
    }
    notificationManager.cancel(NOTIFICATION_ID).catch((err: BusinessError) => {
      this.logFailure('cancel after action tap', err);
    });
    const channel = this.channel;
    if (channel === null) {
      return;
    }
    try {
      channel.invokeMethod('cancelRequested', null);
    } catch (err) {
      this.logFailure('invokeMethod(cancelRequested)', err as BusinessError);
    }
  }

  /// 判断唤起本 Ability 的 Want 是否来自通知上的「取消下载」动作。
  static isCancelWant(want: Want): boolean {
    const parameters = want.parameters;
    if (parameters === undefined) {
      return false;
    }
    const flag = parameters[CANCEL_ACTION_PARAMETER];
    return typeof flag === 'string' && flag === 'true';
  }

  private async handleShowProgress(
    args: Map<string, Object | null>,
    result: MethodResult,
  ): Promise<void> {
    try {
      await this.ensureNotificationPermission();
      const title = this.stringArg(args, 'title', '正在下载更新');
      const indeterminate = this.booleanArg(args, 'indeterminate', false);
      const percent = this.progressPercent(args, indeterminate);
      const cancellable = this.booleanArg(args, 'cancellable', true);
      let body = this.stringArg(args, 'body', '');
      if (body.length === 0) {
        body = percent === null ? '正在处理…' : `${percent}%`;
      }
      const request = await this.buildNotificationRequest(title, body, percent, true, cancellable);
      await this.publishRequest(request);
    } catch (err) {
      this.logFailure('showProgress', err as BusinessError);
    } finally {
      result.success(null);
    }
  }

  private async handleResult(
    args: Map<string, Object | null>,
    defaultTitle: string,
    defaultBody: string,
    step: string,
    result: MethodResult,
  ): Promise<void> {
    try {
      const title = this.stringArg(args, 'title', defaultTitle);
      const body = this.stringArg(args, 'body', defaultBody);
      // 完成 / 失败通知复用同一 id 替换进度通知，可被用户手动清除。
      const request = await this.buildNotificationRequest(title, body, null, false, false);
      await this.publishRequest(request);
    } catch (err) {
      this.logFailure(step, err as BusinessError);
    } finally {
      result.success(null);
    }
  }

  private async handleDismiss(result: MethodResult): Promise<void> {
    try {
      await notificationManager.cancel(NOTIFICATION_ID);
    } catch (err) {
      // 通知不存在或未授权：没有可撤回的通知，同样视为成功。
      this.logFailure('dismiss', err as BusinessError);
    } finally {
      result.success(null);
    }
  }

  /// 首次发布更新通知前请求用户开启通知权限（系统弹窗）；拒绝后静默降级。
  private async ensureNotificationPermission(): Promise<void> {
    if (this.enableRequested) {
      return;
    }
    this.enableRequested = true;
    let enabled = false;
    try {
      enabled = await notificationManager.isNotificationEnabled();
    } catch (err) {
      this.logFailure('isNotificationEnabled', err as BusinessError);
    }
    if (enabled) {
      return;
    }
    try {
      await notificationManager.requestEnableNotification(this.context);
    } catch (err) {
      // 用户拒绝或当前不在前台：本次通知可能发不出，不影响应用内下载。
      this.logFailure('requestEnableNotification', err as BusinessError);
    }
  }

  private async buildNotificationRequest(
    title: string,
    body: string,
    percent: number | null,
    ongoing: boolean,
    cancellable: boolean,
  ): Promise<notificationManager.NotificationRequest> {
    const normal: notificationManager.NotificationBasicContent = {
      title: title,
      text: body,
    };
    if (percent !== null) {
      // 普通文本通知无法绘制进度条：用附加文本保留百分比信息。
      normal.additionalText = `${percent}%`;
    }
    const request: notificationManager.NotificationRequest = {
      id: NOTIFICATION_ID,
      slotType: notificationManager.SlotType.SERVICE_INFORMATION,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: normal,
      },
      isOngoing: ongoing,
      isOnlyAlertOnce: ongoing,
      tapDismissed: !ongoing,
    };
    const contentAgent = await this.buildLaunchAgent(CONTENT_REQUEST_CODE, false);
    if (contentAgent !== null) {
      request.wantAgent = contentAgent;
    }
    if (cancellable) {
      const cancelAgent = await this.buildLaunchAgent(CANCEL_REQUEST_CODE, true);
      if (cancelAgent !== null) {
        request.actionButtons = [
          {
            title: '取消下载',
            wantAgent: cancelAgent,
          },
        ];
      }
    }
    if (percent !== null) {
      // 进度条模板：进度条 + 百分比。模板在部分系统版本不可用时由 publishRequest 降级。
      request.template = {
        name: 'downloadTemplate',
        data: {
          'title': title,
          'content': body,
          'progress': percent,
        },
      };
    }
    return request;
  }

  /// 创建唤起本应用 EntryAbility 的 WantAgent；取消动作通过 Want 参数区分。
  private async buildLaunchAgent(requestCode: number, cancelRequest: boolean): Promise<WantAgent | null> {
    try {
      const want: Want = {
        bundleName: this.context.abilityInfo.bundleName,
        moduleName: this.context.abilityInfo.moduleName,
        abilityName: this.context.abilityInfo.name,
      };
      if (cancelRequest) {
        want.parameters = {
          'legado.app_update.cancel': 'true',
        };
      }
      const info: wantAgent.WantAgentInfo = {
        wants: [want],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: requestCode,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      };
      return await wantAgent.getWantAgent(info);
    } catch (err) {
      this.logFailure('getWantAgent', err as BusinessError);
      return null;
    }
  }

  private async publishRequest(request: notificationManager.NotificationRequest): Promise<void> {
    try {
      await notificationManager.publish(request);
    } catch (err) {
      const error = err as BusinessError;
      if (request.template === undefined) {
        this.logFailure('publish', error);
        return;
      }
      // 进度模板不可用：降级为普通文本通知（additionalText 仍展示百分比）。
      this.logFailure('publish(progressTemplate)', error);
      request.template = undefined;
      try {
        await notificationManager.publish(request);
      } catch (fallbackError) {
        this.logFailure('publish(fallback)', fallbackError as BusinessError);
      }
    }
  }

  private progressPercent(args: Map<string, Object | null>, indeterminate: boolean): number | null {
    if (indeterminate) {
      return null;
    }
    const raw = this.numberArg(args, 'progress');
    if (raw === null) {
      return null;
    }
    const clamped = Math.min(Math.max(raw, 0), 1);
    return Math.round(clamped * 100);
  }

  /// 兼容 Dart 侧两种传参：命名参数 Map 或按协议顺序排列的 List。
  private normalizeArguments(call: MethodCall): Map<string, Object | null> {
    const normalized = new Map<string, Object | null>();
    const names = this.argumentNames(call.method);
    if (names.length === 0) {
      return normalized;
    }
    const raw: Object | null | undefined = call.arguments;
    if (raw === null || raw === undefined) {
      return normalized;
    }
    if (raw instanceof Map) {
      const source = raw as Map<Object, Object>;
      names.forEach((name: string) => {
        const value: Object | undefined = source.get(name);
        normalized.set(name, value === undefined ? null : value);
      });
      return normalized;
    }
    if (Array.isArray(raw)) {
      const list = raw as Array<Object>;
      names.forEach((name: string, index: number) => {
        const value: Object | undefined = index < list.length ? list[index] : undefined;
        normalized.set(name, value === undefined ? null : value);
      });
    }
    return normalized;
  }

  private argumentNames(method: string): Array<string> {
    switch (method) {
      case 'showProgress':
        return ['title', 'body', 'progress', 'indeterminate', 'cancellable'];
      case 'showComplete':
      case 'showFailed':
        return ['title', 'body'];
      default:
        return [];
    }
  }

  private stringArg(args: Map<string, Object | null>, key: string, fallback: string): string {
    const value = args.get(key);
    if (typeof value === 'string') {
      return value.length > 0 ? value : fallback;
    }
    if (value === null || value === undefined) {
      return fallback;
    }
    return value.toString();
  }

  private booleanArg(args: Map<string, Object | null>, key: string, fallback: boolean): boolean {
    const value = args.get(key);
    if (typeof value === 'boolean') {
      return value;
    }
    if (typeof value === 'number') {
      return value !== 0;
    }
    if (typeof value === 'string') {
      return value.toLowerCase() === 'true' || value === '1';
    }
    return fallback;
  }

  private numberArg(args: Map<string, Object | null>, key: string): number | null {
    const value = args.get(key);
    if (typeof value === 'number') {
      return Number.isFinite(value) ? value : null;
    }
    if (typeof value === 'string') {
      const parsed = Number.parseFloat(value);
      return Number.isFinite(parsed) ? parsed : null;
    }
    return null;
  }

  private logFailure(step: string, error: BusinessError): void {
    hilog.warn(
      LOG_DOMAIN,
      LOG_TAG,
      '%{public}s failed: %{public}d %{public}s',
      step,
      error.code,
      error.message,
    );
  }
}

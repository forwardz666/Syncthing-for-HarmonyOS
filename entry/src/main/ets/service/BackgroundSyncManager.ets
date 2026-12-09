import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { notificationManager } from '@kit.NotificationKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { Logger } from '../common/Logger';
import { BackgroundDiagnostics } from './BackgroundDiagnostics';
import { ServiceLocator, SERVICE_NAMES } from '../common/ServiceLocator';
import { RestApi } from '../network/RestApi';
import { RunConditionMonitor, RunDecision } from './RunConditionMonitor';
import { NotificationManager } from './NotificationManager';
import { PreferencesManager } from '../data/PreferencesManager';
import { Constants } from './Constants';
import { Utils } from '../common/Utils';
import { L10n } from '../common/L10n';
import { WorkSchedulerManager } from './WorkSchedulerManager';

const TAG = 'BackgroundSyncManager';
const BACKGROUND_TASK_SYSCAP = 'SystemCapability.ResourceSchedule.BackgroundTaskManager.ContinuousTask';

/**
 * Wraps HarmonyOS continuous background tasks for Syncthing's long-running sync.
 *
 * The manager intentionally uses only the system-provided bgmode notification.
 * It also keeps a lightweight heartbeat and system-task reconciliation log so
 * background task cancellation can be diagnosed from hilog.
 */
export class BackgroundSyncManager {
  /**
   * Background modes requested from the system, chosen by device type.
   *
   * - PC / 2-in-1: `taskKeeping`. No ACL permission is needed for TASK_KEEPING on
   *   these device classes, and it does not require Live View progress updates.
   * - Phone (and everything else): `dataTransfer`. SDK requires the ACL
   *   permission `ohos.permission.KEEP_BACKGROUND_RUNNING_SYSTEM` before a
   *   NON-PC/2-in-1 device may request TASK_KEEPING, so a phone is rejected with
   *   `9800005 Continuous Task verification failed` if it asks for that type.
   *   `dataTransfer` is allowed on phones; it must publish Live View progress
   *   (see `publishProgressNotification`) or the system cancels it after 10 min.
   */
  private readonly bgModes: string[] = BackgroundSyncManager.resolveBgModes();
  private readonly supportsTaskKeeping: boolean = BackgroundSyncManager.deviceSupportsTaskKeeping();
  private continuousTaskId: number = -1;
  private continuousNotificationId: number = -1;
  private enabled: boolean = false;
  private desired: boolean = false;
  private lastError: string = '';
  private context: common.UIAbilityContext | null = null;
  private heartbeatTimer: number = -1;
  private progressTimer: number = -1;
  private progressInProgress: boolean = false;
  private callbacksRegistered: boolean = false;
  private reenableInProgress: boolean = false;
  private suspendedBySystem: boolean = false;
  private lastSuspendReason: number = -1;
  private lastSuspendMessage: string = '';
  private readonly heartbeatIntervalMs: number = 30000;
  private readonly progressIntervalMs: number = 10000;

  /**
   * Stores the UIAbility context required by BackgroundTasksKit and callbacks.
   */
  initialize(context: common.UIAbilityContext): void {
    this.context = context;
    this.registerContinuousTaskCallbacks();
  }

  /** Device class, shown in diagnostics. */
  static deviceType(): string {
    return deviceInfo.deviceType;
  }

  /** True when this device class may request TASK_KEEPING without an ACL permission. */
  static isTaskKeepingDevice(): boolean {
    return BackgroundSyncManager.deviceSupportsTaskKeeping();
  }

  /**
   * The background modes this device will request. Exposed for diagnostics so
   * the on-screen report can show why a task was or was not startable.
   */
  static getBgModes(): string[] {
    return BackgroundSyncManager.resolveBgModes();
  }

  /**
   * TASK_KEEPING is exempt from the ACL requirement only on PC / 2-in-1 devices.
   */
  private static deviceSupportsTaskKeeping(): boolean {
    const type = deviceInfo.deviceType;
    return type === deviceInfo.DeviceTypes.TYPE_2IN1 || type === deviceInfo.DeviceTypes.TYPE_TABLET;
  }

  private static resolveBgModes(): string[] {
    if (BackgroundSyncManager.deviceSupportsTaskKeeping()) {
      Logger.i(TAG, `deviceType=${deviceInfo.deviceType}: using taskKeeping`);
      return ['taskKeeping'];
    }
    Logger.i(TAG, `deviceType=${deviceInfo.deviceType}: using dataTransfer (phone needs ACL for taskKeeping)`);
    return ['dataTransfer'];
  }

  /**
   * Requests a continuous task and records the returned task/notification IDs.
   */
  async enable(notifyStart: boolean = true): Promise<boolean> {
    this.desired = true;
    if (!this.isContinuousTaskSupported()) {
      this.enabled = false;
      this.lastError = 'Continuous background task capability is not available on this device profile';
      Logger.w(TAG, this.lastError);
      BackgroundDiagnostics.record('background.enable.unsupported', this.lastError);
      return false;
    }
    if (this.enabled) {
      this.startHeartbeat();
      this.startProgressUpdater();
      // `enabled` is process-local and survives only as long as this object. The
      // system task may still be gone (e.g. after the process was recreated by
      // the system, or the task was cancelled out-of-band). Re-check the real
      // task state before trusting the cached flag, otherwise a stale
      // `enabled=true` would skip the re-enable and the setting would look off.
      const snapshot = await this.logSystemTaskSnapshot('enable-already-enabled');
      if (!this.hasOwnTaskInSnapshot(snapshot)) {
        if (this.reenableInProgress) {
          BackgroundDiagnostics.record('background.enable.staleSkip', 'reenable already in progress');
          return false;
        }
        Logger.w(TAG, 'Cached enabled=true but no system task found; re-enabling');
        this.enabled = false;
        return await this.enable(notifyStart);
      }
      WorkSchedulerManager.register();
      // Deliberately do not publish a progress notification here: on this device a
      // third-party Live View publish is converted to a ringing service-information
      // notification. The system-created long-task notification is already shown.
      return true;
    }

    try {
      const uiContext = this.requireContext();
      BackgroundDiagnostics.record('background.enable.request', `modes=${this.bgModes.join(',')}`);
      await this.ensureNotificationEnabled(uiContext);
      const agent = await this.createWantAgent();
      if (!canIUse('SystemCapability.ResourceSchedule.BackgroundTaskManager.ContinuousTask')) {
        throw new Error('Continuous background task capability is not available');
      }
      const result = await backgroundTaskManager.startBackgroundRunning(uiContext, this.bgModes, agent);
      this.enabled = true;
      this.lastError = '';
      this.continuousNotificationId = result.notificationId;
      this.continuousTaskId = result.continuousTaskId === undefined ? -1 : result.continuousTaskId;

      Logger.i(TAG, `Background sync enabled notificationId=${this.continuousNotificationId}, continuousTaskId=${this.continuousTaskId}`);
      BackgroundDiagnostics.record('background.enable.success', `notificationId=${this.continuousNotificationId}, continuousTaskId=${this.continuousTaskId}`);
      await this.logSystemTaskSnapshot('enable-success');
      this.startHeartbeat();
      this.startProgressUpdater();
      WorkSchedulerManager.register();
      // Deliberately do not publish a progress notification here: on this device a
      // third-party Live View publish is converted to a ringing service-information
      // notification. The system-created long-task notification is already shown.
      if (notifyStart) {
        await this.notifySyncStarted();
      }
      return true;
    } catch (err) {
      this.enabled = false;
      this.lastError = JSON.stringify(err);
      Logger.e(TAG, `Failed to enable background sync: ${this.lastError}`);
      BackgroundDiagnostics.record('background.enable.failed', this.lastError);
      return false;
    }
  }

  async disable(): Promise<boolean> {
    try {
      this.desired = false;
      this.stopHeartbeat();
      this.stopProgressUpdater();
      WorkSchedulerManager.unregister();
      await NotificationManager.getInstance().dismissPersistentNotification();
      if (!this.isContinuousTaskSupported()) {
        this.enabled = false;
        this.continuousTaskId = -1;
        this.continuousNotificationId = -1;
        BackgroundDiagnostics.record('background.disable.unsupported');
        return true;
      }
      const uiContext = this.requireContext();
      BackgroundDiagnostics.record('background.disable.request', `notificationId=${this.continuousNotificationId}, continuousTaskId=${this.continuousTaskId}`);
      if (!canIUse('SystemCapability.ResourceSchedule.BackgroundTaskManager.ContinuousTask')) {
        BackgroundDiagnostics.record('background.disable.unsupported.inline');
      } else if (this.continuousTaskId > 0) {
        await backgroundTaskManager.stopBackgroundRunning(uiContext, this.continuousTaskId);
      } else {
        await backgroundTaskManager.stopBackgroundRunning(uiContext);
      }
      this.enabled = false;
      this.continuousTaskId = -1;
      this.continuousNotificationId = -1;
      this.lastError = '';
      Logger.i(TAG, 'Background sync disabled');
      BackgroundDiagnostics.record('background.disable.success');
      await this.notifySyncStopped();
      return true;
    } catch (err) {
      this.lastError = JSON.stringify(err);
      Logger.e(TAG, `Failed to disable background sync: ${this.lastError}`);
      BackgroundDiagnostics.record('background.disable.failed', this.lastError);
      return false;
    }
  }

  async refreshNotification(): Promise<void> {
    await this.ensureRunning('refreshNotification');
  }

  async ensureRunning(source: string): Promise<boolean> {
    if (!this.desired) {
      BackgroundDiagnostics.record('background.ensure.skip', `source=${source}, desired=false, enabled=${this.enabled}`);
      return false;
    }

    const snapshot = await this.logSystemTaskSnapshot(`ensure-${source}`);
    if (this.enabled && this.continuousTaskId > 0 && snapshot.indexOf(`continuousTaskId=${this.continuousTaskId}`) >= 0) {
      // Heartbeat does not need to call updateBackgroundRunning: the 10s progress
      // updater already refreshes the continuous task via updateBackgroundRunning.
      // This avoids any extra notification churn while the task is still present.
      return true;
    }

    BackgroundDiagnostics.record('background.ensure.restart', `source=${source}, previousTaskId=${this.continuousTaskId}, snapshot=${snapshot}`);
    this.enabled = false;
    return await this.reenable(source);
  }

  isEnabled(): boolean {
    return this.enabled;
  }

  getLastError(): string {
    return this.lastError;
  }

  getContinuousTaskId(): number {
    return this.continuousTaskId;
  }

  getNotificationId(): number {
    return this.continuousNotificationId;
  }

  private requireContext(): common.UIAbilityContext {
    if (this.context === null) {
      throw new Error('UIAbilityContext is not available for background sync');
    }
    return this.context;
  }

  private async ensureNotificationEnabled(context: common.UIAbilityContext): Promise<void> {
    try {
      const enabled = await notificationManager.isNotificationEnabled();
      BackgroundDiagnostics.record('background.notification.permission', `enabled=${enabled}`);
      if (!enabled) {
        await notificationManager.requestEnableNotification(context);
        BackgroundDiagnostics.record('background.notification.permission.requested');
      }
    } catch (err) {
      BackgroundDiagnostics.record('background.notification.permission.failed', JSON.stringify(err));
      throw new Error(JSON.stringify(err));
    }
  }

  private async createWantAgent(): Promise<WantAgent> {
    const info: wantAgent.WantAgentInfo = {
      wants: [
        {
          bundleName: 'com.syncthing.syncthingharmonyosnext',
          abilityName: 'EntryAbility'
        }
      ],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 1001,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    try {
      return await wantAgent.getWantAgent(info);
    } catch (err) {
      BackgroundDiagnostics.record('background.wantAgent.failed', JSON.stringify(err));
      throw new Error(JSON.stringify(err));
    }
  }

  private startHeartbeat(): void {
    if (this.heartbeatTimer >= 0) {
      return;
    }
    this.heartbeatTimer = setInterval(() => {
      this.runHeartbeat().catch((err: Error) => {
        BackgroundDiagnostics.record('background.heartbeat.failed', JSON.stringify(err));
      });
    }, this.heartbeatIntervalMs);
    BackgroundDiagnostics.record('background.heartbeat.started', `intervalMs=${this.heartbeatIntervalMs}`);
  }

  private stopHeartbeat(): void {
    if (this.heartbeatTimer < 0) {
      return;
    }
    clearInterval(this.heartbeatTimer);
    this.heartbeatTimer = -1;
    BackgroundDiagnostics.record('background.heartbeat.stopped');
  }

  private async runHeartbeat(): Promise<void> {
    await this.ensureRunning('heartbeat');
  }

  private startProgressUpdater(): void {
    if (this.progressTimer >= 0) {
      return;
    }
    this.progressTimer = setInterval(() => {
      this.runProgressUpdate().catch((err: Error) => {
        BackgroundDiagnostics.record('background.progress.failed', JSON.stringify(err));
      });
    }, this.progressIntervalMs);
    BackgroundDiagnostics.record('background.progress.started', `intervalMs=${this.progressIntervalMs}`);
  }

  private stopProgressUpdater(): void {
    if (this.progressTimer < 0) {
      return;
    }
    clearInterval(this.progressTimer);
    this.progressTimer = -1;
    BackgroundDiagnostics.record('background.progress.stopped');
  }

  private async runProgressUpdate(): Promise<void> {
    if (!this.enabled || !this.desired || this.progressInProgress) {
      return;
    }
    this.progressInProgress = true;
    try {
      const restApi = ServiceLocator.get<RestApi>(SERVICE_NAMES.REST_API);
      if (restApi === undefined) {
        BackgroundDiagnostics.record('background.progress.skip', 'restApi=undefined');
        return;
      }
      const result = await restApi.getConnections();
      if (!result.success || result.data === undefined) {
        BackgroundDiagnostics.record('background.progress.restFailed', result.error || 'no data');
        return;
      }
      const total = result.data.total;
      const inBytes = total.inBytesTotal === undefined ? 0 : total.inBytesTotal;
      const outBytes = total.outBytesTotal === undefined ? 0 : total.outBytesTotal;
      let connectedCount = 0;
      if (result.data.connections !== undefined) {
        const keys = Object.keys(result.data.connections);
        for (let i = 0; i < keys.length; i++) {
          const conn = result.data.connections[keys[i]];
          if (conn.connected === true && conn.paused !== true) {
            connectedCount++;
          }
        }
      } else if (total.numConnections !== undefined) {
        connectedCount = total.numConnections;
      }

      let paused = this.suspendedBySystem;
      const runMonitor = ServiceLocator.get<RunConditionMonitor>(SERVICE_NAMES.RUN_CONDITION_MONITOR);
      if (runMonitor !== undefined) {
        const last = runMonitor.getLastResult();
        if (last.decision === RunDecision.SHOULD_NOT_RUN || last.decision === RunDecision.FORCE_STOP) {
          paused = true;
        }
      }

      const title = L10n.t('app.string.notification_title');
      let text = '';
      if (paused) {
        text = L10n.fmt('app.string.notification_paused', Utils.formatBytes(inBytes), Utils.formatBytes(outBytes));
      } else if (connectedCount <= 0) {
        text = L10n.fmt('app.string.notification_idle', Utils.formatBytes(inBytes), Utils.formatBytes(outBytes));
      } else {
        text = L10n.fmt('app.string.notification_active', Utils.formatBytes(inBytes), Utils.formatBytes(outBytes), connectedCount);
      }
      const progress = await this.computeSyncProgress();
      // A DATA_TRANSFER task must publish Live View progress or the system cancels
      // it after 10 minutes without an update. On taskKeeping devices we keep the
      // silent system notification instead: publishing a third-party Live View
      // there was observed to turn into a ringing service-information
      // notification, so it is deliberately skipped.
      if (this.bgModes.indexOf('dataTransfer') >= 0) {
        await this.publishProgressNotification(title, text, progress);
      }
      await this.refreshSystemContinuousTask('progress');
      BackgroundDiagnostics.record('background.progress.success', `in=${inBytes},out=${outBytes},connected=${connectedCount},paused=${paused},progress=${progress},modes=${this.bgModes.join('|')}`);
    } finally {
      this.progressInProgress = false;
    }
  }

  private async computeSyncProgress(): Promise<number> {
    try {
      const restApi = ServiceLocator.get<RestApi>(SERVICE_NAMES.REST_API);
      if (restApi === undefined) {
        return 100;
      }
      const folders = await restApi.getFolders();
      if (!folders.success || folders.data === undefined || folders.data.length === 0) {
        return 100;
      }
      let globalBytes = 0;
      let needBytes = 0;
      for (let i = 0; i < folders.data.length; i++) {
        const folder = folders.data[i];
        if (folder.paused === true) {
          continue;
        }
        const status = await restApi.getFolderStatus(folder.id);
        if (status.success && status.data !== undefined) {
          globalBytes += status.data.globalBytes;
          needBytes += status.data.needBytes;
        }
      }
      if (globalBytes <= 0) {
        return 100;
      }
      const completed = globalBytes - needBytes;
      const progress = Math.round(completed / globalBytes * 100);
      return Math.max(0, Math.min(100, progress));
    } catch (err) {
      BackgroundDiagnostics.record('background.progress.computeFailed', JSON.stringify(err));
      return 100;
    }
  }

  private async notifySyncStarted(): Promise<void> {
    if (this.context === null) {
      return;
    }
    await NotificationManager.getInstance().showInfoNotification(
      L10n.t('app.string.notification_start_title'),
      L10n.t('app.string.notification_start_text'),
      this.context
    );
  }

  private async notifySyncStopped(): Promise<void> {
    if (this.context === null) {
      return;
    }
    await NotificationManager.getInstance().showInfoNotification(
      L10n.t('app.string.notification_end_title'),
      L10n.t('app.string.notification_end_text'),
      this.context
    );
  }

  /**
   * Publishes/updates the Live View progress notification required by
   * DATA_TRANSFER continuous tasks.
   *
   * `downloadTemplate` is the only template the system supports for progress
   * (notificationManager.isSupportTemplate). It must target the SAME
   * notificationId the system created for the continuous task, otherwise the
   * update lands on a new service-information notification instead of the
   * long-task one.
   */
  private async publishProgressNotification(title: string, text: string, progressValue: number): Promise<void> {
    if (this.continuousNotificationId < 0) {
      BackgroundDiagnostics.record('background.notification.progress.skip', 'notificationId<0');
      return;
    }
    const manager = NotificationManager.getInstance();
    try {
      const supported = await notificationManager.isSupportTemplate('downloadTemplate');
      if (!supported) {
        BackgroundDiagnostics.record('background.notification.progress.unsupportedTemplate');
        return;
      }
    } catch (err) {
      BackgroundDiagnostics.record('background.notification.progress.templateCheckFailed', JSON.stringify(err));
    }
    await manager.showDataTransferProgressNotification(
      title,
      text,
      this.continuousNotificationId,
      progressValue,
      text
    );
  }

  /**
   * Silent long-task notification used on taskKeeping devices. Deliberately does
   * not publish Live View: on this device class a third-party Live View publish
   * was converted into a ringing service-information notification.
   */
  private async publishPersistentNotification(title: string, text: string): Promise<void> {
    const manager = NotificationManager.getInstance();
    if (this.continuousNotificationId < 0) {
      BackgroundDiagnostics.record('background.notification.publish.skip', 'notificationId<0');
      return;
    }
    if (!manager.isPersistentNotificationShowing()) {
      if (this.context === null) {
        BackgroundDiagnostics.record('background.notification.publish.skip', 'context=null');
        return;
      }
      await manager.showPersistentNotification(title, text, this.context, this.continuousNotificationId);
    } else {
      await manager.updatePersistentNotification(title, text);
    }
  }

  private async refreshSystemContinuousTask(source: string): Promise<void> {
    if (!this.isContinuousTaskSupported()) {
      BackgroundDiagnostics.record('background.update.unsupported', `source=${source}`);
      return;
    }
    try {
      if (!canIUse('SystemCapability.ResourceSchedule.BackgroundTaskManager.ContinuousTask')) {
        BackgroundDiagnostics.record('background.update.unsupported.inline', `source=${source}`);
        return;
      }
      const result = await backgroundTaskManager.updateBackgroundRunning(this.requireContext(), this.bgModes);
      if (result.notificationId > 0) {
        this.continuousNotificationId = result.notificationId;
      }
      if (result.continuousTaskId !== undefined && result.continuousTaskId > 0) {
        this.continuousTaskId = result.continuousTaskId;
      }
      this.enabled = true;
      BackgroundDiagnostics.record('background.update.success', `source=${source}, notificationId=${this.continuousNotificationId}, continuousTaskId=${this.continuousTaskId}`);
    } catch (err) {
      BackgroundDiagnostics.record('background.update.failed', `source=${source}, error=${JSON.stringify(err)}`);
    }
  }

  private async reenable(source: string): Promise<boolean> {
    if (this.reenableInProgress) {
      BackgroundDiagnostics.record('background.reenable.skip', `source=${source}, reason=inProgress`);
      return false;
    }
    this.reenableInProgress = true;
    try {
      BackgroundDiagnostics.record('background.reenable.request', `source=${source}`);
      const result = await this.enable(false);
      BackgroundDiagnostics.record('background.reenable.result', `source=${source}, result=${result}`);
      return result;
    } finally {
      this.reenableInProgress = false;
    }
  }

  private async logSystemTaskSnapshot(source: string): Promise<string> {
    if (!this.isContinuousTaskSupported()) {
      const snapshot = 'unsupported';
      BackgroundDiagnostics.record('background.tasks.snapshot', `source=${source}, tasks=${snapshot}`);
      return snapshot;
    }
    try {
      if (!canIUse('SystemCapability.ResourceSchedule.BackgroundTaskManager.ContinuousTask')) {
        return 'unsupported';
      }
      const tasks = await backgroundTaskManager.getAllContinuousTasks(this.requireContext(), true);
      const parts: string[] = [];
      for (let i = 0; i < tasks.length; i++) {
        const task = tasks[i];
        if (task.abilityName === 'EntryAbility' && this.hasManagedMode(task.backgroundModes)) {
          if (task.notificationId > 0) {
            this.continuousNotificationId = task.notificationId;
          }
          if (task.continuousTaskId > 0) {
            this.continuousTaskId = task.continuousTaskId;
          }
          this.enabled = true;
        }
        parts.push(`ability=${task.abilityName},pid=${task.pid},notificationId=${task.notificationId},continuousTaskId=${task.continuousTaskId},suspend=${task.suspendState},modes=${task.backgroundModes.join('|')}`);
      }
      const snapshot = parts.length > 0 ? parts.join(';') : 'none';
      BackgroundDiagnostics.record('background.tasks.snapshot', `source=${source}, managerEnabled=${this.enabled}, notificationId=${this.continuousNotificationId}, continuousTaskId=${this.continuousTaskId}, tasks=${snapshot}`);
      return snapshot;
    } catch (err) {
      const message = JSON.stringify(err);
      BackgroundDiagnostics.record('background.tasks.snapshot.failed', `source=${source}, error=${message}`);
      return `error=${message}`;
    }
  }

  /**
   * True when the snapshot text contains a task owned by this ability. The
   * snapshot is a `;`-joined list of `ability=...,continuousTaskId=...` parts.
   */
  private hasOwnTaskInSnapshot(snapshot: string): boolean {
    if (snapshot.length === 0 || snapshot === 'none' || snapshot.startsWith('error=')
      || snapshot === 'unsupported') {
      return false;
    }
    return snapshot.indexOf('ability=EntryAbility') >= 0;
  }

  /**
   * Matches the modes this manager actually requests. `bgModes` is `taskKeeping`
   * on the validated device, but older builds used dataTransfer /
   * multiDeviceConnection, so all managed modes are accepted here — otherwise
   * the snapshot would never recognise its own task and `enabled` could not be
   * recovered across a process restart.
   */
  private hasManagedMode(modes: string[]): boolean {
    for (let i = 0; i < modes.length; i++) {
      if (modes[i] === 'taskKeeping' || modes[i] === 'dataTransfer' || modes[i] === 'multiDeviceConnection') {
        return true;
      }
    }
    return false;
  }

  private registerContinuousTaskCallbacks(): void {
    if (this.callbacksRegistered) {
      return;
    }
    if (!this.isContinuousTaskSupported()) {
      BackgroundDiagnostics.record('background.callbacks.unsupported');
      return;
    }
    try {
      if (!canIUse('SystemCapability.ResourceSchedule.BackgroundTaskManager.ContinuousTask')) {
        BackgroundDiagnostics.record('background.callbacks.unsupported.inline');
        return;
      }
      backgroundTaskManager.on('continuousTaskCancel', (info) => {
        const cancelInfo = JSON.parse(JSON.stringify(info)) as Record<string, Object>;
        const detailedRaw = cancelInfo['detailedReason'];
        const detailedReason = typeof detailedRaw === 'number' ? detailedRaw : -1;
        BackgroundDiagnostics.record('background.callback.cancel',
          `id=${info.id}, reason=${info.reason}, detailedReason=${detailedReason >= 0 ? String(detailedReason) : ''}`);
        if (info.id !== this.continuousTaskId && this.continuousTaskId > 0) {
          BackgroundDiagnostics.record('background.callback.cancel.ignore', `id=${info.id}, current=${this.continuousTaskId}`);
          return;
        }
        const userRemoved = this.isUserRemovedCancel(info.reason, detailedReason);
        BackgroundDiagnostics.record('background.callback.cancel.decision', `id=${info.id}, reason=${info.reason}, detailedReason=${detailedReason >= 0 ? String(detailedReason) : ''}, userRemoved=${userRemoved}`);
        if (userRemoved) {
          this.handleUserRemovedNotification().catch((err: Error) => {
            BackgroundDiagnostics.record('background.callback.cancel.userRemovedFailed', JSON.stringify(err));
          });
        } else {
          this.handleSystemCancel().catch((err: Error) => {
            BackgroundDiagnostics.record('background.callback.cancel.systemCancelFailed', JSON.stringify(err));
          });
        }
      });
      backgroundTaskManager.on('continuousTaskSuspend', (info) => {
        this.suspendedBySystem = info.suspendState;
        this.lastSuspendReason = info.suspendReason;
        // suspendMessage is only available from API 26; access dynamically so the
        // API 20 build still compiles while API 26 runtimes can persist it.
        const suspendInfo = JSON.parse(JSON.stringify(info)) as Record<string, Object>;
        const suspendMessage = suspendInfo['suspendMessage'];
        this.lastSuspendMessage = suspendMessage === undefined ? '' : JSON.stringify(suspendMessage);
        BackgroundDiagnostics.record('background.callback.suspend', `continuousTaskId=${info.continuousTaskId}, suspendState=${info.suspendState}, reason=${this.lastSuspendReason}, message=${this.lastSuspendMessage}`);
        PreferencesManager.getInstance().putString(Constants.PREF_BACKGROUND_SUSPEND_REASON, String(this.lastSuspendReason)).catch((err: Error) => {
          BackgroundDiagnostics.record('background.suspend.persistFailed', JSON.stringify(err));
        });
        if (this.lastSuspendMessage.length > 0) {
          PreferencesManager.getInstance().putString(Constants.PREF_BACKGROUND_SUSPEND_MESSAGE, this.lastSuspendMessage).catch((err: Error) => {
            BackgroundDiagnostics.record('background.suspend.persistMessageFailed', JSON.stringify(err));
          });
        }
      });
      backgroundTaskManager.on('continuousTaskActive', (info) => {
        this.suspendedBySystem = false;
        BackgroundDiagnostics.record('background.callback.active', `id=${info.id}`);
      });
      this.callbacksRegistered = true;
      BackgroundDiagnostics.record('background.callbacks.registered');
    } catch (err) {
      BackgroundDiagnostics.record('background.callbacks.failed', JSON.stringify(err));
    }
  }

  /**
   * Decides whether a continuous-task cancel was caused by the user removing
   * the persistent notification.
   *
   * On API 26 the detailed reason is authoritative: only 3
   * (USER_CANCEL_REMOVE_NOTIFICATION) is a user removal; all other detailed
   * reasons (4/6/7/8/9/10/11/12/13/14) are system cancels and must auto-heal.
   *
   * When the detailed reason is NOT reported (`detailedReason < 0`), do not
   * guess: treat the cancel as a system cancel and let the heartbeat re-enable
   * the task. Treating it as a user removal would clear the user's background
   * sync preference on every system cancel, which is exactly the
   * "the switch turns itself off" symptom.
   */
  private isUserRemovedCancel(reason: number, detailedReason: number): boolean {
    if (detailedReason >= 0) {
      return detailedReason === 3;
    }
    return false;
  }

  private async handleSystemCancel(): Promise<void> {
    this.enabled = false;
    this.continuousTaskId = -1;
    this.continuousNotificationId = -1;
    await NotificationManager.getInstance().dismissPersistentNotification();
    if (this.desired) {
      this.startHeartbeat();
      this.startProgressUpdater();
      await this.reenable('continuousTaskCancel');
    } else {
      this.stopHeartbeat();
      this.stopProgressUpdater();
    }
  }

  private async handleUserRemovedNotification(): Promise<void> {
    BackgroundDiagnostics.record('background.callback.cancel.userRemoved', `id=${this.continuousTaskId}, desired=${this.desired}`);
    this.enabled = false;
    this.desired = false;
    this.continuousTaskId = -1;
    this.continuousNotificationId = -1;
    this.stopHeartbeat();
    this.stopProgressUpdater();
    WorkSchedulerManager.unregister();
    await NotificationManager.getInstance().dismissPersistentNotification();
    try {
      await PreferencesManager.getInstance().putBoolean(Constants.PREF_START_SERVICE_ON_BOOT, false);
    } catch (err) {
      BackgroundDiagnostics.record('background.callback.cancel.persistFailed', JSON.stringify(err));
    }
    if (this.context !== null) {
      await NotificationManager.getInstance().showInfoNotification(
        L10n.t('app.string.notification_deleted_title'),
        L10n.t('app.string.notification_deleted_text'),
        this.context
      );
    }
  }

  private isContinuousTaskSupported(): boolean {
    return canIUse(BACKGROUND_TASK_SYSCAP);
  }
}

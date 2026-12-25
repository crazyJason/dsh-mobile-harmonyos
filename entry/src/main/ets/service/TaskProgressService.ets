/**
 * Live task-progress notifications (Android 0.8.10-0.8.14 parity).
 *
 * Reads the bounded Host snapshot (`GET /mobile-access/tasks`) every 15 seconds while a paired
 * session is active, reusing one short native Session instead of renewing on every poll, and
 * publishes only when the rendered content identity changes so unchanged progress never wakes
 * the lock screen (upstream issue #558). No prompt or tool output ever enters a notification.
 */
import { common, wantAgent, Want } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { preferences } from '@kit.ArkData';
import { formBindingData, formProvider } from '@kit.FormKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Log } from '../common/Log';
import { AppService } from './AppService';
import { DeviceRecord, caPemToDer } from '../model/DeviceRecord';
import { SETTINGS_PREF_NAME, SNAPSHOT_KEY, TaskFormData, TaskFormStore } from '../model/TaskFormStore';
import { AuthFailure, AuthFailureKind } from '../protocol/AuthFailure';
import { GatewayClient, NativeSession } from '../protocol/GatewayHttp';
import { asAuthFailure } from '../protocol/GatewayHttp';
import { EventStreamHandle, TlsRequestOptions, tlsEventStream } from '../protocol/TlsHttp';
import { derToPem } from '../protocol/CertPin';
import { clearTaskLiveView, updateTaskLiveView } from './LiveViewBridge';
import { TaskCounts, TaskSnapshot, TaskState, notificationFingerprint, parseTaskSnapshot } from '../protocol/TaskProgress';
import { sessionNotificationRoute } from '../protocol/SessionRoute';

const KEY_ENABLED: string = 'task_progress_enabled';
const POLL_INTERVAL_MS: number = 15 * 1000;
const SESSION_MARGIN_MS: number = 60 * 1000;
const NOTIFICATION_ID: number = 0x0D5B01;

export class TaskProgressService {
  private static instance: TaskProgressService | undefined = undefined;
  private prefs: preferences.Preferences | undefined = undefined;
  private enabled: boolean = false;
  private active: DeviceRecord | undefined = undefined;
  private session: NativeSession | undefined = undefined;
  private stream: EventStreamHandle | undefined = undefined;
  private timer: number = -1;
  private inFlight: boolean = false;
  private generation: number = 0;
  private lastFingerprint: string = '';
  private lastSnapshot: TaskSnapshot | undefined = undefined;

  static get(): TaskProgressService {
    if (TaskProgressService.instance === undefined) {
      TaskProgressService.instance = new TaskProgressService();
    }
    return TaskProgressService.instance;
  }

  async init(context: common.Context): Promise<void> {
    this.prefs = preferences.getPreferencesSync(context, { name: SETTINGS_PREF_NAME });
    this.enabled = this.prefs.getSync(KEY_ENABLED, false) as boolean;
  }

  isEnabled(): boolean {
    return this.enabled;
  }
  snapshot(): TaskSnapshot | undefined {
    return this.lastSnapshot;
  }

  /** Enables the toggle, asking for notification permission once on the way in. */
  async setEnabled(value: boolean, context: common.UIAbilityContext | undefined): Promise<boolean> {
    if (value) {
      try {
        const allowed: boolean = await notificationManager.isNotificationEnabled();
        if (!allowed && context !== undefined) {
          await notificationManager.requestEnableNotification(context);
        }
      } catch (error) {
        Log.warn('notification permission request was declined');
        return false;
      }
    }
    this.enabled = value;
    if (this.prefs !== undefined) {
      this.prefs.putSync(KEY_ENABLED, value);
      this.prefs.flush();
    }
    if (!value) {
      this.clearNotification();
      this.clearSession();
    } else if (this.active !== undefined) {
      this.refreshNow();
    }
    return true;
  }

  /** Starts polling for the computer currently shown in the browser. */
  start(record: DeviceRecord): void {
    const same: boolean = this.active !== undefined &&
      this.active.key === record.key && this.active.instanceId === record.instanceId &&
      this.active.deviceToken === record.deviceToken && this.active.origin().equals(record.origin());
    if (same && this.timer >= 0) {
      return;
    }
    this.stop();
    this.active = record.copy();
    this.lastFingerprint = '';
    if (!this.enabled) {
      return;
    }
    this.generation++;
    this.timer = setInterval(() => {
      this.refreshNow();
    }, POLL_INTERVAL_MS);
    this.openStream(record);
    this.refreshNow();
  }

  stop(): void {
    this.generation++;
    const stream: EventStreamHandle | undefined = this.stream;
    this.stream = undefined;
    if (stream !== undefined) {
      stream.cancel().catch(() => {
        Log.warn('could not close task progress stream');
      });
    }
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
    this.active = undefined;
    this.clearSession();
    this.clearNotification();
    this.lastSnapshot = undefined;
    this.lastFingerprint = '';
  }

  /** Drops the cached short session so the next poll renews once. */
  clearSession(): void {
    this.session = undefined;
  }

  refreshNow(): void {
    if (!this.enabled || this.active === undefined || this.inFlight) {
      return;
    }
    const generation: number = this.generation;
    const record: DeviceRecord = this.active.copy();
    this.inFlight = true;
    this.tick(record, generation).then(() => {
      if (generation === this.generation) {
        this.inFlight = false;
      }
    }).catch(() => {
      if (generation === this.generation) {
        this.inFlight = false;
      }
    });
  }

  private async tick(record: DeviceRecord, generation: number): Promise<void> {
    const origin = record.origin();
    const caDer: Uint8Array | undefined = caPemToDer(record.caPem);
    let session: NativeSession | undefined = this.session;
    if (session === undefined || session.sessionExpiresAt - Date.now() < SESSION_MARGIN_MS) {
      session = caDer === undefined
        ? await GatewayClient.renewWithSystemTrust(origin, record.deviceToken, record.instanceId)
        : await GatewayClient.renew(origin, record.deviceToken, caDer, record.instanceId);
      this.session = session;
    }
    return await this.readSnapshot(record, session, caDer, generation);
  }

  private async currentSession(record: DeviceRecord,
    caDer: Uint8Array | undefined): Promise<NativeSession> {
    if (this.session !== undefined && this.session.sessionExpiresAt - Date.now() >= SESSION_MARGIN_MS) {
      return this.session;
    }
    const origin = record.origin();
    const session: NativeSession = caDer === undefined
      ? await GatewayClient.renewWithSystemTrust(origin, record.deviceToken, record.instanceId)
      : await GatewayClient.renew(origin, record.deviceToken, caDer, record.instanceId);
    this.session = session;
    return session;
  }

  private async readSnapshot(record: DeviceRecord, session: NativeSession,
    caDer: Uint8Array | undefined, generation: number): Promise<void> {
    const origin = record.origin();
    let raw: string | undefined;
    try {
      raw = await GatewayClient.fetchTaskSnapshot(origin, session.sessionToken, caDer);
    } catch (error) {
      const failure: AuthFailure = error instanceof AuthFailure
        ? error : new AuthFailure(AuthFailureKind.NETWORK, 'task snapshot failed');
      if (failure.kind === AuthFailureKind.PAIRING_EXPIRED ||
          failure.kind === AuthFailureKind.DEVICE_REVOKED ||
          failure.kind === AuthFailureKind.DEVICE_EXPIRED) {
        this.clearSession();
        this.clearNotification();
      }
      throw failure;
    }
    if (generation !== this.generation || raw === undefined) {
      return;
    }
    const snapshot: TaskSnapshot | undefined = parseTaskSnapshot(raw);
    if (snapshot === undefined) {
      Log.warn('task snapshot was invalid');
      return;
    }
    this.lastSnapshot = snapshot;
    await this.publish(snapshot, record.key);
  }

  /** Live task-progress SSE; polling remains the safety net when the stream drops. */
  private async openStream(record: DeviceRecord): Promise<void> {
    const generation: number = this.generation;
    const origin = record.origin();
    const caDer: Uint8Array | undefined = caPemToDer(record.caPem);
    let session: NativeSession;
    try {
      session = await this.currentSession(record, caDer);
    } catch (error) {
      Log.warn('task stream could not obtain a session');
      return;
    }
    if (generation !== this.generation || this.active === undefined) {
      return;
    }
    const headers: Map<string, string> = new Map<string, string>();
    headers.set('origin', origin.serialized());
    headers.set('sec-fetch-site', 'same-origin');
    headers.set('cookie', `dsh_ma_session=${session.sessionToken}; __Host-dsh_ma_session=${session.sessionToken}`);
    const options: TlsRequestOptions = caDer === undefined
      ? TlsRequestOptions.system(45_000)
      : TlsRequestOptions.pinned(45_000, derToPem(caDer));
    try {
      const handle: EventStreamHandle = await tlsEventStream(origin, '/mobile-access/background-events',
        options, headers,
        (event) => {
          if (generation !== this.generation) {
            return;
          }
          if (event.event === 'task-progress' || event.event === 'task-progress-snapshot') {
            const snapshot: TaskSnapshot | undefined = parseTaskSnapshot(event.data);
            if (snapshot !== undefined) {
              this.lastSnapshot = snapshot;
              this.publish(snapshot, record.key).catch(() => {
                Log.warn('task progress event could not be rendered');
              });
            }
          } else if (event.event === 'device-revoked') {
            this.clearSession();
            this.clearNotification();
          }
        },
        () => {
          if (generation !== this.generation || this.active === undefined) {
            return;
          }
          setTimeout(() => {
            if (generation === this.generation) {
              this.openStream(record);
            }
          }, 3000);
        });
      if (generation !== this.generation) {
        handle.cancel().catch(() => {
          Log.warn('obsolete task stream close failed');
        });
        return;
      }
      this.stream = handle;
      Log.info('task progress stream connected');
    } catch (error) {
      const failure: AuthFailure = asAuthFailure(error);
      if (failure.kind === AuthFailureKind.PAIRING_EXPIRED) {
        this.clearSession();
      }
      Log.warn('task progress stream unavailable; keeping 15s polling');
    }
  }

  private async publish(snapshot: TaskSnapshot, deviceKey: string): Promise<void> {
    const fingerprint: string = notificationFingerprint(snapshot, deviceKey);
    if (fingerprint === this.lastFingerprint) {
      return;
    }
    this.lastFingerprint = fingerprint;
    const counts = snapshot.counts();
    if (counts.total === 0 || (!counts.active() && counts.completed === 0)) {
      this.clearNotification();
      return;
    }
    const roots = snapshot.roots();
    let detail: string = counts.active() ? AppService.tr('task_running') : AppService.tr('task_recent');
    for (const task of roots) {
      if (task.state === TaskState.RUNNING || task.state === TaskState.WAITING ||
          task.state === TaskState.FAILED || task.state === TaskState.COMPLETED) {
        detail = task.title;
        break;
      }
    }
    this.updateForms(counts, detail);
    const request: notificationManager.NotificationRequest = {
      id: NOTIFICATION_ID,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: AppService.trFormat('task_summary', String(counts.running), String(counts.waiting),
            String(counts.failed)),
          text: detail,
          additionalText: AppService.trFormat('task_completed_label', String(counts.completed))
        }
      },
      wantAgent: await this.buildWantAgent(this.notificationRoute(snapshot, deviceKey), deviceKey)
    };
    try {
      notificationManager.publish(request).catch((error: BusinessError) => {
        Log.warn(`task notification publish failed: ${error.code} ${error.message}`);
      });
      updateTaskLiveView(counts, detail).catch(() => {
        Log.warn('live view update failed');
      });
    } catch (error) {
      const err: BusinessError = error as BusinessError;
      Log.warn(`task notification publish threw synchronously: ${err.code} ${err.message}`);
    }
  }

  private notificationRoute(snapshot: TaskSnapshot, deviceKey: string): string | undefined {
    for (const task of snapshot.roots()) {
      if (task.state === TaskState.RUNNING || task.state === TaskState.WAITING ||
          task.state === TaskState.FAILED) {
        return sessionNotificationRoute(task.sessionId);
      }
    }
    return undefined;
  }

  private async buildWantAgent(route: string | undefined,
    deviceKey: string): Promise<object | undefined> {
    try {
      const want: Want = {
        bundleName: 'io.github.crazyjason.dshmobile.hmos',
        abilityName: 'EntryAbility'
      };
      if (route !== undefined) {
        const params: Record<string, Object> = {};
        params['dsh_navigate'] = route;
        params['dsh_device_key'] = deviceKey;
        want.parameters = params;
      }
      const wants: Array<Want> = [want];
      const info: wantAgent.WantAgentInfo = {
        wants: wants,
        requestCode: NOTIFICATION_ID,
        actionType: wantAgent.OperationType.START_ABILITIES,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      return await wantAgent.getWantAgent(info);
    } catch (error) {
      Log.warn('could not create notification tap agent');
      return undefined;
    }
  }

  private clearNotification(): void {
    clearTaskLiveView();
    this.updateForms(undefined, '');
    notificationManager.cancel(NOTIFICATION_ID).catch(() => {
      Log.warn('could not cancel task notification');
    });
  }

  /** Pushes a bounded summary to every placed home-screen card; the card itself is passive. */
  private updateForms(counts: TaskCounts | undefined, detail: string): void {
    const prefs: preferences.Preferences | undefined = this.prefs;
    if (prefs === undefined) {
      return;
    }
    const summary: TaskFormData = counts === undefined
      ? new TaskFormData(AppService.tr('task_title'), AppService.tr('form_empty_counts'), AppService.tr('form_empty_detail'))
      : new TaskFormData(AppService.tr('task_title'),
        AppService.trFormat('task_summary', String(counts.running), String(counts.waiting),
          String(counts.failed)), detail);
    prefs.putSync(SNAPSHOT_KEY, JSON.stringify(summary));
    prefs.flush();
    for (const formId of TaskFormStore.readFormIds(prefs)) {
      formProvider.updateForm(formId, formBindingData.createFormBindingData(summary)).catch(() => {
        Log.warn('could not update a task form');
      });
    }
  }
}

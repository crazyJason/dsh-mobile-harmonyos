/**
 * Minimal native bridge for the DSH Mobile page (Android 0.8.3 `files.share` / 0.8.8 `files.save`).
 *
 * The page posts JSON messages to `window.__dshNativeHost.postMessage` and receives replies
 * through `window.dshMobileNative.onmessage`. Only the exact-origin main frame is loaded in
 * this Web component, and transfers are bounded (192 KiB chunks, 8 MiB total) and staged in
 * the app cache before the system DocumentViewPicker chooses the destination.
 */
import { util } from '@kit.ArkTS';
import { common, wantConstant, Want } from '@kit.AbilityKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import { TaskProgressService } from './TaskProgressService';
import { Log } from '../common/Log';
import { JsonObject, parseJsonObject, readNumber, readString } from '../common/Json';
import { sanitizeFileName } from '../protocol/DownloadName';

export const BRIDGE_CHUNK_BYTES: number = 192 * 1024;
export const BRIDGE_TOTAL_BYTES: number = 8 * 1024 * 1024;
export const BRIDGE_CAPABILITIES: string[] = [
  'files.save',
  'files.share',
  'clipboard.write',
  'auth.renew',
  'notification.notify',
  'notification.settings',
  'mobile.switch-computer',
  'mobile.display-scale.get',
  'mobile.display-scale.set',
  'share',
  'notification.background.get',
  'notification.background.set'
];

/** App-side hooks supplied by BrowserView for capabilities beyond file transfer. */
export class BridgeHooks {
  renew: () => Promise<void> = async () => undefined;
  switchComputer: () => void = () => undefined;
  applyScale: (scale: number) => void = () => undefined;
  readScale: () => number = () => 1;
}

class SaveTransfer {
  readonly id: string;
  readonly kind: string;
  readonly name: string;
  readonly directory: string;
  readonly totalBytes: number;
  received: number = 0;

  constructor(id: string, kind: string, name: string, directory: string, totalBytes: number) {
    this.id = id;
    this.kind = kind;
    this.name = name;
    this.directory = directory;
    this.totalBytes = totalBytes;
  }
}

export class NativeBridgeHost {
  private context: common.UIAbilityContext | undefined;
  private replyHandler: ((payload: string) => void) | undefined = undefined;
  private hooks: BridgeHooks = new BridgeHooks();
  private transfers: Map<string, SaveTransfer> = new Map<string, SaveTransfer>();
  private sequence: number = 0;

  attach(context: common.UIAbilityContext | undefined,
    replyHandler: (payload: string) => void, hooks: BridgeHooks): void {
    this.context = context;
    this.replyHandler = replyHandler;
    this.hooks = hooks;
  }

  detach(): void {
    this.transfers.forEach((transfer: SaveTransfer) => {
      try { fileIo.rmdirSync(transfer.directory); } catch (error) { Log.warn('bridge cleanup failed'); }
    });
    this.transfers.clear();
  }

  /** Called by the page shim through javaScriptProxy. */
  postMessage(raw: string): void {
    if (raw.length === 0 || raw.length > BRIDGE_CHUNK_BYTES + 4096) {
      return;
    }
    const parsed: JsonObject | undefined = parseJsonObject(raw);
    if (parsed === undefined) {
      return;
    }
    const requestId: string | undefined = readString(parsed, 'requestId');
    const action: string | undefined = readString(parsed, 'action');
    if (requestId === undefined || requestId.length > 128 || action === undefined) {
      return;
    }
    const input: JsonObject | undefined = parsed['input'] === undefined
      ? undefined : (typeof parsed['input'] === 'object' && parsed['input'] !== null
        ? parsed['input'] as JsonObject : undefined);
    this.dispatch(requestId, action, input);
  }

  private reply(requestId: string, ok: boolean, rawValueJson?: string, code?: string): void {
    const parts: string[] = [`"version":1`, `"requestId":${JSON.stringify(requestId)}`, `"ok":${ok ? 'true' : 'false'}`];
    if (rawValueJson !== undefined) {
      parts.push(`"value":${rawValueJson}`);
    }
    if (code !== undefined) {
      parts.push(`"code":${JSON.stringify(code)}`);
    }
    const payload: string = `{${parts.join(',')}}`;
    try {
      this.replyHandler?.(payload);
    } catch (error) {
      Log.warn('bridge reply could not be delivered');
    }
  }

  private dispatch(requestId: string, action: string, input: JsonObject | undefined): void {
    if (action === 'files.save.begin' || action === 'files.share.begin') {
      this.begin(requestId, input, action === 'files.share.begin' ? 'share' : 'save');
    } else if (action === 'files.save.append' || action === 'files.share.append') {
      this.append(requestId, input);
    } else if (action === 'files.save.finish' || action === 'files.share.finish') {
      this.finish(requestId, input);
    } else if (action === 'files.save.cancel' || action === 'files.share.cancel') {
      this.cancel(requestId, input);
    } else if (action === 'clipboard.write') {
      this.writeClipboard(requestId, input);
    } else if (action === 'auth.renew') {
      this.renewAuth(requestId);
    } else if (action === 'notification.notify') {
      this.notify(requestId, input);
    } else if (action === 'notification.settings') {
      this.openNotificationSettings(requestId);
    } else if (action === 'mobile.switch-computer') {
      this.hooks.switchComputer();
      this.reply(requestId, true);
    } else if (action === 'mobile.display-scale.get') {
      this.reply(requestId, true, `{"scale":${this.hooks.readScale()}}`);
    } else if (action === 'mobile.display-scale.set') {
      this.setDisplayScale(requestId, input);
    } else if (action === 'share') {
      this.shareText(requestId, input);
    } else if (action === 'notification.background.get') {
      this.reply(requestId, true, `{"enabled":${TaskProgressService.get().isEnabled()}}`);
    } else if (action === 'notification.background.set') {
      this.setBackgroundNotifications(requestId, input);
    } else {
      this.reply(requestId, false, undefined, 'unsupported');
    }
  }

  private begin(requestId: string, input: JsonObject | undefined, kind: string): void {
    const context: common.UIAbilityContext | undefined = this.context;
    if (context === undefined || input === undefined) {
      this.reply(requestId, false, undefined, 'unavailable');
      return;
    }
    const name: string | undefined = sanitizeFileName(readString(input, 'name'));
    const totalBytes: number | undefined = readNumber(input, 'byteLength') ?? readNumber(input, 'totalBytes');
    if (name === undefined || totalBytes === undefined || !Number.isInteger(totalBytes) ||
        totalBytes <= 0 || totalBytes > BRIDGE_TOTAL_BYTES) {
      this.reply(requestId, false, undefined, 'bad_message');
      return;
    }
    const id: string = `${kind === 'share' ? 'h' : 's'}-${Date.now()}-${++this.sequence}`;
    const directory: string = `${context.cacheDir}/dsh-bridge-${kind}/${id}`;
    try {
      fileIo.mkdirSync(directory, true);
      const file: fileIo.File = fileIo.openSync(`${directory}/payload`,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
      fileIo.closeSync(file);
    } catch (error) {
      this.reply(requestId, false, undefined, 'storage');
      return;
    }
    this.transfers.set(id, new SaveTransfer(id, kind, name, directory, totalBytes));
    this.reply(requestId, true, `{"transferId":${JSON.stringify(id)}}`);
  }

  private append(requestId: string, input: JsonObject | undefined): void {
    if (input === undefined) {
      this.reply(requestId, false, undefined, 'bad_message');
      return;
    }
    const transfer: SaveTransfer | undefined = this.transfers.get(readString(input, 'transferId') ?? '');
    const offset: number | undefined = readNumber(input, 'offset');
    const base64: string | undefined = readString(input, 'data') ?? readString(input, 'base64');
    if (transfer === undefined || offset === undefined || base64 === undefined ||
        offset !== transfer.received || base64.length > BRIDGE_CHUNK_BYTES * 2) {
      this.reply(requestId, false, undefined, 'bad_message');
      return;
    }
    let bytes: Uint8Array;
    try {
      bytes = new util.Base64Helper().decodeSync(base64);
    } catch (error) {
      this.reply(requestId, false, undefined, 'bad_message');
      return;
    }
    if (bytes.length === 0 || bytes.length > BRIDGE_CHUNK_BYTES ||
        transfer.received + bytes.length > transfer.totalBytes ||
        transfer.received + bytes.length > BRIDGE_TOTAL_BYTES) {
      this.reply(requestId, false, undefined, 'bad_message');
      return;
    }
    try {
      const file: fileIo.File = fileIo.openSync(`${transfer.directory}/payload`, fileIo.OpenMode.WRITE_ONLY);
      fileIo.writeSync(file.fd, bytes.buffer);
      fileIo.closeSync(file);
    } catch (error) {
      this.reply(requestId, false, undefined, 'storage');
      return;
    }
    transfer.received += bytes.length;
    this.reply(requestId, true);
  }

  private finish(requestId: string, input: JsonObject | undefined): void {
    if (input === undefined) {
      this.reply(requestId, false, undefined, 'bad_message');
      return;
    }
    const transfer: SaveTransfer | undefined = this.transfers.get(readString(input, 'transferId') ?? '');
    if (transfer === undefined || transfer.received !== transfer.totalBytes) {
      this.reply(requestId, false, undefined, 'bad_message');
      return;
    }
    const source: string = `${transfer.directory}/payload`;
    if (transfer.kind === 'share') {
      const context: common.UIAbilityContext | undefined = this.context;
      if (context === undefined) {
        this.cleanup(transfer);
        this.reply(requestId, false, undefined, 'unavailable');
        return;
      }
      try {
        const uri: string = fileUri.getUriFromPath(source);
        const want: Want = {
          action: 'ohos.want.action.sendData',
          uri: uri,
          type: readString(input, 'mime') ?? 'application/octet-stream',
          flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION
        };
        context.startAbility(want).then(() => {
          this.cleanup(transfer);
          this.reply(requestId, true);
        }).catch((error: BusinessError) => {
          this.cleanup(transfer);
          this.reply(requestId, false, undefined, 'cancelled');
        });
      } catch (error) {
        this.cleanup(transfer);
        this.reply(requestId, false, undefined, 'unavailable');
      }
      return;
    }
    const options: picker.DocumentSaveOptions = { newFileNames: [transfer.name] };
    const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
    documentPicker.save(options).then((uris: Array<string>) => {
      if (uris.length > 0) {
        try {
          fileIo.copyFileSync(source, uris[0]);
        } catch (error) {
          Log.warn('bridge save: could not write picked destination');
          this.reply(requestId, false, undefined, 'storage');
          return;
        }
      }
      this.cleanup(transfer);
      this.reply(requestId, true);
    }).catch((error: BusinessError) => {
      this.cleanup(transfer);
      this.reply(requestId, false, undefined, 'cancelled');
    });
  }

  private cancel(requestId: string, input: JsonObject | undefined): void {
    const transfer: SaveTransfer | undefined = this.transfers.get(input === undefined
      ? '' : (readString(input, 'transferId') ?? ''));
    if (transfer !== undefined) {
      this.cleanup(transfer);
    }
    this.reply(requestId, true);
  }

  private writeClipboard(requestId: string, input: JsonObject | undefined): void {
    const text: string | undefined = input === undefined ? undefined : readString(input, 'text');
    if (text === undefined) {
      this.reply(requestId, false, undefined, 'bad_message');
      return;
    }
    try {
      const data: pasteboard.PasteData = pasteboard.createPlainTextData(text);
      pasteboard.getSystemPasteboard().setPasteData(data);
      this.reply(requestId, true);
    } catch (error) {
      this.reply(requestId, false, undefined, 'unavailable');
    }
  }

  private renewAuth(requestId: string): void {
    this.hooks.renew().then(() => {
      this.reply(requestId, true);
    }).catch((error: Object) => {
      this.reply(requestId, false, undefined, 'renew_failed');
    });
  }

  private notify(requestId: string, input: JsonObject | undefined): void {
    const context: common.UIAbilityContext | undefined = this.context;
    if (context === undefined || input === undefined) {
      this.reply(requestId, false, undefined, 'unavailable');
      return;
    }
    const title: string = (readString(input, 'title') ?? 'DSH').slice(0, 64);
    const body: string = (readString(input, 'body') ?? '').slice(0, 256);
    if (body.length === 0) {
      this.reply(requestId, false, undefined, 'bad_message');
      return;
    }
    notificationManager.isNotificationEnabled().then((enabled: boolean) => {
      if (!enabled) {
        this.reply(requestId, false, undefined, 'denied');
        return;
      }
      const request: notificationManager.NotificationRequest = {
        id: 0x0D5B03,
        content: {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: { title: title, text: body }
        }
      };
      return notificationManager.publish(request);
    }).then(() => {
      this.reply(requestId, true);
    }).catch((error: BusinessError) => {
      this.reply(requestId, false, undefined, 'denied');
    });
  }

  private openNotificationSettings(requestId: string): void {
    const context: common.UIAbilityContext | undefined = this.context;
    if (context === undefined) {
      this.reply(requestId, false, undefined, 'unavailable');
      return;
    }
    notificationManager.openNotificationSettings(context).then(() => {
      this.reply(requestId, true);
    }).catch((error: BusinessError) => {
      this.reply(requestId, false, undefined, 'unavailable');
    });
  }

  private setDisplayScale(requestId: string, input: JsonObject | undefined): void {
    const scale: number | undefined = input === undefined ? undefined : readNumber(input, 'scale');
    if (scale === undefined || !Number.isFinite(scale) || scale < 0.8 || scale > 1.25) {
      this.reply(requestId, false, undefined, 'bad_message');
      return;
    }
    this.hooks.applyScale(scale);
    this.reply(requestId, true);
  }

  private shareText(requestId: string, input: JsonObject | undefined): void {
    const context: common.UIAbilityContext | undefined = this.context;
    const text: string | undefined = input === undefined ? undefined : readString(input, 'text');
    if (context === undefined || text === undefined || text.length === 0 || text.length > 8192) {
      this.reply(requestId, false, undefined, 'bad_message');
      return;
    }
    try {
      const params: Record<string, Object> = {};
      params['ability.params.stream'] = [text];
      const want: Want = {
        action: 'ohos.want.action.sendData',
        type: 'text/plain',
        parameters: params
      };
      context.startAbility(want).then(() => {
        this.reply(requestId, true);
      }).catch((error: BusinessError) => {
        this.reply(requestId, false, undefined, 'cancelled');
      });
    } catch (error) {
      this.reply(requestId, false, undefined, 'unavailable');
    }
  }

  private setBackgroundNotifications(requestId: string, input: JsonObject | undefined): void {
    const context: common.UIAbilityContext | undefined = this.context;
    const enabled: boolean | undefined = input === undefined ? undefined : (input['enabled'] as boolean);
    if (context === undefined || typeof enabled !== 'boolean') {
      this.reply(requestId, false, undefined, 'bad_message');
      return;
    }
    TaskProgressService.get().setEnabled(enabled, context).then((ok: boolean) => {
      this.reply(requestId, ok, undefined, ok ? undefined : 'denied');
    }).catch((error: Object) => {
      this.reply(requestId, false, undefined, 'denied');
    });
  }

  private cleanup(transfer: SaveTransfer): void {
    this.transfers.delete(transfer.id);
    try { fileIo.rmdirSync(transfer.directory); } catch (error) { Log.warn('bridge cleanup failed'); }
  }
}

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
import { camera, cameraPicker } from '@kit.CameraKit';
import { TaskProgressService } from './TaskProgressService';
import { Log } from '../common/Log';
import { JsonObject, parseJsonObject, readNumber, readString } from '../common/Json';
import { sanitizeFileName } from '../protocol/DownloadName';

export const BRIDGE_CHUNK_BYTES: number = 192 * 1024;
export const BRIDGE_TOTAL_BYTES: number = 8 * 1024 * 1024;
export const BRIDGE_CAPABILITIES: string[] = [
  'files.pick',
  'camera.capture',
  'share',
  'files.share',
  'files.save',
  'clipboard.read',
  'clipboard.write',
  'auth.renew',
  'notification.notify',
  'notification.settings',
  'notification.background.get',
  'notification.background.set',
  'mobile.switch-computer',
  'mobile.display-scale.get',
  'mobile.display-scale.set'
];
export const BRIDGE_CLIPBOARD_CHARS: number = 256 * 1024;

/** App-side hooks supplied by BrowserView for capabilities beyond file transfer. */
export class BridgeHooks {
  renew: () => Promise<void> = async () => undefined;
  switchComputer: () => void = () => undefined;
  applyScale: (scale: number) => void = () => undefined;
  readScale: () => number = () => 1;
  /** Shows the PasteButton prompt that grants a one-shot clipboard read. */
  requestClipboardRead: (requestId: string) => void = () => undefined;
}

class SaveTransfer {
  readonly id: string;
  readonly kind: string;
  readonly name: string;
  readonly mime: string;
  readonly directory: string;
  readonly totalBytes: number;
  received: number = 0;

  constructor(id: string, kind: string, name: string, mime: string, directory: string, totalBytes: number) {
    this.id = id;
    this.kind = kind;
    this.name = name;
    this.mime = mime;
    this.directory = directory;
    this.totalBytes = totalBytes;
  }
}

interface AcceptSuffixGroup {
  mime: string;
  suffixes: string[];
}

const ACCEPT_SUFFIX_GROUPS: AcceptSuffixGroup[] = [
  { mime: 'image/*', suffixes: ['.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp', '.heic', '.svg'] },
  { mime: 'video/*', suffixes: ['.mp4', '.webm', '.mov', '.mkv', '.3gp'] },
  { mime: 'audio/*', suffixes: ['.mp3', '.wav', '.m4a', '.aac', '.flac', '.ogg'] },
  { mime: 'text/*', suffixes: ['.txt', '.md', '.csv', '.json', '.html', '.htm', '.xml', '.css', '.js', '.ts', '.log'] },
  { mime: 'application/pdf', suffixes: ['.pdf'] },
  { mime: 'application/json', suffixes: ['.json'] },
  { mime: 'application/zip', suffixes: ['.zip'] },
  { mime: 'application/msword', suffixes: ['.doc'] },
  { mime: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', suffixes: ['.docx'] },
  { mime: 'application/vnd.ms-excel', suffixes: ['.xls'] },
  { mime: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', suffixes: ['.xlsx'] }
];

/** Maps a picked file name to the MIME type reported by Android's ContentResolver. */
export function mimeTypeForName(name: string): string {
  const dot: number = name.lastIndexOf('.');
  if (dot < 0) {
    return 'application/octet-stream';
  }
  switch (name.slice(dot + 1).toLowerCase()) {
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'png':
      return 'image/png';
    case 'gif':
      return 'image/gif';
    case 'webp':
      return 'image/webp';
    case 'bmp':
      return 'image/bmp';
    case 'svg':
      return 'image/svg+xml';
    case 'heic':
      return 'image/heic';
    case 'pdf':
      return 'application/pdf';
    case 'json':
      return 'application/json';
    case 'txt':
    case 'log':
      return 'text/plain';
    case 'md':
      return 'text/markdown';
    case 'csv':
      return 'text/csv';
    case 'html':
    case 'htm':
      return 'text/html';
    case 'css':
      return 'text/css';
    case 'js':
      return 'text/javascript';
    case 'xml':
      return 'application/xml';
    case 'zip':
      return 'application/zip';
    case 'mp3':
      return 'audio/mpeg';
    case 'wav':
      return 'audio/wav';
    case 'm4a':
      return 'audio/mp4';
    case 'mp4':
      return 'video/mp4';
    case 'webm':
      return 'video/webm';
    case 'mov':
      return 'video/quicktime';
    case 'wasm':
      return 'application/wasm';
    case 'doc':
      return 'application/msword';
    case 'docx':
      return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    case 'xls':
      return 'application/vnd.ms-excel';
    case 'xlsx':
      return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    case 'ppt':
      return 'application/vnd.ms-powerpoint';
    case 'pptx':
      return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
    default:
      return 'application/octet-stream';
  }
}

function suffixesForMime(mime: string): string[] {
  for (const group of ACCEPT_SUFFIX_GROUPS) {
    if (group.mime === mime) {
      return group.suffixes;
    }
  }
  return [];
}

function acceptedMimeList(input: JsonObject | undefined): string[] {
  const values: string[] = [];
  if (input === undefined) {
    return values;
  }
  const raw: Object | undefined = input['accept'];
  if (raw === undefined) {
    return values;
  }
  if (typeof raw === 'string') {
    for (const part of (raw as string).split(',')) {
      if (part.trim().length > 0) {
        values.push(part.trim().toLowerCase());
      }
    }
  } else if (Array.isArray(raw)) {
    const items: Object[] = raw as Object[];
    for (const item of items) {
      if (typeof item === 'string') {
        for (const part of (item as string).split(',')) {
          if (part.trim().length > 0) {
            values.push(part.trim().toLowerCase());
          }
        }
      }
    }
  }
  return values;
}

/** Android `accept` MIME filters -> HarmonyOS `fileSuffixFilters` (empty means all files). */
function suffixFilterForAccept(input: JsonObject | undefined): string {
  const mimes: string[] = acceptedMimeList(input);
  if (mimes.length === 0) {
    return '';
  }
  const suffixes: string[] = [];
  for (const mime of mimes) {
    if (mime === '*/*' || mime === '*') {
      return '';
    }
    for (const suffix of suffixesForMime(mime)) {
      if (suffixes.indexOf(suffix) < 0) {
        suffixes.push(suffix);
      }
    }
  }
  return suffixes.join(',');
}

export class NativeBridgeHost {
  private context: common.UIAbilityContext | undefined;
  private replyHandler: ((payload: string) => void) | undefined = undefined;
  private hooks: BridgeHooks = new BridgeHooks();
  private transfers: Map<string, SaveTransfer> = new Map<string, SaveTransfer>();
  private sequence: number = 0;
  private activityRequest: string | undefined = undefined;
  private clipboardRequest: string | undefined = undefined;

  attach(context: common.UIAbilityContext | undefined,
    replyHandler: (payload: string) => void, hooks: BridgeHooks): void {
    this.context = context;
    this.replyHandler = replyHandler;
    this.hooks = hooks;
  }

  detach(): void {
    this.activityRequest = undefined;
    this.clipboardRequest = undefined;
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
    } else if (action === 'files.pick') {
      this.pickFile(requestId, input);
    } else if (action === 'camera.capture') {
      this.capturePhoto(requestId);
    } else if (action === 'clipboard.read') {
      this.readClipboard(requestId);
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
    // dsh-mobile client contract: {name, mime, bytes}; older aliases stay accepted.
    const totalBytes: number | undefined = readNumber(input, 'bytes')
      ?? readNumber(input, 'byteLength') ?? readNumber(input, 'totalBytes');
    const rawMime: string | undefined = readString(input, 'mime');
    const mime: string = rawMime !== undefined && rawMime.length > 0 && rawMime.length <= 128
      ? rawMime : 'application/octet-stream';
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
    this.transfers.set(id, new SaveTransfer(id, kind, name, mime, directory, totalBytes));
    this.reply(requestId, true, `{"id":${JSON.stringify(id)}}`);
  }

  private append(requestId: string, input: JsonObject | undefined): void {
    if (input === undefined) {
      this.reply(requestId, false, undefined, 'bad_message');
      return;
    }
    const transferId: string | undefined = readString(input, 'id') ?? readString(input, 'transferId');
    const transfer: SaveTransfer | undefined = this.transfers.get(transferId ?? '');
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
    this.reply(requestId, true, `{"nextOffset":${transfer.received}}`);
  }

  private finish(requestId: string, input: JsonObject | undefined): void {
    if (input === undefined) {
      this.reply(requestId, false, undefined, 'bad_message');
      return;
    }
    const finishId: string | undefined = readString(input, 'id') ?? readString(input, 'transferId');
    const transfer: SaveTransfer | undefined = this.transfers.get(finishId ?? '');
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
          type: transfer.mime,
          flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION
        };
        context.startAbility(want).then(() => {
          this.cleanup(transfer);
          this.reply(requestId, true, '{"ok":true}');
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
      if (uris.length === 0) {
        this.cleanup(transfer);
        this.reply(requestId, false, undefined, 'cancelled');
        return;
      }
      if (!this.copyToPickedUri(source, uris[0])) {
        this.cleanup(transfer);
        this.reply(requestId, false, undefined, 'storage');
        return;
      }
      this.cleanup(transfer);
      this.reply(requestId, true, '{"ok":true}');
    }).catch((error: BusinessError) => {
      this.cleanup(transfer);
      this.reply(requestId, false, undefined, 'cancelled');
    });
  }

  private cancel(requestId: string, input: JsonObject | undefined): void {
    const id: string | undefined = input === undefined
      ? undefined : (readString(input, 'id') ?? readString(input, 'transferId'));
    const transfer: SaveTransfer | undefined = this.transfers.get(id ?? '');
    if (transfer !== undefined) {
      this.cleanup(transfer);
    }
    this.reply(requestId, true, '{"ok":true}');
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

  /** Opens the system document picker (Android `files.pick`): returns one file as base64. */
  private pickFile(requestId: string, input: JsonObject | undefined): void {
    const context: common.UIAbilityContext | undefined = this.context;
    if (context === undefined) {
      this.reply(requestId, false, undefined, 'unavailable');
      return;
    }
    if (this.activityRequest !== undefined) {
      this.reply(requestId, false, undefined, 'busy');
      return;
    }
    const options: picker.DocumentSelectOptions = { maxSelectNumber: 1 };
    const filter: string = suffixFilterForAccept(input);
    if (filter.length > 0) {
      options.fileSuffixFilters = [filter];
    }
    this.activityRequest = requestId;
    try {
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
      documentPicker.select(options).then((uris: Array<string>) => {
        this.activityRequest = undefined;
        if (uris.length === 0) {
          this.reply(requestId, false, undefined, 'cancelled');
          return;
        }
        this.replyBinaryFile(requestId, uris[0], 'file');
      }).catch((error: BusinessError) => {
        this.activityRequest = undefined;
        this.reply(requestId, false, undefined, 'cancelled');
      });
    } catch (error) {
      this.activityRequest = undefined;
      this.reply(requestId, false, undefined, 'unavailable');
    }
  }

  /** Opens the system camera picker (Android `camera.capture`): one JPEG as base64. */
  private capturePhoto(requestId: string): void {
    const context: common.UIAbilityContext | undefined = this.context;
    if (context === undefined) {
      this.reply(requestId, false, undefined, 'unavailable');
      return;
    }
    if (this.activityRequest !== undefined) {
      this.reply(requestId, false, undefined, 'busy');
      return;
    }
    const path: string = `${context.cacheDir}/dsh-camera-${Date.now()}.jpg`;
    try {
      const created: fileIo.File = fileIo.openSync(path,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
      fileIo.closeSync(created);
    } catch (error) {
      this.reply(requestId, false, undefined, 'storage');
      return;
    }
    const profile: cameraPicker.PickerProfile = {
      cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK,
      saveUri: fileUri.getUriFromPath(path)
    };
    this.activityRequest = requestId;
    cameraPicker.pick(context, [cameraPicker.PickerMediaType.PHOTO], profile).then((result: cameraPicker.PickerResult) => {
      this.activityRequest = undefined;
      if (result.resultCode !== 0 || result.resultUri === undefined || result.resultUri.length === 0) {
        this.removeTemporaryFile(path);
        this.reply(requestId, false, undefined, 'cancelled');
        return;
      }
      this.replyBinaryFile(requestId, path, `camera-${Date.now()}.jpg`);
      this.removeTemporaryFile(path);
    }).catch((error: BusinessError) => {
      this.activityRequest = undefined;
      this.removeTemporaryFile(path);
      this.reply(requestId, false, undefined, 'cancelled');
    });
  }

  private removeTemporaryFile(path: string): void {
    try {
      fileIo.unlinkSync(path);
    } catch (error) {
      Log.warn('camera temp file cleanup failed');
    }
  }

  /**
   * Reads a picked file into the Android-compatible `{name, type, base64}` reply.
   * One file up to the 8 MiB transfer bound is returned (Android `MAX_BINARY_BYTES`).
   */
  private replyBinaryFile(requestId: string, uri: string, fallbackName: string): void {
    let fd: number = -1;
    try {
      const opened: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      fd = opened.fd;
      const size: number = fileIo.statSync(fd).size;
      if (size < 0 || size > BRIDGE_TOTAL_BYTES) {
        fileIo.closeSync(fd);
        fd = -1;
        this.reply(requestId, false, undefined, 'payload_too_large');
        return;
      }
      const bytes: Uint8Array = new Uint8Array(size);
      if (size > 0) {
        const chunk: ArrayBuffer = new ArrayBuffer(64 * 1024);
        const chunkBytes: Uint8Array = new Uint8Array(chunk);
        let position: number = 0;
        while (position < size) {
          const want: number = Math.min(chunk.byteLength, size - position);
          const got: number = fileIo.readSync(fd, chunk, { length: want });
          if (got <= 0) {
            break;
          }
          bytes.set(chunkBytes.subarray(0, got), position);
          position += got;
        }
        if (position !== size) {
          fileIo.closeSync(fd);
          fd = -1;
          this.reply(requestId, false, undefined, 'failed');
          return;
        }
      }
      fileIo.closeSync(fd);
      fd = -1;
      let name: string | undefined = undefined;
      try {
        name = sanitizeFileName(new fileUri.FileUri(uri).name);
      } catch (error) {
        name = undefined;
      }
      if (name === undefined || name.length === 0) {
        name = sanitizeFileName(fallbackName);
      }
      const fileName: string = name === undefined ? 'file' : name;
      const encoded: string = new util.Base64Helper().encodeToStringSync(bytes);
      const value: string = `{"name":${JSON.stringify(fileName)},"type":${JSON.stringify(mimeTypeForName(fileName))},"base64":"${encoded}"}`;
      this.reply(requestId, true, value);
    } catch (error) {
      if (fd >= 0) {
        try {
          fileIo.closeSync(fd);
        } catch (closeError) {
          Log.warn('picked file descriptor cleanup failed');
        }
      }
      this.reply(requestId, false, undefined, 'failed');
    }
  }

  private readClipboard(requestId: string): void {
    if (this.clipboardRequest !== undefined) {
      this.reply(requestId, false, undefined, 'busy');
      return;
    }
    this.clipboardRequest = requestId;
    try {
      this.hooks.requestClipboardRead(requestId);
    } catch (error) {
      this.clipboardRequest = undefined;
      this.reply(requestId, false, undefined, 'unavailable');
    }
  }

  /** Called after the PasteButton gesture: resolves the waiting clipboard.read request. */
  completeClipboardRead(requestId: string, text: string | undefined, code?: string): void {
    if (this.clipboardRequest !== requestId) {
      return;
    }
    this.clipboardRequest = undefined;
    if (text === undefined) {
      this.reply(requestId, false, undefined, code === undefined ? 'cancelled' : code);
      return;
    }
    if (text.length > BRIDGE_CLIPBOARD_CHARS) {
      this.reply(requestId, false, undefined, 'payload_too_large');
      return;
    }
    this.reply(requestId, true, `{"text":${JSON.stringify(text)}}`);
  }

  /** Copies staged bytes into the DocumentViewPicker URI by opening it like the file pick reads. */
  private copyToPickedUri(source: string, destination: string): boolean {
    let input: fileIo.File | undefined = undefined;
    let output: fileIo.File | undefined = undefined;
    try {
      input = fileIo.openSync(source, fileIo.OpenMode.READ_ONLY);
      output = fileIo.openSync(destination, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      const buffer: ArrayBuffer = new ArrayBuffer(64 * 1024);
      let count: number = fileIo.readSync(input.fd, buffer);
      while (count > 0) {
        let written: number = 0;
        while (written < count) {
          const view: Uint8Array = new Uint8Array(buffer, written, count - written);
          const piece: ArrayBuffer = view.buffer.slice(view.byteOffset, view.byteOffset + view.byteLength);
          const got: number = fileIo.writeSync(output.fd, piece);
          if (got <= 0) {
            return false;
          }
          written += got;
        }
        count = fileIo.readSync(input.fd, buffer);
      }
      return true;
    } catch (error) {
      const failure: BusinessError = error as BusinessError;
      Log.warn(`bridge save: could not write picked destination (${failure.code})`);
      return false;
    } finally {
      if (input !== undefined) {
        try { fileIo.closeSync(input); } catch (error) { Log.warn('save source close failed'); }
      }
      if (output !== undefined) {
        try { fileIo.closeSync(output); } catch (error) { Log.warn('save destination close failed'); }
      }
    }
  }

  private cleanup(transfer: SaveTransfer): void {
    this.transfers.delete(transfer.id);
    try { fileIo.rmdirSync(transfer.directory); } catch (error) { Log.warn('bridge cleanup failed'); }
  }
}

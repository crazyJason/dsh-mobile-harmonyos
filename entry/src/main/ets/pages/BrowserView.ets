/**
 * The container that hosts the dedicated DSH Mobile page.
 *
 * Responsibilities beyond a plain `Web` component:
 *  - renew the browsing session and install the gateway cookies before the first load;
 *  - continue past TLS errors only when the served chain verifies to the pinned pairing CA;
 *  - keep navigation on the paired origin, handing any other HTTPS link to the system browser.
 */
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { preferences } from '@kit.ArkData';
import { fileIo } from '@kit.CoreFileKit';
import { picker } from '@kit.CoreFileKit';
import { Log } from '../common/Log';
import { Palette } from '../common/Theme';
import { DeviceRecord } from '../model/DeviceRecord';
import { SETTINGS_PREF_NAME } from '../model/TaskFormStore';
import { AppService, describeSessionFailure, toAuthFailure } from '../service/AppService';
import { TaskProgressService } from '../service/TaskProgressService';
import { BridgeHooks, NativeBridgeHost } from '../service/NativeBridge';
import { NATIVE_BRIDGE_SHIM } from '../common/NativeBridgeScript';
import { isExternalHttps, isPinnedAuthority, isSameOrigin, isSameOriginBlob } from '../protocol/Origin';
import { resolveDownloadName } from '../protocol/DownloadName';
import { isRestorableDocumentUrl, saveableDocumentUrl } from '../protocol/LastDocument';

const SESSION_REFRESH_MS: number = 10 * 60 * 1000;

/** Page-level back handling needs access to the active WebView history controller. */
export class BrowserNavigation {
  static controller: webview.WebviewController | undefined = undefined;
}

@Component
export struct BrowserView {
  @Prop record: DeviceRecord = new DeviceRecord();
  @Prop initialRoute: string = '';
  onExit: () => void = () => undefined;

  @State private url: string = '';
  @State private ready: boolean = false;
  @State private failure: string = '';
  @State private progress: number = 0;
  @State private pageTitle: string = '';
  @State private loading: boolean = true;
  @State private clipboardPrompt: string = '';
  private controller: webview.WebviewController = new webview.WebviewController();
  private bridge: NativeBridgeHost = new NativeBridgeHost();
  private messagePort: webview.WebMessagePort | undefined = undefined;
  private pagePort: webview.WebMessagePort | undefined = undefined;
  private bridgeReloaded: boolean = false;
  private displayScale: number = 1;
  private sslConfirmed: boolean = false;
  private refreshTimer: number = -1;

  aboutToAppear(): void {
    this.setupDownloadDelegate();
    BrowserNavigation.controller = this.controller;
    this.displayScale = this.readDisplayScale();
    const hooks: BridgeHooks = new BridgeHooks();
    hooks.renew = (): Promise<void> => AppService.get().renewSession(this.record).then(() => undefined);
    hooks.switchComputer = (): void => this.onExit();
    hooks.readScale = (): number => this.displayScale;
    hooks.requestClipboardRead = (requestId: string): void => {
      this.clipboardPrompt = requestId;
    };
    hooks.applyScale = (scale: number): void => {
      this.displayScale = scale;
      this.saveDisplayScale(scale);
      try { this.controller.zoom(scale * 100); } catch (error) { Log.warn('page zoom unavailable'); }
    };
    this.bridge.attach(AppService.get().abilityContext(), (payload: string) => {
      try {
        this.messagePort?.postMessageEvent(payload);
      } catch (error) {
        Log.warn('bridge reply could not be posted');
      }
    }, hooks);
    this.open();
    TaskProgressService.get().start(this.record);
    this.refreshTimer = setInterval(() => {
      if (this.ready) {
        AppService.get().renewSession(this.record).catch((error: Object) => {
          Log.warn('background session renewal failed');
        });
      }
    }, SESSION_REFRESH_MS);
  }

  aboutToDisappear(): void {
    BrowserNavigation.controller = undefined;
    if (this.clipboardPrompt.length > 0) {
      this.bridge.completeClipboardRead(this.clipboardPrompt, undefined, 'cancelled');
      this.clipboardPrompt = '';
    }
    if (this.refreshTimer >= 0) {
      clearInterval(this.refreshTimer);
      this.refreshTimer = -1;
    }
    this.bridge.detach();
    TaskProgressService.get().stop();
  }

  /**
   * Downloads from the paired origin are saved through the system document picker, using the
   * real filename (Content-Disposition -> /api/file?path= -> URL) instead of `file.bin`.
   * Cross-origin downloads are refused: no untrusted bytes ever reach the picker.
   */
  private setupDownloadDelegate(): void {
    const delegate: webview.WebDownloadDelegate = new webview.WebDownloadDelegate();
    delegate.onBeforeDownload((item: webview.WebDownloadItem) => {
      this.handleDownloadItem(item);
    });
    delegate.onDownloadFinish((item: webview.WebDownloadItem) => {
      if (item.getState() === webview.WebDownloadState.COMPLETED) {
        this.saveDownloadedFile(item);
      }
    });
    webview.WebDownloadManager.setDownloadDelegate(delegate);
  }

  private handleDownloadItem(item: webview.WebDownloadItem): void {
    const url: string = item.getUrl();
    if (!isSameOrigin(this.record.origin(), url)) {
      Log.warn('blocked download from a non-paired origin');
      item.cancel();
      return;
    }
    const name: string = resolveDownloadName(item.getSuggestedFileName(), url);
    const context: common.UIAbilityContext | undefined = AppService.get().abilityContext();
    if (context === undefined) {
      item.cancel();
      return;
    }
    const tempPath: string = `${context.cacheDir}/dsh-download-${Date.now()}-${name}`;
    try {
      item.start(tempPath);
    } catch (error) {
      Log.warn('could not start download');
      item.cancel();
    }
  }

  private saveDownloadedFile(item: webview.WebDownloadItem): void {
    const name: string = resolveDownloadName(item.getSuggestedFileName(), item.getUrl());
    const source: string = item.getFullPath();
    const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
    const options: picker.DocumentSaveOptions = { newFileNames: [name] };
    documentPicker.save(options).then(async (uris: Array<string>): Promise<void> => {
      if (uris.length === 0) {
        return;
      }
      try {
        // Open the picker URI first: copyFile expects a path or a file descriptor.
        const target: fileIo.File = await fileIo.open(uris[0], fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
        try {
          await fileIo.copyFile(source, target.fd);
        } finally {
          await fileIo.close(target);
        }
      } catch (error) {
        Log.warn('could not write the picked download destination');
        promptAction.showToast({ message: AppService.tr('browser_save_failed') });
      }
    }).catch((error: BusinessError) => {
      Log.warn('download destination picker was cancelled');
    });
  }

  /** Renews the session, installs cookies, then mounts the page. */
  private open(): void {
    this.failure = '';
    this.loading = true;
    AppService.get().renewSession(this.record).then(() => {
      AppService.get().markConnected(this.record).catch(() => {
        Log.warn('could not record the connection time');
      });
      this.url = this.initialRoute.length > 0
        ? `${this.record.origin().serialized()}${this.initialRoute}`
        : this.restoreDocumentUrl();
      this.ready = true;
    }).catch((error: Object) => {
      TaskProgressService.get().clearSession();
      this.failure = describeSessionFailure(toAuthFailure(error));
      this.loading = false;
    });
  }

  private readDisplayScale(): number {
    try {
      const context: common.UIAbilityContext | undefined = AppService.get().abilityContext();
      if (context === undefined) { return 1; }
      const prefs: preferences.Preferences = preferences.getPreferencesSync(context,
        { name: SETTINGS_PREF_NAME });
      const scale: number = prefs.getSync(`display_scale_${this.record.origin().key()}`, 1) as number;
      return Number.isFinite(scale) && scale >= 0.8 && scale <= 1.25 ? scale : 1;
    } catch (error) {
      return 1;
    }
  }

  private saveDisplayScale(scale: number): void {
    try {
      const context: common.UIAbilityContext | undefined = AppService.get().abilityContext();
      if (context === undefined) { return; }
      const prefs: preferences.Preferences = preferences.getPreferencesSync(context,
        { name: SETTINGS_PREF_NAME });
      prefs.putSync(`display_scale_${this.record.origin().key()}`, scale);
      prefs.flush();
    } catch (error) {
      Log.warn('could not persist the display scale');
    }
  }

  /** Restores the last successful root document URL on the same paired origin. */
  private restoreDocumentUrl(): string {
    const origin = this.record.origin();
    const fallback: string = `${origin.serialized()}/`;
    try {
      const context: common.UIAbilityContext | undefined = AppService.get().abilityContext();
      if (context === undefined) {
        return fallback;
      }
      const prefs: preferences.Preferences = preferences.getPreferencesSync(context,
        { name: SETTINGS_PREF_NAME });
      const saved: string = prefs.getSync(`last_document_url_${origin.key()}`, '') as string;
      return isRestorableDocumentUrl(origin, saved) ? saved : fallback;
    } catch (error) {
      return fallback;
    }
  }

  private saveDocumentUrl(): void {
    const origin = this.record.origin();
    const safe: string | undefined = saveableDocumentUrl(origin, this.controller.getUrl());
    if (safe === undefined) {
      return;
    }
    try {
      const context: common.UIAbilityContext | undefined = AppService.get().abilityContext();
      if (context === undefined) {
        return;
      }
      const prefs: preferences.Preferences = preferences.getPreferencesSync(context,
        { name: SETTINGS_PREF_NAME });
      prefs.putSync(`last_document_url_${origin.key()}`, safe);
      prefs.flush();
    } catch (error) {
      Log.warn('could not persist the last document URL');
    }
  }

  /** Creates the WebMessagePort pair and injects `window.dshMobileNative` into the page. */
  private setupBridgePorts(): void {
    try {
      if (this.messagePort === undefined) {
        const ports: Array<webview.WebMessagePort> = this.controller.createWebMessagePorts();
        this.messagePort = ports[0];
        this.pagePort = ports[1];
        this.messagePort.onMessageEvent((data: webview.WebMessage) => {
          this.bridge.postMessage(String(data));
        });
      }
      if (this.pagePort !== undefined) {
        this.controller.postMessage('dshMobileNative', [this.pagePort], `${this.record.origin().serialized()}/`);
      }
    } catch (error) {
      Log.warn('native bridge port setup failed');
    }
  }

  private retry(): void {
    this.ready = false;
    this.sslConfirmed = false;
    this.open();
  }

  /**
   * ArkWeb reports every resource that fails certificate validation. The paired gateway uses a
   * private CA, so the request continues only after the served chain is proven to belong to that
   * CA; anything else is cancelled.
   */
  private handleSslError(event: SslErrorEvent): void {
    if (this.sslConfirmed) {
      event.handler.handleConfirm();
      return;
    }
    const chain: Uint8Array[] = event.certChainData === undefined ? [] : event.certChainData;
    if (chain.length === 0) {
      event.handler.handleCancel();
      return;
    }
    // ArkWeb reports WebSocket handshake failures with a `wss:` URL, so the secure scheme family
    // must be accepted while host and port still have to match exactly.
    if (!isPinnedAuthority(this.record.origin(), event.url)) {
      event.handler.handleCancel();
      return;
    }
    AppService.get().shouldContinueSslError(this.record, chain).then((trusted: boolean) => {
      if (trusted) {
        this.sslConfirmed = true;
        event.handler.handleConfirm();
      } else {
        event.handler.handleCancel();
        this.failure = AppService.tr('browser_cert_mismatch');
        this.loading = false;
      }
    }).catch(() => {
      event.handler.handleCancel();
    });
  }

  /** Keeps the container on the paired origin and hands other HTTPS links to the browser. */
  private handleLoadIntercept(event: OnLoadInterceptEvent): boolean {
    const target: string = event.data.getRequestUrl();
    if (isSameOriginBlob(this.record.origin(), target)) {
      return false;
    }
    if (isSameOrigin(this.record.origin(), target)) {
      return false;
    }
    if (isExternalHttps(target)) {
      const context: common.UIAbilityContext | undefined = AppService.get().abilityContext();
      if (context !== undefined) {
        context.startAbility({
          action: 'ohos.want.action.viewData',
          entities: ['entity.system.browsable'],
          uri: target
        }).catch((error: BusinessError) => {
          Log.warn(`could not hand ${target} to the browser`);
        });
      }
      return true;
    }
    return false;
  }

  /** Resolves a waiting clipboard.read after the PasteButton gesture granted a one-shot read. */
  private finishClipboardRead(result: PasteButtonOnClickResult | undefined): void {
    const requestId: string = this.clipboardPrompt;
    if (requestId.length === 0) {
      return;
    }
    if (result === undefined) {
      this.clipboardPrompt = '';
      this.bridge.completeClipboardRead(requestId, undefined, 'cancelled');
      return;
    }
    if (result !== PasteButtonOnClickResult.SUCCESS) {
      this.clipboardPrompt = '';
      this.bridge.completeClipboardRead(requestId, undefined, 'permission_denied');
      return;
    }
    pasteboard.getSystemPasteboard().getData().then((data: pasteboard.PasteData) => {
      if (this.clipboardPrompt !== requestId) {
        return;
      }
      this.clipboardPrompt = '';
      this.bridge.completeClipboardRead(requestId, data.getPrimaryText());
    }).catch((error: BusinessError) => {
      if (this.clipboardPrompt !== requestId) {
        return;
      }
      this.clipboardPrompt = '';
      Log.warn('clipboard read after PasteButton failed');
      this.bridge.completeClipboardRead(requestId, undefined, 'permission_denied');
    });
  }

  @Builder
  topBar() {
    Row({ space: 10 }) {
      Button('‹')
        .fontSize(20)
        .width(38)
        .height(38)
        .backgroundColor(Palette.surfaceRaised)
        .fontColor(Palette.textPrimary)
        .borderRadius(12)
        .onClick(() => this.onExit())
      Column({ space: 2 }) {
        Text(this.pageTitle.length > 0 ? this.pageTitle : this.record.name)
          .fontSize(14)
          .fontColor(Palette.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(this.record.origin().serialized().replace('https://', ''))
          .fontSize(11)
          .fontColor(Palette.textMuted)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Button('↻')
        .fontSize(17)
        .width(38)
        .height(38)
        .backgroundColor(Palette.surfaceRaised)
        .fontColor(Palette.textPrimary)
        .borderRadius(12)
        .onClick(() => {
          if (!this.ready) {
            this.retry();
            return;
          }
          try {
            this.controller.refresh();
          } catch (error) {
            promptAction.showToast({ message: AppService.tr('page_not_ready') });
          }
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .backgroundColor(Palette.background)
  }

  @Builder
  failureOverlay() {
    Column({ space: 14 }) {
      Text(AppService.tr('browser_failure_title'))
        .fontSize(16)
        .fontColor(Palette.textPrimary)
        .fontWeight(FontWeight.Medium)
      Text(this.failure)
        .fontSize(13)
        .fontColor(Palette.textSecondary)
        .textAlign(TextAlign.Center)
        .lineHeight(20)
      Row({ space: 12 }) {
        Button(AppService.tr('retry'))
          .height(40)
          .layoutWeight(1)
          .backgroundColor(Palette.accent)
          .fontColor(Palette.onAccent)
          .onClick(() => this.retry())
        Button(AppService.tr('back_to_list'))
          .height(40)
          .layoutWeight(1)
          .backgroundColor(Palette.surfaceRaised)
          .fontColor(Palette.textPrimary)
          .onClick(() => this.onExit())
      }
      .width('100%')
    }
    .width('100%')
    .padding(24)
    .justifyContent(FlexAlign.Center)
    .layoutWeight(1)
  }

  build() {
    Column() {
      this.topBar()
      Stack({ alignContent: Alignment.TopStart }) {
        if (this.ready) {
          Web({ src: this.url, controller: this.controller })
            .width('100%')
            .height('100%')
            .domStorageAccess(true)
            .javaScriptAccess(true)
            .fileAccess(false)
            .imageAccess(true)
            .mixedMode(MixedMode.Compatible)
            .cacheMode(CacheMode.Default)
            .darkMode(WebDarkMode.Auto)
            .horizontalScrollBarAccess(false)
            .onSslErrorEvent((event: SslErrorEvent) => {
              this.handleSslError(event);
            })
            .onLoadIntercept((event: OnLoadInterceptEvent) => this.handleLoadIntercept(event))
    .onPageBegin(() => {
      this.loading = true;
    })
            .onProgressChange((event: OnProgressChangeEvent) => {
              this.progress = event.newProgress;
            })
            .onPageEnd(() => {
              this.loading = false;
              this.progress = 0;
              this.saveDocumentUrl();
              if (this.displayScale !== 1) {
                try { this.controller.zoom(this.displayScale * 100); } catch (error) {
                  Log.warn('page zoom unavailable');
                }
              }
              try {
                this.controller.runJavaScript(NATIVE_BRIDGE_SHIM);
                this.setupBridgePorts();
                this.controller.runJavaScript('window.__dshBridgeHost = typeof window.__DSH_MOBILE_NATIVE__;').then((result: string) => {
                  if (result.indexOf('undefined') >= 0 && !this.bridgeReloaded) {
                    this.bridgeReloaded = true;
                    this.controller.refresh();
                  }
                }).catch(() => {
                  Log.warn('bridge host probe failed');
                });
              } catch (error) {
                Log.warn('native bridge shim could not be installed');
              }
            })
            .onTitleReceive((event: OnTitleReceiveEvent) => {
              this.pageTitle = event.title;
            })
            .onErrorReceive((event: OnErrorReceiveEvent) => {
              if (event.request.isMainFrame() && event.error.getErrorInfo().length > 0) {
                Log.warn('page load reported an error');
              }
            })
        } else if (this.failure.length > 0) {
          this.failureOverlay()
        } else {
          Column({ space: 12 }) {
            LoadingProgress().width(32).height(32).color(Palette.accent)
            Text(AppService.tr('connecting'))
              .fontSize(13)
              .fontColor(Palette.textSecondary)
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        }

        if (this.clipboardPrompt.length > 0) {
          Column() {
            Column({ space: 14 }) {
              Text(AppService.tr('clipboard_read_title'))
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(Palette.textPrimary)
              Text(AppService.tr('clipboard_read_hint'))
                .fontSize(13)
                .fontColor(Palette.textSecondary)
                .lineHeight(20)
              Row({ space: 12 }) {
                Row() {
                  PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE })
                    .fontSize(14)
                    .height(40)
                    .width('100%')
                    .backgroundColor(Palette.accent)
                    .fontColor(Palette.onAccent)
                    .borderRadius(10)
                    .onClick((event: ClickEvent, result: PasteButtonOnClickResult) => {
                      this.finishClipboardRead(result);
                    })
                }
                .layoutWeight(1)
                .height(40)
                .alignItems(VerticalAlign.Center)

                Button(AppService.tr('cancel'))
                  .fontSize(14)
                  .height(40)
                  .layoutWeight(1)
                  .backgroundColor(Palette.surfaceRaised)
                  .fontColor(Palette.textPrimary)
                  .borderRadius(10)
                  .onClick(() => this.finishClipboardRead(undefined))
              }
              .width('100%')
            }
            .width('88%')
            .padding(20)
            .backgroundColor(Palette.surface)
            .borderRadius(16)
            .border({ width: 1, color: Palette.stroke })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor('#E60B0E14')
        }

        if (this.progress > 0 && this.progress < 100) {
          Progress({ value: this.progress, total: 100, type: ProgressType.Linear })
            .width('100%')
            .height(2)
            .color(Palette.accent)
            .backgroundColor(Palette.surface)
        }
      }
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Palette.background)
  }
}

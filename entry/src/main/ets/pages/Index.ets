/**
 * Root screen.
 *
 * The app keeps three views in one page instead of routing: the ArkWeb container must survive
 * re-renders of the device list, and a paired session is more expensive to rebuild than a view
 * switch. `view` is the single source of navigation truth.
 */
import { webview } from '@kit.ArkWeb';
import { promptAction } from '@kit.ArkUI';
import { pasteboard, BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { Log } from '../common/Log';
import { Palette } from '../common/Theme';
import { ScanOutcome, ScanStatus, scanPairingQr } from '../common/Scanner';
import { AccessMode, DeviceRecord, DeviceStatus } from '../model/DeviceRecord';
import { AppService, PairingInput, describeFailure, describePairingFailure, interpretPairingInput, toAuthFailure } from '../service/AppService';
import { PairingTarget } from '../protocol/PairingKey';
import { GatewayConnection, GatewayOrigin, isPrivateNetworkHost, parseManualAddress, parseOrigin } from '../protocol/Origin';
import { GatewayDiscovery, NativeProbe } from '../protocol/GatewayHttp';
import { BrowserView, BrowserNavigation } from './BrowserView';
import { SelfCheckResult, runSelfCheck } from '../common/SelfCheck';
import { TaskProgressService } from '../service/TaskProgressService';
import { LOCALE_NAMES, SUPPORTED_LOCALES } from '../common/I18n';
import { applyLocale, effectiveLocale, storedLocale } from '../common/LocalePreference';

enum ViewName {
  LIST = 'LIST',
  ADD = 'ADD',
  BROWSER = 'BROWSER',
  SETTINGS = 'SETTINGS'
}

/**
 * A record without a credential cannot be probed or opened: the secret lives in the Asset Store,
 * which becomes unreadable after a reinstall or a signature change. That is different from a
 * gateway-side revocation, so it gets its own label and explanation instead of a silent probe skip.
 */
function credentialMissing(record: DeviceRecord): boolean {
  return record.deviceToken.length === 0 && record.status !== DeviceStatus.REVOKED
    && record.status !== DeviceStatus.EXPIRED;
}

/** Relative age rendered with the same eight-locale dictionary as the rest of the card. */
function formatRelativeLocalized(epochMillis: number): string {
  if (epochMillis <= 0) {
    return AppService.tr('time_never');
  }
  const delta: number = Date.now() - epochMillis;
  if (delta < 60 * 1000) {
    return AppService.tr('time_just_now');
  }
  if (delta < 60 * 60 * 1000) {
    return AppService.trFormat('time_minutes_ago', String(Math.floor(delta / (60 * 1000))));
  }
  if (delta < 24 * 60 * 60 * 1000) {
    return AppService.trFormat('time_hours_ago', String(Math.floor(delta / (60 * 60 * 1000))));
  }
  return AppService.trFormat('time_days_ago', String(Math.floor(delta / (24 * 60 * 60 * 1000))));
}

/** Status text for one paired record. */
function statusLabel(record: DeviceRecord): string {
  if (credentialMissing(record)) {
    return AppService.tr('status_needs_pairing');
  }
  switch (record.status) {
    case DeviceStatus.CHECKING:
      return AppService.tr('status_checking');
    case DeviceStatus.REACHABLE:
      return AppService.tr('status_reachable');
    case DeviceStatus.UNREACHABLE:
      return AppService.tr('status_unreachable');
    case DeviceStatus.REVOKED:
      return AppService.tr('status_revoked');
    case DeviceStatus.EXPIRED:
      return AppService.tr('status_expired');
    case DeviceStatus.ADDRESS_CHANGED:
      return AppService.tr('status_address_changed');
    default:
      return AppService.tr('status_none');
  }
}

function statusColor(record: DeviceRecord): string {
  if (credentialMissing(record)) {
    return Palette.warning;
  }
  switch (record.status) {
    case DeviceStatus.REACHABLE:
      return Palette.success;
    case DeviceStatus.CHECKING:
      return Palette.warning;
    case DeviceStatus.REVOKED:
    case DeviceStatus.EXPIRED:
      return Palette.danger;
    default:
      return Palette.textMuted;
  }
}

@Entry
@Component
struct Index {
  @State private view: ViewName = ViewName.LIST;
  @State private devices: DeviceRecord[] = [];
  @State private activeDevice: DeviceRecord | undefined = undefined;
  @State private initialRoute: string = '';
  @State private busy: boolean = false;
  @State private pairingError: string = '';
  @State private pairingStatus: string = '';
  @State private scanBusy: boolean = false;
  @State private scanQrBusy: boolean = false;
  @State private discovered: GatewayDiscovery[] = [];
  @State private pairInput: string = '';
  @State private manualHost: string = '';
  @State private selectedDiscovery: GatewayDiscovery | undefined = undefined;
  @State private renameTarget: DeviceRecord | undefined = undefined;
  @State private renameValue: string = '';
  @State private showRenameSheet: boolean = false;
  @State private localeTick: number = 0;
  private statusTimer: number = -1;

  onBackPress(): boolean {
    if (this.view === ViewName.BROWSER) {
      const controller: webview.WebviewController | undefined = BrowserNavigation.controller;
      if (controller !== undefined && controller.accessBackward()) {
        controller.backward();
        return true;
      }
      // At WebView root, return false so the UIAbility moves to the background (targetSdk >= 12),
      // preserving the live WebView, scroll position and draft (Android 0.8.9 parity).
      return false;
    }
    if (this.view === ViewName.SETTINGS || this.view === ViewName.ADD) {
      this.view = ViewName.LIST;
      return true;
    }
    return false;
  }

  aboutToAppear(): void {
    AppService.navigationListener = (nav) => {
      const target = AppService.get().find(nav.deviceKey);
      if (target !== undefined) {
        // Unmount the current BrowserView first so a notification tap while already browsing
        // remounts it with the validated `/?dsh-session=...` route (Android 0.8.9 parity).
        this.view = ViewName.LIST;
        this.activeDevice = undefined;
        setTimeout(() => {
          this.activeDevice = target;
          this.initialRoute = nav.route;
          this.view = ViewName.BROWSER;
        }, 50);
      }
    };
    AppService.get().initialize().then(() => {
      this.reloadDevices();
      AppService.deliverNavigation();
    }).catch(() => {
      this.toast(AppService.tr('error_load_devices'));
    });
    const context: common.UIAbilityContext | undefined = AppService.get().abilityContext();
    if (context !== undefined) {
      TaskProgressService.get().init(context).catch(() => {
        Log.warn('task progress settings unavailable');
      });
    }
    // Periodic reachability refresh while the list is visible (Android DeviceStatusPoller parity).
    this.statusTimer = setInterval(() => {
      if (this.view === ViewName.LIST && !this.busy) {
        this.refreshStatuses();
      }
    }, 30_000);
  }

  aboutToDisappear(): void {
    if (this.statusTimer >= 0) {
      clearInterval(this.statusTimer);
      this.statusTimer = -1;
    }
  }

  private reloadDevices(): void {
    this.devices = AppService.get().list().slice(0);
    this.refreshStatuses();
  }

  /** Probes every stored device in the background; each result updates only its own record. */
  private refreshStatuses(): void {
    for (const record of this.devices) {
      if (!record.isConnectable()) {
        continue;
      }
      this.applyChecking(record.key);
      AppService.get().probe(record)
        .then((probe: NativeProbe) => AppService.get().applyProbeOutcome(record, probe, undefined))
        .catch((error: Object) => AppService.get().applyProbeOutcome(record, undefined, toAuthFailure(error)))
        .then(() => {
          this.devices = AppService.get().list().slice(0);
        })
        .catch(() => {
          this.devices = AppService.get().list().slice(0);
        });
    }
  }

  private applyChecking(key: string): void {
    const updated: DeviceRecord[] = [];
    for (const record of this.devices) {
      if (record.key === key) {
        const copy: DeviceRecord = record.copy();
        copy.status = DeviceStatus.CHECKING;
        updated.push(copy);
      } else {
        updated.push(record);
      }
    }
    this.devices = updated;
  }

  private toast(message: string): void {
    promptAction.showToast({ message: message, duration: 2200 });
  }

  /** Enables or disables task notifications, requesting the system permission on the way in. */
  private toggleTaskNotifications(): void {
    const enabled: boolean = TaskProgressService.get().isEnabled();
    TaskProgressService.get().setEnabled(!enabled, AppService.get().abilityContext()).then((ok: boolean) => {
      this.toast(ok
        ? (enabled ? AppService.tr('task_notify_disabled') : AppService.tr('task_notify_enabled'))
        : AppService.tr('notify_permission_needed'));
      this.localeTick++;
    }).catch(() => {
      this.toast(AppService.tr('task_notify_failed'));
    });
  }

  private localeLabel(locale: string): string {
    return locale === 'system'
      ? LOCALE_NAMES['system'][effectiveLocale(AppService.get().abilityContext())]
      : LOCALE_NAMES[locale][locale];
  }

  private selectLocale(locale: string): void {
    const context: common.UIAbilityContext | undefined = AppService.get().abilityContext();
    if (context !== undefined) {
      applyLocale(context, locale);
      this.localeTick++;
      this.toast(this.localeLabel(locale));
    }
  }

  @Builder
  settingsView() {
    Column({ space: 10 }) {
      Row({ space: 12 }) {
        Button('‹')
          .fontSize(20)
          .width(38)
          .height(38)
          .backgroundColor(Palette.surfaceRaised)
          .fontColor(Palette.textPrimary)
          .borderRadius(12)
          .onClick(() => { this.view = ViewName.LIST; })
        Text(AppService.tr('settings'))
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(Palette.textPrimary)
          .layoutWeight(1)
      }
      Scroll() {
        Column({ space: 10 }) {
          Row() {
            Text(AppService.tr(TaskProgressService.get().isEnabled() ? 'task_notify_on' : 'task_notify_off'))
              .fontSize(15)
              .fontColor(Palette.textPrimary)
            Blank()
            Text(AppService.tr(TaskProgressService.get().isEnabled() ? 'disable_task_notify' : 'enable_task_notify'))
              .fontSize(12)
              .fontColor(Palette.accent)
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 12, bottom: 12 })
          .backgroundColor(Palette.surface)
          .borderRadius(12)
          .onClick(() => this.toggleTaskNotifications())
          Text(AppService.tr('interface_language'))
            .fontSize(13)
            .fontColor(Palette.textMuted)
            .width('100%')
            .margin({ top: 8 })
          ForEach(SUPPORTED_LOCALES, (locale: string) => {
            Row() {
              Text(this.localeLabel(locale))
                .fontSize(15)
                .fontColor(Palette.textPrimary)
              Blank()
              if (storedLocale(AppService.get().abilityContext()) === locale) {
                Text(AppService.tr('selected'))
                  .fontSize(12)
                  .fontColor(Palette.accent)
              }
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 12, bottom: 12 })
            .backgroundColor(Palette.surface)
            .borderRadius(12)
            .onClick(() => this.selectLocale(locale))
          }, (locale: string) => locale)
          // The empty state is not the only place a user may need the protocol self-check: after a
          // pairing exists (or after a reinstall) it must stay reachable without deleting records.
          Row() {
            Text(AppService.tr('self_check'))
              .fontSize(15)
              .fontColor(Palette.textPrimary)
            Blank()
            Text('›')
              .fontSize(20)
              .fontColor(Palette.textMuted)
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 12, bottom: 12 })
          .backgroundColor(Palette.surface)
          .borderRadius(12)
          .onClick(() => this.showSelfCheck())
        }
        .width('100%')
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: 20, bottom: 32 })
    .backgroundColor(Palette.background)
  }

  private readClipboard(): void {
    pasteboard.getSystemPasteboard().getData().then((data: pasteboard.PasteData) => {
      const text: string = data.getPrimaryText();
      if (text.length > 0) {
        this.pairInput = text.trim();
        this.pairingError = '';
        this.toast(AppService.tr('clip_pasted'));
      } else {
        this.toast(AppService.tr('clip_empty'));
      }
    }).catch((error: BusinessError) => {
      Log.warn('clipboard read unavailable');
      this.toast(AppService.tr('clip_failed'));
    });
  }

  /**
   * Scans the pairing QR shown by the desktop plugin.
   *
   * The QR payload is the pairing link, so a scanned link takes the exact same path as a pasted
   * one (`interpretPairingInput`): the origin comes from the link and the CA rules are unchanged.
   * Only a bare key payload still needs an address, which a scan cannot supply.
   */
  private scanPairingCode(): void {
    if (this.scanQrBusy || this.busy) {
      return;
    }
    const context: common.UIAbilityContext | undefined = AppService.get().abilityContext();
    if (context === undefined) {
      this.toast(AppService.tr('scan_unavailable'));
      return;
    }
    this.pairingError = '';
    this.scanQrBusy = true;
    scanPairingQr(context).then((outcome: ScanOutcome) => {
      this.scanQrBusy = false;
      if (outcome.status === ScanStatus.CANCELLED) {
        // Backing out of the system scanning UI is not an error worth a message.
        return;
      }
      if (outcome.status !== ScanStatus.SCANNED) {
        this.pairingError = AppService.tr('scan_failed');
        return;
      }
      const parsed: PairingInput = interpretPairingInput(outcome.text);
      if (parsed.key === undefined) {
        this.pairingError = parsed.error;
        return;
      }
      this.pairInput = outcome.text;
      if (parsed.target === undefined) {
        this.pairingError = AppService.tr('scan_key_only');
        return;
      }
      this.toast(AppService.tr('scan_recognized'));
      // The link carries its origin, so pairing can continue without another tap: the code is
      // short-lived and every extra step risks an expired pairing code.
      this.startPairing();
    }).catch(() => {
      this.scanQrBusy = false;
      this.pairingError = AppService.tr('scan_failed');
    });
  }

  private scanLan(): void {
    if (this.scanBusy) {
      return;
    }
    this.scanBusy = true;
    this.discovered = [];
    this.pairingError = '';
    AppService.get().discoverLan(false).then((found: GatewayDiscovery[]) => {
      this.discovered = found;
      if (found.length === 0) {
        this.toast(AppService.tr('discovered_none'));
      }
    }).catch((error: Object) => {
      this.toast(AppService.tr('scan_failed'));
    }).then(() => {
      this.scanBusy = false;
    });
  }

  private selectDiscovered(entry: GatewayDiscovery): void {
    this.selectedDiscovery = entry;
    this.manualHost = `${entry.origin.host}:${entry.origin.port}`;
    this.pairingError = '';
  }

  /** Resolves the pasted value plus the optional manual host into a pairing target. */
  private startPairing(): void {
    if (this.busy) {
      return;
    }
    this.pairingError = '';
    const parsed: PairingInput = interpretPairingInput(this.pairInput);
    const key = parsed.key;
    if (key === undefined) {
      this.pairingError = parsed.error;
      return;
    }
    let target: PairingTarget | undefined = parsed.target;
    if (target === undefined) {
      // A bare key needs an address: the discovered computer, then the manual field.
      let originText: string = '';
      if (this.selectedDiscovery !== undefined) {
        originText = this.selectedDiscovery.origin.serialized();
        if (this.selectedDiscovery.instanceId !== key.instanceId) {
          this.pairingError = AppService.tr('key_mismatch');
          return;
        }
      } else if (this.manualHost.trim().length > 0) {
        // The field accepts `host` or `host:port`; a missing port follows the entry type (3443 LAN,
        // 443 public), because appending the LAN port to a tunnel hostname only times out.
        const manual: GatewayOrigin | undefined = parseManualAddress(this.manualHost);
        if (manual === undefined) {
          this.pairingError = AppService.tr('bad_address');
          return;
        }
        originText = manual.serialized();
      } else {
        this.pairingError = AppService.tr('need_origin');
        return;
      }
      const origin: GatewayOrigin | undefined = parseOrigin(originText);
      if (origin === undefined) {
        this.pairingError = AppService.tr('bad_address');
        return;
      }
      target = new PairingTarget(new GatewayConnection(origin, origin.serialized()), key, !isPrivateNetworkHost(origin.host));
    }
    const pairHost: string = target.origin().host;
    const displayName: string = this.selectedDiscovery === undefined
      ? pairHost
      : this.selectedDiscovery.deviceName;
    this.busy = true;
    this.pairingStatus = AppService.tr('pairing_in_progress');
    AppService.get().pair(target, 'DeepSeek Harness HarmonyOS', displayName).then(() => {
      this.pairInput = '';
      this.manualHost = '';
      this.selectedDiscovery = undefined;
      this.discovered = [];
      this.pairingStatus = '';
      this.view = ViewName.LIST;
      this.reloadDevices();
      this.toast(AppService.tr('paired_success'));
    }).catch((error: Object) => {
      this.pairingError = describePairingFailure(toAuthFailure(error), pairHost);
      this.pairingStatus = '';
    }).then(() => {
      this.busy = false;
    });
  }

  private openDevice(record: DeviceRecord): void {
    if (record.status === DeviceStatus.REVOKED || record.status === DeviceStatus.EXPIRED) {
      // dsh-mobile deletes a revoked device, so the last probe reports EXPIRED rather than REVOKED;
      // both mean this credential no longer works and both need a fresh pairing.
      this.toast(AppService.tr('pair_untrusted'));
      return;
    }
    if (record.deviceToken.length === 0) {
      // The local secret is gone (reinstall or signature change), not a gateway-side revocation.
      this.toast(AppService.tr('pair_credential_lost'));
      return;
    }
    this.activeDevice = record;
    this.view = ViewName.BROWSER;
  }

  private probeOnce(record: DeviceRecord): void {
    this.applyChecking(record.key);
    AppService.get().probe(record)
      .then((probe: NativeProbe) => AppService.get().applyProbeOutcome(record, probe, undefined))
      .catch((error: Object) => AppService.get().applyProbeOutcome(record, undefined, toAuthFailure(error)))
      .then(() => {
        this.devices = AppService.get().list().slice(0);
      });
  }

  private showDeviceActions(record: DeviceRecord): void {
    promptAction.showActionMenu({
      title: record.name,
      buttons: [
        { text: AppService.tr('action_probe'), color: Palette.textPrimary },
        { text: AppService.tr('copy_link'), color: Palette.textPrimary },
        { text: AppService.tr('rename'), color: Palette.textPrimary },
        { text: AppService.tr('action_delete'), color: Palette.danger }
      ]
    }).then((result: promptAction.ActionMenuSuccessResponse) => {
      if (result.index === 0) {
        this.probeOnce(record);
      } else if (result.index === 1) {
        this.copyDeviceLink(record);
      } else if (result.index === 2) {
        this.renameTarget = record;
        this.renameValue = record.name;
        this.showRenameSheet = true;
      } else if (result.index === 3) {
        this.confirmDelete(record);
      }
    }).catch((error: BusinessError) => {
      Log.warn('action menu dismissed');
    });
  }

  /**
   * Copies the origin a browser would open for this computer. The canonical origin never carries
   * page state or credentials, so the clipboard only ever receives https://host[:port]/.
   */
  private copyDeviceLink(record: DeviceRecord): void {
    try {
      const link: string = record.origin().serialized() + '/';
      const data: pasteboard.PasteData = pasteboard.createPlainTextData(link);
      pasteboard.getSystemPasteboard().setPasteData(data);
      this.toast(AppService.tr('link_copied'));
    } catch (error) {
      this.toast(AppService.tr('link_copy_failed'));
    }
  }

  private confirmDelete(record: DeviceRecord): void {
    promptAction.showDialog({
      title: AppService.tr('delete_title'),
      message: AppService.trFormat('delete_message', record.name),
      buttons: [
        { text: AppService.tr('cancel'), color: Palette.textSecondary },
        { text: AppService.tr('delete'), color: Palette.danger }
      ]
    }).then((result: promptAction.ShowDialogSuccessResponse) => {
      if (result.index === 1) {
        AppService.get().remove(record.key).then(() => {
          this.reloadDevices();
          this.toast(AppService.tr('deleted'));
        });
      }
    }).catch((error: BusinessError) => {
      Log.warn('delete dialog dismissed');
    });
  }

  /** Runs the pure protocol rules on this device and reports the outcome. */
  private showSelfCheck(): void {
    const result: SelfCheckResult = runSelfCheck();
    const title: string = result.ok() ? AppService.tr('selfcheck_passed') : AppService.tr('selfcheck_failed');
    const body: string = result.ok()
      ? AppService.trFormat('selfcheck_passed_summary', String(result.passed.length))
      : AppService.trFormat('selfcheck_failed_summary', String(result.failed.length)) + '\n' + result.failed.join('\n');
    promptAction.showDialog({
      title: title,
      message: body,
      buttons: [{ text: AppService.tr('ok'), color: Palette.accent }]
    }).catch(() => {
      Log.warn('self-check dialog dismissed');
    });
  }

  private commitRename(): void {
    const target: DeviceRecord | undefined = this.renameTarget;
    if (target === undefined) {
      return;
    }
    AppService.get().rename(target.key, this.renameValue).then(() => {
      this.showRenameSheet = false;
      this.renameTarget = undefined;
      this.reloadDevices();
    });
  }

  @Builder
  titleBlock(title: string, subtitle: string) {
    Column({ space: 4 }) {
      Text(title)
        .fontSize(24)
        .fontWeight(FontWeight.Bold)
        .fontColor(Palette.textPrimary)
      Text(subtitle)
        .fontSize(12)
        .fontColor(Palette.textSecondary)
        // Longer locales must not push the header buttons off-screen: let the block take the
        // leftover width and ellipsize the subtitle instead.
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
  }

  @Builder
  deviceCard(record: DeviceRecord) {
    Row({ space: 12 }) {
      Column({ space: 6 }) {
        Row({ space: 8 }) {
          Text(record.name)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(Palette.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(AppService.tr(record.mode === AccessMode.LAN ? 'mode_lan' : 'mode_remote'))
            .fontSize(10)
            .fontColor(Palette.accent)
            .backgroundColor(Palette.accentSoft)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(6)
        }
        .width('100%')

        Text(record.origin().serialized().replace('https://', ''))
          .fontSize(12)
          .fontColor(Palette.textMuted)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        Row({ space: 6 }) {
          Circle().width(7).height(7).fill(statusColor(record))
          Text(statusLabel(record))
            .fontSize(12)
            .fontColor(statusColor(record))
          Text(`· ${formatRelativeLocalized(record.lastConnectedAt)}`)
            .fontSize(12)
            .fontColor(Palette.textMuted)
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Text('›')
        .fontSize(22)
        .fontColor(Palette.textMuted)
    }
    .width('100%')
    .padding(16)
    .backgroundColor(Palette.surface)
    .borderRadius(16)
    .border({ width: 1, color: Palette.stroke })
    .onClick(() => this.openDevice(record))
    .gesture(LongPressGesture().onAction(() => this.showDeviceActions(record)))
  }

  @Builder
  emptyState() {
    Column({ space: 14 }) {
      Text(AppService.tr('empty_title'))
        .fontSize(17)
        .fontColor(Palette.textPrimary)
        .fontWeight(FontWeight.Medium)
      Text(AppService.tr('empty_hint'))
        .fontSize(13)
        .fontColor(Palette.textSecondary)
        .textAlign(TextAlign.Center)
        .lineHeight(20)
      Button(AppService.tr('add_device'))
        .fontSize(14)
        .height(42)
        .backgroundColor(Palette.accent)
        .fontColor(Palette.onAccent)
        .onClick(() => {
          this.pairingError = '';
          this.pairingStatus = '';
          this.view = ViewName.ADD;
        })
      Text(AppService.tr('self_check'))
        .fontSize(12)
        .fontColor(Palette.textMuted)
        .padding(6)
        .onClick(() => this.showSelfCheck())
      Text(`${AppService.tr('settings')} · ${AppService.tr('interface_language')}`)
        .fontSize(12)
        .fontColor(Palette.accent)
        .padding(6)
        .onClick(() => { this.view = ViewName.SETTINGS; })
    }
    .width('100%')
    .padding({ top: 56, bottom: 56, left: 20, right: 20 })
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  listView() {
    Column() {
      Row({ space: 12 }) {
        this.titleBlock('DSH Mobile', AppService.tr('app_subtitle'))
        Button('≡')
          .fontSize(18)
          .width(40)
          .height(40)
          .backgroundColor(Palette.surfaceRaised)
          .fontColor(Palette.textPrimary)
          .borderRadius(12)
          .onClick(() => { this.view = ViewName.SETTINGS; })
        // ASCII '+' on purpose: the full-width U+FF0B has no glyph in the device font stack on
        // HarmonyOS 7 and degrades to a tiny square, so the button looked broken on a real phone.
        Button('+')
          .fontSize(24)
          .width(40)
          .height(40)
          .backgroundColor(Palette.surfaceRaised)
          .fontColor(Palette.textPrimary)
          .borderRadius(12)
          .onClick(() => {
            this.pairingError = '';
            this.pairingStatus = '';
            this.view = ViewName.ADD;
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 18, bottom: 12 })

      Scroll() {
        Column({ space: 12 }) {
          if (this.devices.length === 0) {
            this.emptyState()
          } else {
            ForEach(this.devices, (record: DeviceRecord) => {
              this.deviceCard(record)
            }, (record: DeviceRecord) => `${record.key}:${record.status}`)
            Text(AppService.tr('list_hint'))
              .fontSize(12)
              .fontColor(Palette.textMuted)
              .margin({ top: 8 })
            Row({ space: 16 }) {
              Text(AppService.tr('settings'))
                .fontSize(12)
                .fontColor(Palette.accent)
              Text('·')
                .fontSize(12)
                .fontColor(Palette.textMuted)
              Text(AppService.tr('interface_language'))
                .fontSize(12)
                .fontColor(Palette.accent)
            }
            .padding({ top: 10, bottom: 10 })
            .onClick(() => { this.view = ViewName.SETTINGS; })
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 32 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Palette.background)
  }

  @Builder
  discoveredRow(entry: GatewayDiscovery) {
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Text(entry.deviceName)
          .fontSize(15)
          .fontColor(Palette.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${entry.origin.host}:${entry.origin.port}`)
          .fontSize(12)
          .fontColor(Palette.textMuted)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Text(this.selectedDiscovery !== undefined && this.selectedDiscovery.instanceId === entry.instanceId
        ? AppService.tr('selected') : AppService.tr('select'))
        .fontSize(11)
        .fontColor(this.selectedDiscovery !== undefined && this.selectedDiscovery.instanceId === entry.instanceId
          ? Palette.accent : Palette.textSecondary)
    }
    .width('100%')
    .padding(14)
    .backgroundColor(this.selectedDiscovery !== undefined && this.selectedDiscovery.instanceId === entry.instanceId
      ? Palette.surfaceRaised : Palette.surface)
    .borderRadius(14)
    .border({ width: 1, color: Palette.stroke })
    .onClick(() => this.selectDiscovered(entry))
  }

  @Builder
  addView() {
    Column() {
      Row({ space: 10 }) {
        Button('‹')
          .fontSize(20)
          .width(38)
          .height(38)
          .backgroundColor(Palette.surfaceRaised)
          .fontColor(Palette.textPrimary)
          .borderRadius(12)
          .onClick(() => {
            this.view = ViewName.LIST;
          })
        this.titleBlock(AppService.tr('add_device'), AppService.tr('add_subtitle'))
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 18, bottom: 12 })

      Scroll() {
        Column({ space: 18 }) {
          Column({ space: 6 }) {
            Text(AppService.tr('step1'))
              .fontSize(13)
              .fontColor(Palette.textSecondary)
            Text(AppService.tr('step1_hint'))
              .fontSize(12)
              .fontColor(Palette.textMuted)
              .lineHeight(18)
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')

          Column({ space: 10 }) {
            Text(AppService.tr('step2'))
              .fontSize(13)
              .fontColor(Palette.textSecondary)
            TextArea({ text: this.pairInput, placeholder: 'https://192.168.1.10:3443/mobile-access/pair#key=dsh2.…' })
              .height(84)
              .fontSize(12)
              .fontColor(Palette.textPrimary)
              .placeholderColor(Palette.textMuted)
              .backgroundColor(Palette.surface)
              .borderRadius(12)
              .border({ width: 1, color: Palette.stroke })
              .onChange((value: string) => {
                this.pairInput = value;
                this.pairingError = '';
              })
            Row({ space: 10 }) {
              Button(this.scanQrBusy ? AppService.tr('scan_qr_busy') : AppService.tr('scan_qr'))
                .fontSize(13)
                .height(36)
                .layoutWeight(1)
                .backgroundColor(this.scanQrBusy || this.busy ? Palette.accentSoft : Palette.accent)
                .fontColor(Palette.onAccent)
                .borderRadius(10)
                .enabled(!this.scanQrBusy && !this.busy)
                .onClick(() => this.scanPairingCode())
              // READ_PASTEBOARD is a system_basic user_grant permission a normal app cannot obtain;
              // the system PasteButton grants a temporary clipboard read after the user taps it.
              Row() {
                PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE })
                  .fontSize(13)
                  .height(36)
                  .width('100%')
                  .backgroundColor(Palette.surfaceRaised)
                  .fontColor(Palette.textPrimary)
                  .borderRadius(10)
                  .onClick((event: ClickEvent, result: PasteButtonOnClickResult) => {
                    if (result === PasteButtonOnClickResult.SUCCESS) {
                      this.readClipboard();
                    } else {
                      this.toast(AppService.tr('clip_failed'));
                    }
                  })
              }
              .layoutWeight(1)
              .height(36)
              .alignItems(VerticalAlign.Center)
            }
            .width('100%')
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')

          Column({ space: 10 }) {
            Row({ space: 8 }) {
              Text(AppService.tr('step3'))
                .fontSize(13)
                .fontColor(Palette.textSecondary)
                .layoutWeight(1)
              Button(this.scanBusy ? AppService.tr('scan_lan_busy') : AppService.tr('scan_lan'))
                .fontSize(12)
                .height(32)
                .backgroundColor(Palette.surfaceRaised)
                .fontColor(Palette.textPrimary)
                .borderRadius(10)
                .enabled(!this.scanBusy)
                .onClick(() => this.scanLan())
            }
            .width('100%')

            if (this.discovered.length > 0) {
              ForEach(this.discovered, (entry: GatewayDiscovery) => {
                this.discoveredRow(entry)
              }, (entry: GatewayDiscovery) => entry.instanceId)
            } else if (this.scanBusy) {
              Row({ space: 10 }) {
                LoadingProgress().width(18).height(18).color(Palette.accent)
                Text(AppService.tr('scanning'))
                  .fontSize(12)
                  .fontColor(Palette.textMuted)
              }
              .width('100%')
            }

            TextInput({ text: this.manualHost, placeholder: AppService.tr('manual_placeholder') })
              .height(40)
              .fontSize(13)
              .fontColor(Palette.textPrimary)
              .placeholderColor(Palette.textMuted)
              .backgroundColor(Palette.surface)
              .borderRadius(12)
              .border({ width: 1, color: Palette.stroke })
              .onChange((value: string) => {
                this.manualHost = value;
              })
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')

          if (this.pairingError.length > 0) {
            Text(this.pairingError)
              .fontSize(12)
              .fontColor(Palette.danger)
              .width('100%')
              .lineHeight(18)
          }

          if (this.pairingStatus.length > 0) {
            Row({ space: 10 }) {
              LoadingProgress().width(16).height(16).color(Palette.accent)
              Text(this.pairingStatus)
                .fontSize(12)
                .fontColor(Palette.textSecondary)
            }
            .width('100%')
          }

          Button(this.busy ? AppService.tr('pairing') : AppService.tr('start_pair'))
            .width('100%')
            .height(46)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .backgroundColor(this.busy ? Palette.accentSoft : Palette.accent)
            .fontColor(Palette.onAccent)
            .borderRadius(14)
            .enabled(!this.busy)
            .onClick(() => this.startPairing())

          Text(AppService.tr('pair_footer'))
            .fontSize(11)
            .fontColor(Palette.textMuted)
            .lineHeight(16)
            .width('100%')
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 32 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Palette.background)
  }

  @Builder
  renameSheet() {
    Column({ space: 12 }) {
      Text(AppService.tr('rename_title'))
        .fontSize(15)
        .fontColor(Palette.textPrimary)
      TextInput({ text: this.renameValue })
        .height(42)
        .fontSize(14)
        .fontColor(Palette.textPrimary)
        .backgroundColor(Palette.surface)
        .borderRadius(12)
        .onChange((value: string) => {
          this.renameValue = value;
        })
      Row({ space: 12 }) {
        Button(AppService.tr('cancel'))
          .layoutWeight(1)
          .height(40)
          .backgroundColor(Palette.surface)
          .fontColor(Palette.textSecondary)
          .onClick(() => {
            this.showRenameSheet = false;
            this.renameTarget = undefined;
          })
        Button(AppService.tr('save'))
          .layoutWeight(1)
          .height(40)
          .backgroundColor(Palette.accent)
          .fontColor(Palette.onAccent)
          .onClick(() => this.commitRename())
      }
      .width('100%')
    }
    .width('100%')
    .padding(20)
    .backgroundColor(Palette.surfaceRaised)
    .borderRadius({ topLeft: 20, topRight: 20 })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.view === ViewName.LIST) {
        this.listView()
      } else if (this.view === ViewName.ADD) {
        this.addView()
      } else if (this.view === ViewName.SETTINGS) {
        this.settingsView()
      } else if (this.view === ViewName.BROWSER && this.activeDevice !== undefined) {
        BrowserView({
          record: this.activeDevice,
          initialRoute: this.initialRoute,
          onExit: () => {
            this.view = ViewName.LIST;
            this.activeDevice = undefined;
            this.initialRoute = '';
            this.reloadDevices();
          }
        })
      }

      if (this.showRenameSheet) {
        this.renameSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Palette.background)
  }
}

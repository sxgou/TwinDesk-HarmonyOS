import { ColorMetrics, display, LengthMetrics } from '@kit.ArkUI';
import { KeyCode } from '@kit.InputKit';
import { abilityAccessCtrl, bundleManager, PermissionRequestResult, Permissions, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { connection } from '@kit.NetworkKit';
import { fileShare, picker } from '@kit.CoreFileKit';
import { unifiedDataChannel, uniformDataStruct, uniformTypeDescriptor } from '@kit.ArkData';
import { notificationManager } from '@kit.NotificationKit';
import { HostRecord, Store } from '../core/Store';
import { Inject } from '../core/Inject';
import { Log, LogListener } from '../core/Log';
import { TwinDeskClient } from '../core/TwinDeskClient';
import { FileJob, TransferRecord } from '../core/Files';
import { ClipRecord } from '../core/Clipboard';
import { DEFAULT_PORT, PROTOCOL_VERSION } from '../core/Protocol';
import { Discovery, FoundDevice } from '../core/Discovery';
import { inputMethodName, LAYOUTS } from '../core/KeyLayout';
import { LANGS, Strings } from '../core/Strings';
import {
  MODE_AUTO,
  MODE_DARK,
  MODE_EN,
  MODE_LIGHT,
  MODE_ZH,
  migrateLangMode,
  migrateThemeMode,
  resolveDark,
  resolveLang,
  themeLabelKey
} from '../core/Appearance';

interface Palette {
  bgTop: string;
  bgBottom: string;
  /** Ambient background glows: a faint accent / accent2 tint, alpha baked in. */
  glowA: string;
  glowB: string;
  surface: string;
  surfaceDeep: string;
  field: string;
  stroke: string;
  strokeSoft: string;
  strokeStrong: string;
  text: string;
  dim: string;
  muted: string;
  accent: string;
  accent2: string;
  accentSoft: string;
  onAccent: string;
  ok: string;
  okSoft: string;
  okLine: string;
  onOk: string;
  warn: string;
  bad: string;
  dangerSoft: string;
  chip: string;
  inset: string;
  button: string;
  scrim: string;
  shadow: string;
  shadowStrong: string;
  /** The Paste security button: unapproved and approved fill, plus its white label. */
  pasteOff: string;
  pasteOn: string;
  onPaste: string;
}

const DARK: Palette = {
  bgTop: '#0a0f14',
  bgBottom: '#101a24',
  glowA: '#1F5aa9ff',
  glowB: '#167ee0c2',
  surface: '#141d26',
  surfaceDeep: '#101820',
  field: '#0b1219',
  stroke: '#22303c',
  strokeSoft: '#1b2833',
  strokeStrong: '#2b3a48',
  text: '#e9f0f8',
  dim: '#93a6ba',
  // Was #5d7082: only 3.3:1 on the card surfaces, below WCAG AA for the 11 px hints it is used on.
  muted: '#7d90a3',
  accent: '#5aa9ff',
  accent2: '#7ee0c2',
  accentSoft: '#122131',
  onAccent: '#06131f',
  ok: '#3ddc97',
  okSoft: '#10241d',
  okLine: '#1d4136',
  onOk: '#04150c',
  warn: '#f7bf4f',
  bad: '#ff6b6b',
  dangerSoft: '#2a1b20',
  chip: '#15202b',
  inset: '#0e1720',
  button: '#1a2531',
  scrim: '#B8000000',
  shadow: '#66000000',
  shadowStrong: '#99000000',
  pasteOff: '#9A3412',
  pasteOn: '#0e7a52',
  onPaste: '#ffffff',
};

const LIGHT: Palette = {
  bgTop: '#f6f8fc',
  bgBottom: '#e8eef7',
  glowA: '#142559d6',
  glowB: '#100a7d63',
  surface: '#ffffff',
  surfaceDeep: '#f2f6fb',
  field: '#ffffff',
  stroke: '#dde5ee',
  strokeSoft: '#e9eff6',
  strokeStrong: '#c6d2e0',
  text: '#101a24',
  dim: '#46586b',
  // Was #7b8da0: 3.4:1 on white. Every foreground below was checked against the background it is
  // drawn on (card, inset, chip, okSoft/dangerSoft/accentSoft, the Paste button) for >= 4.5:1.
  muted: '#58697c',
  accent: '#2559d6',
  accent2: '#0a7d63',
  accentSoft: '#e8f0ff',
  onAccent: '#ffffff',
  ok: '#0a6b46',
  okSoft: '#e7f8f0',
  okLine: '#b9e6d3',
  onOk: '#ffffff',
  warn: '#965900',
  bad: '#b32b2b',
  dangerSoft: '#fdeceb',
  chip: '#f1f5fa',
  inset: '#f5f8fc',
  button: '#eef3f9',
  scrim: '#66000000',
  shadow: '#1F000000',
  shadowStrong: '#33000000',
  pasteOff: '#9A3412',
  pasteOn: '#0a6340',
  onPaste: '#ffffff',
};

/** How many log lines the details dialog shows. */
const LOG_VIEW_LINES: number = 40;

/** An address field split into the host to dial and an optional port typed with it. */
class HostPort {
  host: string = '';
  port: string = '';
}

const IPV4 = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/;
// Underscores are allowed: NetBIOS/Windows names carry them, and a wrong accept only costs a
// readable connect error, while a wrong refusal blocks a host that is actually there.
const HOSTNAME = /^[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?(\.[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?)*$/;
const IPV6 = /^[0-9A-Fa-f:]+$/;

/**
 * Takes what people actually paste — `192.168.1.20`, `https://192.168.1.20/`,
 * `192.168.1.20:47801`, `mac.local` — and returns the host plus a port typed with it.
 */
function splitHostPort(raw: string): HostPort {
  let text = raw.trim();
  const lower = text.toLowerCase();
  for (const scheme of ['https://', 'http://', 'wss://', 'ws://']) {
    if (lower.startsWith(scheme)) {
      text = text.substring(scheme.length);
      break;
    }
  }
  const slash = text.indexOf('/');
  if (slash >= 0) {
    text = text.substring(0, slash);
  }
  text = text.trim();
  const out = new HostPort();
  const colon = text.indexOf(':');
  // Exactly one colon with digits after it is `host:port`; more than one is an IPv6 literal.
  if (colon > 0 && colon === text.lastIndexOf(':')) {
    const after = text.substring(colon + 1);
    if (after.length > 0 && /^\d+$/.test(after)) {
      out.host = text.substring(0, colon);
      out.port = after;
      return out;
    }
  }
  out.host = text;
  return out;
}

/** IPv4, IPv6 or a host name; enough to catch a URL or an empty selection before dialling. */
function isPlausibleHost(host: string): boolean {
  if (host.length === 0 || host.length > 253) {
    return false;
  }
  const v4 = IPV4.exec(host);
  if (v4 !== null) {
    for (let i = 1; i <= 4; i++) {
      if (parseInt(v4[i], 10) > 255) {
        return false;
      }
    }
    return true;
  }
  if (host.indexOf(':') >= 0) {
    return IPV6.test(host) && host.length > 2;
  }
  return HOSTNAME.test(host);
}

/**
 * The fast-moving half of a send (bar, bytes, speed), driven by the live job itself: @ObjectLink
 * repaints it in place, so the row around it is not rebuilt while a file streams and the hover
 * and clicks of the row's links keep working. The colours are set once per state change.
 */
@Component
struct JobProgressView {
  @ObjectLink job: FileJob;
  barColor: string = '#252525';
  trackColor: string = '#333333';
  textColor: string = '#888888';
  noteColor: string = '#888888';

  build() {
    Column({ space: 6 }) {
      Progress({ value: this.jobPercent(), total: 100, type: ProgressType.Linear })
        .width('100%')
        .color(this.barColor)
        .backgroundColor(this.trackColor)

      Row() {
        Text(this.formatBytes(this.job.sent) + ' / ' + this.formatBytes(this.job.size) +
          (this.job.state === 'sending' && this.job.speed > 0 ?
            ' · ' + this.formatSpeed(this.job.speed) : ''))
          .fontSize(10)
          .fontColor(this.textColor)
          .fontFamily('monospace')
        if (this.job.note.length > 0) {
          Blank()
          Text(this.job.note)
            .fontSize(10)
            .fontColor(this.noteColor)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .textAlign(TextAlign.End)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
  }

  private jobPercent(): number {
    if (this.job.state === 'done') {
      return 100;
    }
    if (this.job.size <= 0) {
      return 0;
    }
    return Math.min(99, Math.floor(this.job.sent * 100 / this.job.size));
  }

  private formatBytes(bytes: number): string {
    if (bytes < 1024) {
      return bytes + ' B';
    }
    if (bytes < 1024 * 1024) {
      return (bytes / 1024).toFixed(1) + ' KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return (bytes / (1024 * 1024)).toFixed(1) + ' MB';
    }
    return (bytes / (1024 * 1024 * 1024)).toFixed(2) + ' GB';
  }

  private formatSpeed(bytesPerSec: number): string {
    if (bytesPerSec < 1024) {
      return Math.round(bytesPerSec) + ' B/s';
    }
    if (bytesPerSec < 1024 * 1024) {
      return (bytesPerSec / 1024).toFixed(0) + ' KB/s';
    }
    return (bytesPerSec / (1024 * 1024)).toFixed(1) + ' MB/s';
  }
}

@Entry
@Component
struct Index {
  @State status: string = 'idle';
  @State message: string = '';
  @State notice: string = '';
  @State address: string = '';
  @State port: string = '';
  /** This PC's IPv4 on the default network; '' while it is not attached to one. */
  @State localIp: string = '';
  @State code: string = '';
  @State showCode: boolean = false;
  @State injection: number = -1;
  @State accept: boolean = true;
  @State speed: number = 1;
  @State wheelSpeed: number = 1;
  @State invertScroll: boolean = false;
  @State where: string = 'home';
  @State paired: boolean = false;
  @State hostName: string = '';
  @State hostFp: string = '';
  @State displayText: string = '';
  /** 'auto' follows the system colour mode; 'light' / 'dark' are explicit choices. */
  @State themeMode: string = MODE_AUTO;
  /** 'auto' follows the system language; 'en' / 'zh' are explicit choices. */
  @State langMode: string = MODE_AUTO;
  /** Published by EntryAbility, refreshed through onConfigurationUpdate. */
  @StorageProp('systemDark') systemDark: boolean = false;
  @StorageProp('systemLanguage') systemLanguage: string = '';
  @State locked: boolean = false;
  @State rtt: number = -1;
  @State retryAttempt: number = 0;
  @State retryDelay: number = 0;
  @State autoConnect: boolean = true;
  @State showDetails: boolean = false;
  @State lastError: string = '';
  /** A Connect press is waiting for the injection grant. */
  @State pendingConnect: boolean = false;
  @State nearby: FoundDevice[] = [];
  @State keyboardLayout: string = 'us';
  @State clipboard: boolean = false;
  /** Last clipboard event, shown under the switch. */
  @State clipNote: string = '';
  /** The Mac's last clip.policy: false when its Clipboard switch or Receive is off. */
  @State macClipboard: boolean = true;
  /** The persistent clipboard-read permission is granted for this run. */
  @State clipPersistent: boolean = false;
  /** The paired host's card shows the address form again (a re-pair was asked for). */
  @State showPairForm: boolean = false;
  /** The sidebar's page: 'overview' (the default), 'connect', 'mouse', 'clipboard', 'files' or 'general'. */
  @State page: string = 'overview';
  /** The Mac's input method language while it is typing (k.kd `im`); '' when none. */
  @State imLang: string = '';
  /** The details dialog's activity log is open. */
  @State showLog: boolean = false;
  @State logLines: string[] = [];
  /** The sends in flight, shown with their progress in the send card. */
  @State fileJobs: FileJob[] = [];
  /** The transfer history, refreshed through FileTransfer.onChange. */
  @State records: TransferRecord[] = [];
  /** The clipboard history, refreshed through ClipboardSync.onRecords. */
  @State clipRecords: ClipRecord[] = [];
  /** The Overview clipboard card's height in vp; the send card stretches to at least this so the two panels line up. */
  @State clipCardHeight: number = 0;
  /** Where received files go right now: 'custom' (a picker folder) or 'download', plus its name. */
  @State receiveMode: string = 'download';
  @State receiveName: string = '';
  /** The General page's fields. */
  @State deviceName: string = '';
  @State versionName: string = '';
  /** The records limit as typed in the General page, validated on save. */
  @State historyLimitText: string = '';
  /** The records limit as a number, so the stepper buttons know where they stand. */
  @State historyLimit: number = 20;
  /** The clipboard and transfer histories are wiped when the app quits. */
  @State clearOnExit: boolean = false;
  /** The transfer history's direction filter: 'all', 'in' or 'out'. */
  @State recordsFilter: string = 'all';
  /** A file from the Mac is waiting for the user's yes or no ('ask before receiving'). */
  @State showAsk: boolean = false;
  @State askId: string = '';
  @State askName: string = '';
  @State askSize: number = 0;
  /** The full-text dialog over the clipboard history. */
  @State showClipPreview: boolean = false;
  @State clipPreview: string = '';
  /** Files are being dragged over the send card. */
  @State dragOver: boolean = false;
  /** Transfers yield to the mouse (on) or favour throughput (off). */
  @State mouseFirst: boolean = true;
  /** How many files may travel to the Mac at once (1–10). */
  @State sendLimit: number = 2;
  /** The stepper's editable text, kept in sync with sendLimit. */
  @State sendLimitText: string = '2';
  /** The Mac's offers are confirmed before a download starts. */
  @State askIncoming: boolean = false;
  /** A once-a-second tick, so the uptime and the relative times stay honest. */
  @State clock: number = 0;

  private client: TwinDeskClient | null = null;
  private authTimer: number = -1;
  /** The receive notifications' id counter, so each publish replaces none. */
  private notifId: number = 0;
  private density: number = 1;
  private displayListener: (id: number) => void = (id: number) => {
    this.refreshDisplay();
  };
  private askedAuthorization: boolean = false;
  /** One-shot: the first onPageShow of this page, where "Connect on launch" is decided. */
  private launchAutoConnect: boolean = true;
  private authAskedAt: number = 0;
  private discovery: Discovery | null = null;
  /** Appends live log lines while the details dialog has its log open. */
  private logListener: LogListener = (line: string) => {
    if (!this.showLog) {
      return;
    }
    const next: string[] = this.logLines.concat([line]);
    while (next.length > LOG_VIEW_LINES) {
      next.shift();
    }
    this.logLines = next;
  };

  aboutToAppear(): void {
    const host = Store.host();
    if (host !== null) {
      this.applyHost(host);
    }
    this.loadAppearance();
    this.loadLocalIp();
    this.autoConnect = Store.bool('autoConnect', true);
    this.accept = Store.bool('acceptInput', true);
    this.speed = Store.number('speed', 1);
    this.wheelSpeed = Store.number('wheelSpeed', 1);
    this.invertScroll = Store.bool('invertScroll', false);
    this.keyboardLayout = Store.text('keyboardLayout', 'us');
    this.clipboard = Store.bool('clipboard', false);

    const client = new TwinDeskClient({
      onStatus: (state: string, text: string) => {
        this.status = state;
        this.message = text;
        this.notice = '';
        if (state === 'offline') {
          this.lastError = text;
          this.rtt = -1;
        } else {
          this.retryAttempt = 0;
          this.retryDelay = 0;
        }
        if (state === 'offline' || state === 'idle') {
          this.showCode = false;
        }
        if (state === 'idle') {
          this.locked = false;
        }
        if (state === 'idle' || state === 'offline') {
          this.imLang = '';
          this.clipNote = '';
          this.macClipboard = true;
        }
        if (state === 'online') {
          this.pendingConnect = false;
        }
      },
      onPairCode: (value: string) => {
        this.code = value;
        this.showCode = true;
        this.focusIn('pairCancel');
      },
      onPaired: (record: HostRecord) => {
        this.applyHost(record);
        this.showCode = false;
        this.toast(this.t('toast.paired', [record.name]));
      },
      onForgotten: () => {
        this.paired = false;
        this.hostName = '';
        this.hostFp = '';
        this.showCode = false;
      },
      onWhere: (place: string) => {
        this.where = place;
        if (place !== 'driven') {
          this.imLang = '';
        }
      },
      onLock: (on: boolean) => {
        this.locked = on;
      },
      onRtt: (ms: number) => {
        this.rtt = ms;
      },
      onRetry: (attempt: number, delayMs: number) => {
        this.retryAttempt = attempt;
        this.retryDelay = delayMs;
      },
      onNeedAuthorization: () => {
        this.askAuthorizationAgain();
      },
      onInputMethod: (im: string) => {
        this.imLang = im;
      }
    });
    this.client = client;
    client.setAcceptInput(this.accept);
    client.driven.speed = this.speed;
    client.driven.wheelSpeed = this.wheelSpeed;
    client.driven.invertScroll = this.invertScroll;
    client.driven.setKeyboardLayout(this.keyboardLayout);
    client.clipboard.enabled = this.clipboard;
    client.clipboard.onEvent = (kind: string, detail: string) => {
      if (kind === 'policy') {
        this.macClipboard = detail !== 'off';
      } else if (kind === 'received') {
        this.clipNote = this.t('clipboard.received', [detail]);
      } else if (kind === 'sent') {
        this.clipNote = this.t('clipboard.sent');
      } else if (kind === 'manual') {
        // The persistent grant dropped (its setting changed): ask for it again, which re-arms
        // silently or leaves the card showing the not-allowed state.
        this.requestClipboardPermission();
      } else {
        this.clipNote = this.t('clipboard.error', [detail]);
      }
    };
    client.clipboard.onRecords = () => {
      this.clipRecords = client.clipboard.records.slice();
    };
    this.clipRecords = client.clipboard.records.slice();
    client.files.onEvent = (kind: string, name: string, size: number, detail: string) => {
      if (kind === 'received') {
        this.notifyReceived(name, size, detail);
      } else if (kind === 'sent') {
        this.toast(this.t('files.sentNotify', [name]));
      } else if (kind === 'ask') {
        this.askId = detail;
        this.askName = name;
        this.askSize = size;
        this.showAsk = true;
      } else if (kind === 'askTimeout') {
        // The offer expired or the link died while the dialog was up.
        if (this.askId === detail) {
          this.showAsk = false;
        }
      }
    };
    client.files.onChange = () => {
      this.fileJobs = client.files.jobs.slice();
      this.records = client.files.history.slice();
    };
    // The persisted folder grant must be woken up before the folder is of any use. A folder
    // that cannot be activated (never persisted, revoked, removed) is dropped right away,
    // and files fall back to Downloads/TwinDesk.
    this.activateReceivePermission().then((active: boolean) => {
      if (Store.text('receiveDirUri', '').length > 0 && !active) {
        Store.clear('receiveDirUri');
        Store.clear('receiveDirName');
        Log.add('The chosen receive folder is no longer accessible; back to Downloads');
        this.toast(this.t('files.locationLost'));
      }
      this.refreshReceiveLocation();
      client.files.scan();
      this.requestDownloadPermission();
    });
    this.ensureNotifications();

    this.deviceName = Store.deviceName();
    this.versionName = this.readVersion();
    this.historyLimitText = Store.number('historyLimit', 20).toString();
    this.historyLimit = parseInt(this.historyLimitText, 10);
    this.clearOnExit = Store.bool('clearHistoryOnExit', false);
    this.askIncoming = Store.bool('askBeforeReceive', false);
    this.mouseFirst = Store.text('transferPriority', 'smooth') !== 'fast';
    const storedSendLimit = Store.number('maxParallelSends', 2);
    this.sendLimit = storedSendLimit >= 1 && storedSendLimit <= 10 ? storedSendLimit : 2;
    this.sendLimitText = this.sendLimit.toString();

    this.refreshDisplay();
    this.refreshAuth();
    display.on('change', this.displayListener);
    Log.subscribe(this.logListener);
    this.startDiscovery();

    // Keep the grant state honest for the whole run: the system can drop it (another app takes
    // it over, the user revokes it), and the chip must follow.
    this.authTimer = setInterval(() => {
      this.refreshAuth();
      // A once-a-second state tick: the uptime chip and the relative record times follow it.
      this.clock = Date.now();
    }, 1000);

    // Only auto-connect when the grant is already there; otherwise the user connects by hand,
    // which asks for it again.
    if (this.paired && this.autoConnect && this.injection === 2) {
      client.connect();
    }
  }

  aboutToDisappear(): void {
    display.off('change', this.displayListener);
    Log.unsubscribe(this.logListener);
    this.showLog = false;
    this.logLines = [];
    if (this.discovery !== null) {
      this.discovery.stop();
      this.discovery = null;
    }
    if (this.authTimer >= 0) {
      clearInterval(this.authTimer);
      this.authTimer = -1;
    }
    const client = this.client;
    if (client !== null) {
      client.disconnect();
      this.client = null;
    }
  }

  onPageShow(): void {
    this.refreshDisplay();
    this.refreshAuth();
    this.startDiscovery();
    this.loadLocalIp();
    // "Connect on launch" cannot fire in aboutToAppear: HarmonyOS clears the injection grant when
    // the app exits, so the condition there is false on every fresh launch and only the click path
    // ever asked for the grant. Remember the intent once, and let the grant poll start the session
    // as soon as the dialog is allowed. Later shows (back from the background, or after a manual
    // Disconnect) do not reconnect on their own.
    if (this.launchAutoConnect) {
      this.launchAutoConnect = false;
      if (this.paired && this.autoConnect && this.injection !== 2) {
        this.pendingConnect = true;
      }
    }
    // HarmonyOS clears the injection grant when the app exits, so ask once when the page appears.
    this.ensureAuthorization(false);
    // The clipboard-read permission is persistent, but the switch may have been left on from a
    // previous run: ask again so the watcher arms itself without a Paste click.
    if (this.clipboard) {
      this.requestClipboardPermission();
    }
  }

  onBackPress(): boolean {
    if (this.showCode) {
      this.cancelPair();
      return true;
    }
    if (this.showDetails) {
      this.closeDetails();
      return true;
    }
    if (this.page !== 'overview') {
      this.page = 'overview';
      return true;
    }
    return false;
  }

  // ---- client plumbing ----

  private t(key: string, args?: string[]): string {
    return Strings.get(this.effectiveLang(), key, args);
  }

  /**
   * The theme in force: an explicit choice wins, otherwise the system's. Published by
   * EntryAbility through AppStorage, so a system change repaints without restarting.
   */
  private effectiveDark(): boolean {
    return resolveDark(this.themeMode, this.systemDark);
  }

  /** The UI language in force; an unknown system language reads as English. */
  private effectiveLang(): string {
    return resolveLang(this.langMode, this.systemLanguage);
  }

  /**
   * Loads the Appearance choices. A theme or language that was never stored means "follow the
   * system"; the pre-0.9.8 keys are migrated once and then dropped.
   */
  private loadAppearance(): void {
    this.themeMode = migrateThemeMode(Store.text('themeMode', ''), Store.has('darkMode'),
      Store.bool('darkMode', false));
    this.langMode = migrateLangMode(Store.text('languageMode', ''), Store.has('language'),
      Store.text('language', ''));
    // The old keys are not read again; dropping them keeps a later downgrade from resurrecting them.
    Store.clear('darkMode');
    Store.clear('language');
  }

  private startDiscovery(): void {
    if (this.discovery === null) {
      this.discovery = new Discovery(Store.deviceId(), (list: FoundDevice[]) => {
        this.nearby = list;
      });
    }
    this.discovery.start();
  }

  private refreshDiscovery(): void {
    if (this.discovery !== null) {
      this.discovery.refresh();
    }
  }

  private useDevice(device: FoundDevice): void {
    this.address = device.address;
    this.port = device.port.toString();
    this.startPair();
  }

  /**
   * Reads this PC's IPv4 from the default network, for the "this PC's IP" row. Link-local and
   * loopback addresses are skipped; no network means the row shows the "not attached" wording.
   */
  private loadLocalIp(): void {
    connection.getDefaultNet().then((net: connection.NetHandle) => {
      try {
        connection.getConnectionProperties(net)
          .then((props: connection.ConnectionProperties) => {
            for (const link of props.linkAddresses) {
              const addr = link.address.address;
              if (addr.indexOf(':') >= 0 || addr.indexOf('127.') === 0 || addr.indexOf('169.254.') === 0) {
                continue;
              }
              this.localIp = addr;
              return;
            }
            this.localIp = '';
          })
          .catch(() => {
            this.localIp = '';
          });
      } catch (err) {
        this.localIp = '';
      }
    }).catch(() => {
      this.localIp = '';
    });
  }

  private setThemeMode(mode: string): void {
    this.themeMode = mode;
    Store.setText('themeMode', mode);
  }

  private setLangMode(mode: string): void {
    this.langMode = mode;
    Store.setText('languageMode', mode);
  }

  /** Language names stay in their own script; only "follow the system" is translated. */
  private langLabel(mode: string): string {
    if (mode === MODE_AUTO) {
      return this.t('appearance.auto');
    }
    for (const option of LANGS) {
      if (option.id === mode) {
        return option.label;
      }
    }
    return mode;
  }

  private setKeyboardLayout(id: string): void {
    this.keyboardLayout = id;
    Store.setText('keyboardLayout', id);
    const client = this.client;
    if (client !== null) {
      client.driven.setKeyboardLayout(id);
    }
  }

  private layoutOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    for (const option of LAYOUTS) {
      const entry: SelectOption = { value: this.t('layout.' + option.id) };
      out.push(entry);
    }
    return out;
  }

  private layoutIndex(): number {
    for (let i = 0; i < LAYOUTS.length; i++) {
      if (LAYOUTS[i].id === this.keyboardLayout) {
        return i;
      }
    }
    return 0;
  }

  private layoutLabel(): string {
    return this.t('layout.' + LAYOUTS[this.layoutIndex()].id);
  }

  private setClipboard(on: boolean): void {
    this.clipboard = on;
    Store.setBool('clipboard', on);
    const client = this.client;
    if (client !== null) {
      client.clipboard.setEnabled(on);
    }
    if (!on) {
      // Off: the watcher is already gone and no clipboard read happens. The system grant itself
      // cannot be revoked by the app — only from the system's Settings.
      this.clipNote = '';
      this.clipPersistent = false;
      if (client !== null) {
        client.clipboard.setPersistent(false);
      }
      return;
    }
    this.requestClipboardPermission();
  }

  /**
   * Asks the system for the persistent clipboard-read permission. On a PC/2in1 the system grants
   * it silently and remembers the choice (设置 > 隐私与安全); elsewhere the request fails without a
   * dialog and the Paste control stays the way in.
   */
  private requestClipboardPermission(): void {
    const client = this.client;
    if (client === null) {
      return;
    }
    const host = Store.context;
    if (host === null) {
      return;
    }
    const atManager = abilityAccessCtrl.createAtManager();
    const permissions: Array<Permissions> = ['ohos.permission.READ_PASTEBOARD'];
    atManager.requestPermissionsFromUser(host, permissions)
      .then((result: PermissionRequestResult) => {
        const granted = result.authResults.length > 0 && result.authResults[0] === 0;
        this.clipPersistent = granted;
        client.clipboard.setPersistent(granted);
        if (!granted) {
          Log.add('The persistent clipboard-read permission was not granted');
        }
      })
      .catch((err: BusinessError) => {
        // Not available here (a non-PC device, or the profile lacks the ACL entry): the Paste
        // control remains the fallback.
        this.clipPersistent = false;
        client.clipboard.setPersistent(false);
        Log.add('Could not request the clipboard permission: ' + err.message);
      });
  }

  /**
   * Asks for the download-directory permission so received files land in Downloads/TwinDesk
   * instead of the app's own storage. Granted once, the system remembers it.
   */
  private requestDownloadPermission(): void {
    const host = Store.context;
    const client = this.client;
    if (host === null || client === null) {
      return;
    }
    const atManager = abilityAccessCtrl.createAtManager();
    const permissions: Array<Permissions> = ['ohos.permission.READ_WRITE_DOWNLOAD_DIRECTORY'];
    atManager.requestPermissionsFromUser(host, permissions)
      .then((result: PermissionRequestResult) => {
        const granted = result.authResults.length > 0 && result.authResults[0] === 0;
        if (granted) {
          client.files.ensureDir();
          client.files.scan();
        } else {
          Log.add('The download-directory permission was not granted; received files stay in the app');
        }
      })
      .catch((err: BusinessError) => {
        Log.add('Could not request the download-directory permission: ' + err.message);
      });
  }

  /**
   * Asks once for the notification permission so a finished receive is announced even when
   * this window sits behind others. A refusal is remembered by the system; nothing re-asks.
   */
  private ensureNotifications(): void {
    notificationManager.isNotificationEnabled().then((enabled: boolean) => {
      if (enabled) {
        return;
      }
      const context = Store.context;
      if (context === null) {
        return;
      }
      notificationManager.requestEnableNotification(context).catch((err: BusinessError) => {
        Log.add('Could not ask for the notification permission: ' + err.message);
      });
    }).catch((err: BusinessError) => {
      Log.add('Could not check the notification permission: ' + err.message);
    });
  }

  /** Reads where received files go right now out of the transfer core. */
  private refreshReceiveLocation(): void {
    const client = this.client;
    if (client === null) {
      return;
    }
    this.receiveMode = client.files.locationMode();
    this.receiveName = Store.text('receiveDirName', '');
  }

  /** The label of where received files go right now, for the location row. */
  private receiveLocationLabel(): string {
    if (this.receiveMode === 'custom') {
      return this.receiveName.length > 0 ? this.receiveName : this.t('files.location');
    }
    return this.t('files.locationDefault');
  }

  /** The display label of the folder a received file actually landed in, from its raw path. */
  private dirLabelFor(path: string): string {
    const client = this.client;
    if (client !== null) {
      const download = client.files.downloadDirPath();
      if (download.length > 0 && path.indexOf(download) === 0) {
        return this.t('files.locationDefault');
      }
    }
    if (this.receiveName.length > 0) {
      return this.receiveName;
    }
    return this.t('files.locationDefault');
  }

  /** The picker URI's last segment: `…/Shared%20Folder` becomes `Shared Folder`. */
  private folderDisplayName(uri: string): string {
    const noQuery = uri.split('?')[0];
    const last = noQuery.substring(noQuery.lastIndexOf('/') + 1);
    try {
      return decodeURIComponent(last);
    } catch (err) {
      return last;
    }
  }

  /** Opens the folder picker and remembers the chosen folder as the receive location. */
  private pickReceiveDir(): void {
    try {
      const documentPicker = new picker.DocumentViewPicker();
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      options.selectMode = picker.DocumentSelectMode.FOLDER;
      documentPicker.select(options).then((uris: string[]) => {
        if (uris.length === 0) {
          return;
        }
        Log.add('Receive folder picked: ' + uris[0]);
        Store.setText('receiveDirUri', uris[0]);
        Store.setText('receiveDirName', this.folderDisplayName(uris[0]));
        this.persistReceivePermission(uris[0]);
        this.refreshReceiveLocation();
      }).catch((err: BusinessError) => {
        this.toast(this.t('files.pickFailed', [err.message]));
      });
    } catch (err) {
      this.toast(this.t('files.pickFailed', [(err as Error).message]));
    }
  }

  /**
   * The picker's grant on the chosen folder is temporary — it expires as soon as the app
   * goes to the background, which is exactly when a transfer can arrive. Persisting it
   * (while the temporary grant is fresh) makes the folder reachable for good.
   */
  private persistReceivePermission(uri: string): void {
    const policy: fileShare.PolicyInfo = {
      uri: uri,
      operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
    };
    const policies: fileShare.PolicyInfo[] = [policy];
    fileShare.persistPermission(policies).then(() => {
      Log.add('The receive folder grant is persistent now');
    }).catch((err: BusinessError) => {
      Log.add('Could not persist the receive folder grant: ' + err.message);
    });
  }

  /**
   * A persisted grant is inert until it is activated, once per launch. The outcome tells
   * the caller whether the saved folder can be used at all this run.
   */
  private activateReceivePermission(): Promise<boolean> {
    const uri = Store.text('receiveDirUri', '');
    if (uri.length === 0) {
      return Promise.resolve(false);
    }
    const policy: fileShare.PolicyInfo = {
      uri: uri,
      operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
    };
    const policies: fileShare.PolicyInfo[] = [policy];
    return fileShare.activatePermission(policies).then(() => {
      Log.add('The receive folder grant is active');
      return true;
    }).catch((err: BusinessError) => {
      Log.add('Could not activate the receive folder grant: ' + err.message);
      return false;
    });
  }

  /** Back to the default: the TwinDesk folder in Downloads, and the grant is given back. */
  private resetReceiveDir(): void {
    const uri = Store.text('receiveDirUri', '');
    if (uri.length > 0) {
      const policy: fileShare.PolicyInfo = {
        uri: uri,
        operationMode: fileShare.OperationMode.READ_MODE | fileShare.OperationMode.WRITE_MODE
      };
      const policies: fileShare.PolicyInfo[] = [policy];
      fileShare.revokePermission(policies).catch((err: BusinessError) => {
        Log.add('Could not revoke the receive folder grant: ' + err.message);
      });
    }
    Store.clear('receiveDirUri');
    Store.clear('receiveDirName');
    this.receiveName = '';
    this.refreshReceiveLocation();
  }

  /**
   * A finished incoming file: an in-app toast plus a system notification (when enabled),
   * because this window may sit behind others while the transfer runs.
   */
  private notifyReceived(name: string, size: number, path: string): void {
    const sizeText = this.formatBytes(size);
    this.toast(this.t('notif.received.text', [name]) + ' · ' + sizeText);
    this.notifId++;
    const request: notificationManager.NotificationRequest = {
      id: this.notifId,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: this.t('notif.received.title'),
          text: name + ' · ' + sizeText,
          additionalText: this.t('files.savedTo', [this.dirLabelFor(path)])
        }
      }
    };
    try {
      notificationManager.publish(request).catch((err: BusinessError) => {
        Log.add('Could not publish the receive notification: ' + err.message);
      });
    } catch (err) {
      Log.add('Could not publish the receive notification: ' + (err as Error).message);
    }
  }

  private palette(): Palette {
    return this.effectiveDark() ? DARK : LIGHT;
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: 2000 });
    } catch (err) {
      Log.add(message);
    }
  }

  /** The About card's version, straight from the bundle so it cannot drift. */
  private readVersion(): string {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      return info.versionName;
    } catch (err) {
      return '';
    }
  }

  /** Keeps the General page's name field honest: an empty name falls back to the device's. */
  private saveDeviceName(): void {
    const trimmed = this.deviceName.trim();
    if (trimmed.length > 0 && trimmed !== Store.deviceName()) {
      Store.setText('deviceName', trimmed);
      this.deviceName = trimmed;
      return;
    }
    this.deviceName = Store.deviceName();
  }

  /** Applies a records limit to both histories. */
  private setHistoryLimit(n: number): void {
    const clamped = Math.min(10000, Math.max(1, n));
    this.historyLimit = clamped;
    this.historyLimitText = clamped.toString();
    Store.setNumber('historyLimit', clamped);
    const client = this.client;
    if (client !== null) {
      client.files.applyHistoryLimit();
      client.clipboard.applyLimit();
    }
  }

  /** Applies the typed records limit; anything invalid keeps the current limit. */
  private saveHistoryLimit(): void {
    const parsed = parseInt(this.historyLimitText, 10);
    if (isNaN(parsed) || parsed < 1) {
      this.historyLimitText = this.historyLimit.toString();
      return;
    }
    this.setHistoryLimit(parsed);
  }

  /** The stepper buttons: one step up or down, holding at 1 and 10000. */
  private stepHistoryLimit(delta: number): void {
    this.setHistoryLimit(this.historyLimit + delta);
  }

  /** Opens the file picker and offers whatever was picked to the Mac. */
  private pickAndSend(): void {
    const client = this.client;
    if (client === null || this.status !== 'online') {
      return;
    }
    try {
      const documentPicker = new picker.DocumentViewPicker();
      documentPicker.select().then((uris: string[]) => {
        if (uris.length > 0) {
          client.files.sendUris(uris);
        }
      }).catch((err: BusinessError) => {
        this.toast(this.t('files.pickFailed', [err.message]));
      });
    } catch (err) {
      this.toast(this.t('files.pickFailed', [(err as Error).message]));
    }
  }

  /**
   * Opens the system file manager at the folder holding a received file: the manager's
   * MainAbility takes the folder as the `fileUri` want parameter (its own log names it)
   * next to the `filemanager://openDirectory` deep link.
   */
  private viewInFolder(rec: TransferRecord): void {
    const uri = rec.path.split('?')[0];
    let folder = uri.substring(0, uri.lastIndexOf('/'));
    if (folder.indexOf('file://docs') !== 0) {
      // A Downloads landing is a real path; the file manager wants the URI form.
      folder = 'file://docs' + folder;
    }
    this.openFolderInFm(folder);
  }

  private formatBytes(bytes: number): string {
    if (bytes < 1024) {
      return bytes + ' B';
    }
    if (bytes < 1024 * 1024) {
      return (bytes / 1024).toFixed(1) + ' KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return (bytes / (1024 * 1024)).toFixed(1) + ' MB';
    }
    return (bytes / (1024 * 1024 * 1024)).toFixed(2) + ' GB';
  }

  private jobStateColor(state: string): string {
    if (state === 'done') {
      return this.palette().ok;
    }
    if (state === 'refused') {
      return this.palette().warn;
    }
    if (state === 'error') {
      return this.palette().bad;
    }
    if (state === 'cancelled') {
      return this.palette().muted;
    }
    if (state === 'queued') {
      return this.palette().muted;
    }
    return this.palette().accent;
  }

  /** True while a job can still be stopped: it is queued, waiting, streaming or finishing. */
  private jobCancellable(job: FileJob): boolean {
    return job.state === 'queued' || job.state === 'offering' ||
      job.state === 'sending' || job.state === 'ending';
  }

  private cancelJob(job: FileJob): void {
    const client = this.client;
    if (client !== null) {
      client.files.cancelJob(job.id);
    }
  }

  private clearHistory(): void {
    const client = this.client;
    if (client !== null) {
      client.files.clearHistory();
    }
  }

  /** The small line under a record's name: where the item went, like "鸿蒙PC → Mac电脑". */
  private dirCaption(rec: TransferRecord): string {
    return this.directionCaption(rec.dir, rec.peer);
  }

  private directionCaption(dir: string, peer: string): string {
    const me = this.deviceName.trim().length > 0 ? this.deviceName.trim() : Store.deviceName();
    const other = peer.length > 0 ? peer : 'Mac';
    return dir === 'out' ? me + ' → ' + other : other + ' → ' + me;
  }

  private copyClipRecord(rec: ClipRecord): void {
    const client = this.client;
    if (client !== null && client.clipboard.copyRecord(rec.text)) {
      this.toast(this.t('clipboard.copied'));
    }
  }

  private clearClipRecords(): void {
    const client = this.client;
    if (client !== null) {
      client.clipboard.clearRecords();
    }
  }

  /** Shows one clipboard record in full, in the dialog over the history. */
  private openClipPreview(rec: ClipRecord): void {
    this.clipPreview = rec.text;
    this.showClipPreview = true;
  }

  private deleteClipRecord(rec: ClipRecord): void {
    const client = this.client;
    if (client !== null) {
      client.clipboard.deleteRecord(rec);
    }
  }

  private toggleClipPin(rec: ClipRecord): void {
    const client = this.client;
    if (client !== null) {
      client.clipboard.setPinned(rec, !rec.pinned);
    }
  }

  private deleteFileRecord(rec: TransferRecord): void {
    const client = this.client;
    if (client !== null) {
      client.files.deleteRecord(rec);
    }
  }

  /** The user answered the 'receive this file?' dialog. */
  private answerAsk(accept: boolean): void {
    this.showAsk = false;
    const client = this.client;
    if (client !== null) {
      client.files.answerIncoming(this.askId, accept);
    }
  }

  /** The records the history card shows after the direction filter. */
  private filteredRecords(): TransferRecord[] {
    if (this.recordsFilter === 'all') {
      return this.records;
    }
    return this.records.filter((rec: TransferRecord): boolean => rec.dir === this.recordsFilter);
  }

  /** 'just now', '5 min ago', '3 h ago', '2 d ago' — coarse on purpose, no wall clock. */
  private formatRelative(at: number): string {
    const diff = Math.max(0, this.clock - at);
    if (diff < 60 * 1000) {
      return this.t('time.justNow');
    }
    if (diff < 60 * 60 * 1000) {
      return this.t('time.minAgo', [Math.floor(diff / (60 * 1000)).toString()]);
    }
    if (diff < 24 * 60 * 60 * 1000) {
      return this.t('time.hourAgo', [Math.floor(diff / (60 * 60 * 1000)).toString()]);
    }
    return this.t('time.dayAgo', [Math.floor(diff / (24 * 60 * 60 * 1000)).toString()]);
  }

  /** The session's uptime: '45s', '5m', '2h 05m'. */
  private formatUptime(ms: number): string {
    const total = Math.max(0, Math.floor(ms / 1000));
    const hours = Math.floor(total / 3600);
    const minutes = Math.floor((total % 3600) / 60);
    const seconds = total % 60;
    if (hours > 0) {
      return hours + 'h ' + (minutes < 10 ? '0' : '') + minutes + 'm';
    }
    if (minutes > 0) {
      return minutes + 'm';
    }
    return seconds + 's';
  }

  /** The link's health by ping: green up to 50 ms, yellow up to 150, red beyond. */
  private qualityColor(): string {
    if (this.rtt < 0) {
      return this.palette().muted;
    }
    if (this.rtt <= 50) {
      return this.palette().ok;
    }
    if (this.rtt <= 150) {
      return this.palette().warn;
    }
    return this.palette().bad;
  }

  private setAskIncoming(on: boolean): void {
    this.askIncoming = on;
    Store.setBool('askBeforeReceive', on);
  }

  private setMouseFirst(on: boolean): void {
    this.mouseFirst = on;
    Store.setText('transferPriority', on ? 'smooth' : 'fast');
  }

  private setSendLimit(n: number): void {
    const clamped = Math.min(10, Math.max(1, n));
    this.sendLimit = clamped;
    this.sendLimitText = clamped.toString();
    Store.setNumber('maxParallelSends', clamped);
    const client = this.client;
    if (client !== null) {
      client.files.applySendLimit();
    }
  }

  /** Applies the typed 'files at once' value; anything invalid keeps the current limit. */
  private saveSendLimitText(): void {
    const parsed = parseInt(this.sendLimitText, 10);
    if (isNaN(parsed)) {
      this.sendLimitText = this.sendLimit.toString();
      return;
    }
    this.setSendLimit(parsed);
  }

  /** The stepper buttons: one step up or down, holding at 1 and 10. */
  private stepSendLimit(delta: number): void {
    this.setSendLimit(this.sendLimit + delta);
  }

  /**
   * Files were dropped on the send card. The drag carries UDMF records: file drags are either
   * File-shaped records (uri, or imageUri/videoUri/audioUri on their subclasses) or FileUri
   * entries; every uri found is offered to the Mac like a picker selection.
   */
  private onFilesDrop(event: DragEvent): void {
    this.dragOver = false;
    const client = this.client;
    if (client === null || this.status !== 'online') {
      return;
    }
    const uris: string[] = [];
    try {
      const records: Array<unifiedDataChannel.UnifiedRecord> = event.getData().getRecords();
      for (const record of records) {
        let uri = '';
        if (record instanceof unifiedDataChannel.File) {
          uri = record.uri;
          if (uri.length === 0 && record instanceof unifiedDataChannel.Image) {
            uri = record.imageUri;
          }
          if (uri.length === 0 && record instanceof unifiedDataChannel.Video) {
            uri = record.videoUri;
          }
          if (uri.length === 0 && record instanceof unifiedDataChannel.Audio) {
            uri = record.audioUri;
          }
        } else {
          // The entry-based shape (API 15+): a 'general.file-uri' entry holds the oriUri.
          try {
            const entry = record.getEntry(uniformTypeDescriptor.UniformDataType.FILE_URI) as uniformDataStruct.FileUri;
            if (typeof entry.oriUri === 'string') {
              uri = entry.oriUri;
            }
          } catch (err) {
            // Not a file-uri entry: a text or picture drag, ignored below.
          }
        }
        if (uri.length > 0 && uris.indexOf(uri) < 0) {
          uris.push(uri);
        }
      }
    } catch (err) {
      Log.add('Could not read the dropped files: ' + (err as Error).message);
    }
    if (uris.length > 0) {
      client.files.sendUris(uris);
      this.toast(this.t('files.dropped', [uris.length.toString()]));
    }
    event.setResult(DragResult.DRAG_SUCCESSFUL);
  }

  /** Opens the system file manager at a folder URI (docs or folder-picker form). */
  private openFolderInFm(folder: string): void {
    const context = Store.context;
    if (context === null || folder.length === 0) {
      return;
    }
    const params: Record<string, Object> = { 'fileUri': folder };
    const want: Want = {
      bundleName: 'com.huawei.hmos.filemanager',
      abilityName: 'MainAbility',
      uri: 'filemanager://openDirectory',
      parameters: params
    };
    context.startAbility(want).catch((err: BusinessError) => {
      Log.add('Could not open the file manager: ' + err.message);
      this.toast(this.t('files.viewFailed', [err.message]));
    });
  }

  /** Opens wherever received files land right now. */
  private openReceiveFolder(): void {
    if (this.receiveMode === 'custom') {
      this.openFolderInFm(Store.text('receiveDirUri', ''));
      return;
    }
    const client = this.client;
    const path = client !== null ? client.files.downloadDirPath() : '';
    if (path.length > 0) {
      this.openFolderInFm('file://docs' + path);
    }
  }

  /**
   * Enter, Numpad Enter or Space: what a Button activates on. The link-like controls below are
   * Text/Row (a Button cannot hold that layout), so they are made `.focusable(true)` and have to
   * answer these keys themselves; Tab alone would only put a ring around them.
   */
  private activates(event: KeyEvent): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    return event.keyCode === KeyCode.KEYCODE_ENTER ||
      event.keyCode === KeyCode.KEYCODE_NUMPAD_ENTER ||
      event.keyCode === KeyCode.KEYCODE_SPACE;
  }

  /** The keyboard focus ring shared by the link-like controls. */
  private focusRing(): FocusBoxStyle {
    // resourceColor() throws on a colour it cannot parse; the palette is a literal hex, so the
    // fallback is only there to keep one bad value from taking the page down.
    let stroke: ColorMetrics = ColorMetrics.numeric(0xFF2559D6);
    try {
      stroke = ColorMetrics.resourceColor(this.palette().accent);
    } catch (err) {
      Log.add('Could not build the focus ring: ' + (err as Error).message);
    }
    return {
      strokeColor: stroke,
      strokeWidth: LengthMetrics.vp(2),
      margin: LengthMetrics.vp(2)
    };
  }

  private applyHost(host: HostRecord): void {
    this.paired = true;
    this.hostName = host.name;
    this.hostFp = host.fp;
    this.address = host.address;
    this.port = host.port.toString();
  }

  private refreshDisplay(): void {
    try {
      const info = display.getDefaultDisplaySync();
      this.density = info.densityPixels > 0 ? info.densityPixels : 1;
      this.displayText = Math.round(info.width / this.density) + ' × ' +
        Math.round(info.height / this.density) + ' vp';
      const client = this.client;
      if (client !== null) {
        // The injection API works in the numbers the display reports, so pass them unchanged.
        client.driven.configure(info.width, info.height, this.density);
        client.sendDisplays();
      }
    } catch (err) {
      Log.add('Could not read the display size');
    }
  }

  private refreshAuth(): void {
    const before = this.injection;
    this.injection = Inject.authorization();
    if (this.injection !== 2) {
      return;
    }
    if (before !== 2 && before !== -1) {
      this.toast(this.t('toast.granted'));
    }
    if (this.pendingConnect) {
      this.pendingConnect = false;
      this.startConnect();
    }
  }

  /** A crossing was refused for lack of the grant: ask again, but not more than once per 5 s. */
  private askAuthorizationAgain(): void {
    const now = Date.now();
    if (now - this.authAskedAt < 5000) {
      return;
    }
    this.authAskedAt = now;
    this.ensureAuthorization(true);
  }

  /** Asks for input injection; `force` also asks when the launch question was already made. */
  private ensureAuthorization(force: boolean): void {
    if (this.injection === 2) {
      return;
    }
    if (!force && this.askedAuthorization) {
      return;
    }
    this.askedAuthorization = true;
    this.authorize();
  }

  private authorize(): void {
    const ret = Inject.requestAuthorization();
    // 0: the dialog is coming; 3900005: already being granted; 3900006: asked again too soon;
    // 3900007: already granted. Anything else is a real failure (801: not a PC).
    if (ret === 3900007) {
      this.injection = 2;
      if (this.pendingConnect) {
        this.pendingConnect = false;
        this.startConnect();
      }
      return;
    }
    if (ret === 801) {
      this.notice = this.t('toast.noInjection');
      return;
    }
    if (ret !== 0 && ret !== 3900005 && ret !== 3900006) {
      this.notice = this.t('toast.injectionFailed', [ret.toString()]);
      return;
    }
    this.refreshAuth();
  }

  private startPair(): void {
    const client = this.client;
    if (client === null) {
      return;
    }
    if (this.address.trim().length === 0) {
      this.notice = this.t('toast.needAddress');
      return;
    }
    // Accept what people actually paste: a scheme, a trailing path, or a port typed into the
    // address field. Anything that is still not a host is refused before a socket is opened.
    const split = splitHostPort(this.address);
    if (!isPlausibleHost(split.host)) {
      this.notice = this.t('toast.badAddress');
      return;
    }
    const portText = split.port.length > 0 ? split.port : this.port.trim();
    let port = DEFAULT_PORT;
    if (portText.length > 0) {
      port = parseInt(portText, 10);
      if (Number.isNaN(port) || port < 1 || port > 65535) {
        this.notice = this.t('toast.badPort');
        return;
      }
    }
    // Show the normalised values, so the stored host and the field agree.
    this.address = split.host;
    this.port = port.toString();
    this.code = '';
    this.showCode = false;
    client.pair(split.host, port);
  }

  private startConnect(): void {
    const client = this.client;
    if (client === null) {
      return;
    }
    this.refreshAuth();
    if (this.injection !== 2) {
      // Connecting without injection would just be refused by the Mac, so ask first and connect
      // as soon as the grant arrives.
      this.pendingConnect = true;
      this.ensureAuthorization(true);
      return;
    }
    client.connect();
  }

  private primaryAction(): void {
    if (this.status === 'online' || this.isBusy()) {
      const client = this.client;
      if (client !== null) {
        client.disconnect();
      }
      // An explicit Disconnect also cancels a launch connect that was still waiting for the grant.
      this.pendingConnect = false;
      this.showCode = false;
      return;
    }
    if (this.paired) {
      this.startConnect();
    } else {
      this.startPair();
    }
  }

  private confirmPair(): void {
    const client = this.client;
    if (client !== null) {
      client.confirmPair();
    }
    this.showCode = false;
    this.focusIn(this.paired ? 'primaryAction' : 'pairAction');
  }

  private cancelPair(): void {
    const client = this.client;
    if (client !== null) {
      client.disconnect();
    }
    this.showCode = false;
    this.focusIn(this.paired ? 'primaryAction' : 'pairAction');
  }

  private forget(): void {
    const client = this.client;
    if (client !== null) {
      client.forget();
    }
    this.paired = false;
    this.hostName = '';
    this.hostFp = '';
    this.showCode = false;
  }

  /**
   * Asks before forgetting: it drops the token and the pinned fingerprint, so the six-digit
   * comparison has to be done again with the Mac.
   */
  private confirmForget(): void {
    const name = this.hostName.length > 0 ? this.hostName : this.t('action.theMac');
    try {
      this.getUIContext().showAlertDialog({
        title: this.t('forget.title'),
        message: this.t('forget.message', [name]),
        autoCancel: true,
        primaryButton: {
          value: this.t('pair.cancel'),
          action: () => {}
        },
        secondaryButton: {
          value: this.t('forget.confirm'),
          fontColor: this.palette().bad,
          action: () => this.forget()
        }
      });
    } catch (err) {
      // No UI context to ask with: better to keep the action reachable than to drop it.
      Log.add('Could not ask before forgetting: ' + (err as Error).message);
      this.forget();
    }
  }

  private toggleLog(): void {
    this.showLog = !this.showLog;
    this.logLines = this.showLog ? Log.tail(LOG_VIEW_LINES) : [];
  }

  /**
   * Focuses a control in a dialog that was just mounted. The node does not exist until the state
   * change has been rendered, so the request is deferred by one turn.
   */
  private focusIn(key: string): void {
    setTimeout(() => {
      try {
        this.getUIContext().getFocusController().requestFocus(key);
      } catch (err) {
        Log.add('Could not focus ' + key + ': ' + (err as Error).message);
      }
    }, 0);
  }

  private openDetails(): void {
    this.showDetails = true;
    this.focusIn('detailsClose');
  }

  /** Closes the problem dialog and puts focus back where it came from, not nowhere. */
  private closeDetails(): void {
    this.showDetails = false;
    this.focusIn(this.paired ? 'primaryAction' : 'pairAction');
  }

  // ---- derived view state ----

  private isBusy(): boolean {
    return this.status === 'connecting' || this.status === 'pairing' || this.status === 'waiting';
  }

  private statusColor(): string {
    if (this.status === 'online') {
      // The dot follows the link's health, not just its existence: green, yellow, red by ping.
      return this.qualityColor();
    }
    if (this.isBusy()) {
      return this.palette().warn;
    }
    if (this.status === 'offline') {
      return this.palette().bad;
    }
    return this.palette().muted;
  }

  private statusLabel(): string {
    switch (this.status) {
      case 'online':
        return this.t('status.connected');
      case 'connecting':
        return this.t('status.connecting');
      case 'pairing':
        return this.t('status.pairing');
      case 'waiting':
        return this.t('status.waiting');
      case 'offline':
        return this.t('status.offline');
      default:
        return this.paired ? this.t('status.ready') : this.t('status.idle');
    }
  }

  /** The connected panel's name line: the Mac's own name once paired, an invitation before. */
  private heroName(): string {
    if (this.paired) {
      return this.hostName.length > 0 ? this.hostName : this.t('mac.paired');
    }
    return this.t('overview.notPaired');
  }

  /** The connected panel's button: the unpaired jump to pairing, the session button afterwards. */
  private heroButtonLabel(): string {
    if (!this.paired && !this.isBusy()) {
      return this.t('overview.goPair');
    }
    return this.primaryLabel();
  }

  private heroAction(): void {
    if (!this.paired && !this.isBusy()) {
      this.page = 'connect';
      return;
    }
    this.primaryAction();
  }

  private subtitle(): string {
    if (this.notice.length > 0) {
      return this.notice;
    }
    if (this.status === 'idle') {
      return this.paired ? this.t('subtitle.ready') : this.t('subtitle.setup');
    }
    if (this.status === 'online') {
      return this.t('subtitle.online');
    }
    if (this.status === 'connecting') {
      return this.t('subtitle.connecting', [this.address + ':' + this.port]);
    }
    return this.message;
  }

  private primaryLabel(): string {
    if (this.status === 'online') {
      return this.t('action.disconnect');
    }
    if (this.isBusy()) {
      return this.t('action.cancel');
    }
    if (this.status === 'offline' && this.retryAttempt > 0) {
      return this.t('action.retry');
    }
    if (!this.paired) {
      return this.t('action.pair');
    }
    return this.t('action.connect',
      [this.hostName.length > 0 ? this.hostName : this.t('action.theMac')]);
  }

  private primaryFill(): string {
    if (this.status === 'online') {
      return this.palette().dangerSoft;
    }
    if (this.isBusy()) {
      return this.palette().button;
    }
    return this.palette().accent;
  }

  private primaryText(): string {
    if (this.status === 'online') {
      return this.palette().bad;
    }
    if (this.isBusy()) {
      return this.palette().dim;
    }
    return this.palette().onAccent;
  }

  /** The gradient's second stop: accent2 for the connect state, solid elsewhere. */
  private primaryGradTo(): string {
    if (this.status === 'online' || this.isBusy()) {
      return this.primaryFill();
    }
    return this.palette().accent2;
  }

  /** A soft accent-tinted glow under the primary button in its connect state. */
  private primaryShadow(): string {
    if (this.status === 'online' || this.isBusy()) {
      return this.palette().shadow;
    }
    return '#4D' + this.palette().accent.substring(1);
  }

  /** The re-pair form is open: not busy and not in a session, so the address fields show. */
  private showRepair(): boolean {
    return this.paired && this.showPairForm && !this.isBusy() && this.status !== 'online';
  }

  private fpShort(): string {
    return this.hostFp.length >= 16 ? this.t('mac.pinned') + ' · ' + this.hostFp.substring(0, 16) : '';
  }

  // ---- building blocks ----

  @Builder
  cardTitle(key: string) {
    Row({ space: 8 }) {
      Column()
        .width(4)
        .height(15)
        .borderRadius(2)
        .linearGradient({ angle: 180, colors: [[this.palette().accent, 0.0], [this.palette().accent2, 1.0]] })
        .accessibilityLevel('no')
      Text(this.t(key))
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.palette().text)
    }
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  chip(key: string, color: string, args?: string[]) {
    Row({ space: 6 }) {
      Text('')
        .width(6)
        .height(6)
        .borderRadius(3)
        .backgroundColor(color)
        .accessibilityLevel('no')
      Text(this.t(key, args))
        .fontSize(11)
        .fontColor(color)
    }
    .padding({ left: 10, right: 11, top: 5, bottom: 5 })
    .borderRadius(20)
    .backgroundColor(this.palette().inset)
    .border({ width: 1, color: this.palette().strokeSoft })
  }

  @Builder
  chipRaw(label: string, color: string) {
    Row({ space: 6 }) {
      Text('')
        .width(6)
        .height(6)
        .borderRadius(3)
        .backgroundColor(color)
        .accessibilityLevel('no')
      Text(label)
        .fontSize(11)
        .fontColor(color)
    }
    .padding({ left: 10, right: 11, top: 5, bottom: 5 })
    .borderRadius(20)
    .backgroundColor(this.palette().inset)
    .border({ width: 1, color: this.palette().strokeSoft })
  }

  @Builder
  stepRow(number: string, key: string) {
    Row({ space: 12 }) {
      Row() {
        Text(number)
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.palette().onAccent)
      }
      .width(22)
      .height(22)
      .borderRadius(11)
      .linearGradient({ angle: 135, colors: [[this.palette().accent, 0.0], [this.palette().accent2, 1.0]] })
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)

      Text(this.t(key))
        .fontSize(12)
        .fontColor(this.palette().dim)
        .lineHeight(18)
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  noteRow(key: string) {
    Row({ space: 10 }) {
      Text('')
        .width(5)
        .height(5)
        .borderRadius(3)
        .backgroundColor(this.palette().muted)
        .margin({ top: 6 })
        .accessibilityLevel('no')
      Text(this.t(key))
        .fontSize(12)
        .fontColor(this.palette().dim)
        .lineHeight(18)
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  navItem(page: string, key: string) {
    Row({ space: 10 }) {
      Column()
        .width(3)
        .height(16)
        .borderRadius(2)
        .backgroundColor(this.page === page ? this.palette().accent : '#00000000')
        .accessibilityLevel('no')
      Text(this.t(key))
        .fontSize(14)
        .fontWeight(this.page === page ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.page === page ? this.palette().accent : this.palette().dim)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(40)
    .padding({ left: 12, right: 12 })
    .borderRadius(10)
    .backgroundColor(this.page === page ? this.palette().accentSoft : '#00000000')
    .alignItems(VerticalAlign.Center)
    .hoverEffect(HoverEffect.Highlight)
    .focusable(true)
    .focusBox(this.focusRing())
    .onKeyEvent((event: KeyEvent) => {
      if (this.activates(event)) {
        this.page = page;
      }
    })
    .onClick(() => {
      this.page = page;
    })
  }

  @Builder
  sidebar() {
    Column() {
      Row({ space: 12 }) {
        Row() {
          Text('TD')
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.palette().onAccent)
        }
        .width(38)
        .height(38)
        .borderRadius(11)
        .linearGradient({ angle: 135, colors: [[this.palette().accent, 0.0], [this.palette().accent2, 1.0]] })
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)

        Column({ space: 2 }) {
          Text('TwinDesk')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.palette().text)
          Text(this.t('app.tagline'))
            .fontSize(10)
            .fontColor(this.palette().muted)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Column({ space: 4 }) {
        this.navItem('overview', 'nav.overview')
        this.navItem('connect', 'nav.connect')
        this.navItem('mouse', 'nav.mouse')
        this.navItem('clipboard', 'nav.clipboard')
        this.navItem('files', 'nav.files')
        this.navItem('general', 'nav.general')
      }
      .width('100%')
      .margin({ top: 26 })

      Blank()

      Row({ space: 7 }) {
        Text('')
          .width(7)
          .height(7)
          .borderRadius(4)
          .backgroundColor(this.statusColor())
          .accessibilityLevel('no')
        Text(this.statusLabel())
          .fontSize(12)
          .fontColor(this.statusColor())
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .borderRadius(12)
      .backgroundColor(this.palette().inset)
      .border({ width: 1, color: this.palette().strokeSoft })
      .alignItems(VerticalAlign.Center)
    }
    .width(216)
    .height('100%')
    .padding({ left: 14, right: 14, top: 20, bottom: 20 })
    .backgroundColor(this.palette().surfaceDeep)
    .border({ width: { right: 1 }, color: this.palette().stroke })
  }

  @Builder
  statusHero() {
    // A gradient ring: the Stack paints the accent gradient, the inner card sits 1.5 vp inside it.
    Stack() {
      Column() {
      Row({ space: 16 }) {
        this.computerIcon()

        Column({ space: 5 }) {
          Text(this.heroName())
            .fontSize(21)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.palette().text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })

          Row({ space: 7 }) {
            Text('')
              .width(8)
              .height(8)
              .borderRadius(4)
              .backgroundColor(this.statusColor())
              .accessibilityLevel('no')
            Text(this.statusLabel())
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.statusColor())
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (this.subtitle().length > 0) {
            Text(this.subtitle())
              .fontSize(11)
              .fontColor(this.palette().muted)
              .lineHeight(16)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          if (this.status === 'offline' && this.retryAttempt > 0) {
            Text(this.t('retry', [this.retryAttempt.toString(),
              Math.max(1, Math.round(this.retryDelay / 1000)).toString()]))
              .fontSize(11)
              .fontColor(this.palette().muted)
          }

          // The session button (Connect / Disconnect / Cancel), or the unpaired jump to pairing.
          Row({ space: 10 }) {
            Button(this.heroButtonLabel(), { type: ButtonType.Normal, stateEffect: true })
              .height(32)
              .borderRadius(10)
              .padding({ left: 16, right: 16 })
              .backgroundColor(this.primaryFill())
              .linearGradient({ angle: 120, colors: [[this.primaryFill(), 0.0], [this.primaryGradTo(), 1.0]] })
              .shadow({ radius: 8, color: this.primaryShadow(), offsetY: 3 })
              .fontColor(this.primaryText())
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .id('primaryAction')
              .onClick(() => this.heroAction())

            if (this.isBusy()) {
              LoadingProgress()
                .width(16)
                .height(16)
                .color(this.palette().accent)
            }

            if (this.status === 'offline' && this.lastError.length > 0) {
              Text(this.t('details'))
                .fontSize(11)
                .fontColor(this.palette().accent)
                .padding({ top: 2, bottom: 2 })
                .hoverEffect(HoverEffect.Highlight)
                .focusable(true)
                .focusBox(this.focusRing())
                .onKeyEvent((event: KeyEvent) => {
                  if (this.activates(event)) {
                    this.openDetails();
                  }
                })
                .onClick(() => {
                  this.openDetails();
                })
            }
          }
          .margin({ top: 3 })
          .alignItems(VerticalAlign.Center)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.paired) {
          Divider()
            .vertical(true)
            .height(92)
            .color(this.palette().strokeSoft)
            .strokeWidth(1)

          Column({ space: 12 }) {
            Column({ space: 2 }) {
              Text(this.t('overview.address'))
                .fontSize(10)
                .fontColor(this.palette().muted)
              Text(this.address.length > 0 ? this.address + ':' + this.port : '—')
                .fontSize(12)
                .fontColor(this.palette().text)
                .fontFamily('monospace')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(HorizontalAlign.Start)

            Column({ space: 2 }) {
              Text(this.t('overview.method'))
                .fontSize(10)
                .fontColor(this.palette().muted)
              Text(this.t('overview.methodLan'))
                .fontSize(12)
                .fontColor(this.palette().dim)
            }
            .alignItems(HorizontalAlign.Start)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.status === 'online') {
        // Wrapping, not a Row: up to five chips (pointer, injection, RTT, lock, input method) do
        // not fit on one line in a narrow window, and a Row with a Blank() overflows instead.
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
          this.chip(this.where === 'driven' ? 'chip.pointer.here' : 'chip.pointer.mac',
            this.where === 'driven' ? this.palette().accent : this.palette().dim)
          this.chip(this.injection === 2 ? 'chip.injection.on' : 'chip.injection.off',
            this.injection === 2 ? this.palette().ok : this.palette().warn)
          if (this.rtt >= 0) {
            this.chipRaw(this.rtt + ' ms', this.qualityColor())
          }
          // Session stats: how long this link has been up and the bytes it moved.
          if (this.client !== null && this.client.onlineSince > 0) {
            this.chipRaw(this.formatUptime(this.clock - this.client.onlineSince), this.palette().dim)
            if (this.client.files.sessionSent > 0) {
              this.chipRaw('↑ ' + this.formatBytes(this.client.files.sessionSent), this.palette().accent)
            }
            if (this.client.files.sessionGot > 0) {
              this.chipRaw('↓ ' + this.formatBytes(this.client.files.sessionGot), this.palette().ok)
            }
          }
          if (this.locked) {
            this.chip('chip.locked', this.palette().accent)
          }
          if (this.imLang.length > 0) {
            this.chip('chip.ime', this.palette().accent2, [inputMethodName(this.imLang)])
          }
        }
        .width('100%')
        .margin({ top: 16 })
      }

      if (this.paired && this.injection !== 2) {
        Text(this.injection === 1 ? this.t('warning.waiting') : this.t('warning.required'))
          .fontSize(11)
          .fontColor(this.injection === 1 ? this.palette().warn : this.palette().bad)
          .lineHeight(16)
          .width('100%')
          .margin({ top: 10 })
      }
      }
      .width('100%')
      .padding(20)
      .margin(1.5)
      .backgroundColor(this.palette().surface)
      .borderRadius(20.5)
    }
    .width('100%')
    .borderRadius(22)
    .linearGradient({ angle: 140, colors: [[this.palette().accent, 0.0], [this.palette().accent2, 1.0]] })
    .shadow({ radius: 30, color: this.palette().shadow, offsetY: 12 })
  }

  @Builder
  pairCard() {
    // The same gradient ring, holding the connection zone: the pair form when there is no host
    // yet (or a re-pair was asked for), the paired host's line when there is one.
    Stack() {
      Column() {
      Divider()
        .color(this.palette().strokeSoft)
        .strokeWidth(1)

      if (!this.paired) {
        Row({ space: 8 }) {
          Text(this.t('hero.localIp'))
            .fontSize(11)
            .fontColor(this.palette().muted)
          Blank()
          Text(this.localIp.length > 0 ? this.localIp : this.t('hero.noIp'))
            .fontSize(12)
            .fontColor(this.localIp.length > 0 ? this.palette().text : this.palette().muted)
            .fontFamily('monospace')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 9, bottom: 9 })
        .margin({ top: 16 })
        .borderRadius(10)
        .backgroundColor(this.palette().inset)
        .border({ width: 1, color: this.palette().strokeSoft })
        .alignItems(VerticalAlign.Center)

        Row({ space: 10 }) {
          TextInput({ text: this.address, placeholder: '192.168.1.20' })
            .layoutWeight(1)
            .height(42)
            .borderRadius(10)
            .backgroundColor(this.palette().field)
            .border({ width: 1, color: this.palette().stroke })
            .fontColor(this.palette().text)
            .placeholderColor(this.palette().muted)
            .fontSize(14)
            .enterKeyType(EnterKeyType.Go)
            .onChange((value: string) => {
              this.address = value;
            })
            .onSubmit(() => this.startPair())

          Button(this.t('action.pairShort'), { type: ButtonType.Normal, stateEffect: true })
            .height(42)
            .borderRadius(10)
            .padding({ left: 20, right: 20 })
            .backgroundColor(this.palette().accent)
            .linearGradient({ angle: 120, colors: [[this.palette().accent, 0.0], [this.palette().accent2, 1.0]] })
            .shadow({ radius: 10, color: this.primaryShadow(), offsetY: 4 })
            .fontColor(this.palette().onAccent)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .id('pairAction')
            .onClick(() => this.startPair())

          if (this.isBusy()) {
            LoadingProgress()
              .width(22)
              .height(22)
              .color(this.palette().accent)
          }
        }
        .width('100%')
        .margin({ top: 10 })
        .alignItems(VerticalAlign.Center)

        Row() {
          Text(this.t('nearby.title'))
            .fontSize(11)
            .fontColor(this.palette().muted)
          Blank()
          Text(this.t('nearby.scan'))
            .fontSize(11)
            .fontColor(this.palette().accent)
            .padding({ left: 8, right: 2, top: 2, bottom: 2 })
            .hoverEffect(HoverEffect.Highlight)
            .focusable(true)
            .focusBox(this.focusRing())
            .onKeyEvent((event: KeyEvent) => {
              if (this.activates(event)) {
                this.refreshDiscovery();
              }
            })
            .onClick(() => this.refreshDiscovery())
        }
        .width('100%')
        .margin({ top: 14 })
        .alignItems(VerticalAlign.Center)

        if (this.nearby.length === 0) {
          Text(this.t('nearby.empty'))
            .fontSize(11)
            .fontColor(this.palette().muted)
            .lineHeight(17)
            .margin({ top: 8 })
            .width('100%')
        } else {
          Flex({ wrap: FlexWrap.Wrap,
            space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
            ForEach(this.nearby.slice(0, 4), (device: FoundDevice) => {
              Row({ space: 6 }) {
                Text(device.invited ? '→' : '+')
                  .fontSize(13)
                  .fontColor(this.palette().accent)
                  .accessibilityLevel('no')
                Text(device.name)
                  .fontSize(12)
                  .fontColor(this.palette().text)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .padding({ left: 11, right: 13, top: 7, bottom: 7 })
              .borderRadius(16)
              .backgroundColor(this.palette().inset)
              .border({ width: 1, color: this.palette().strokeSoft })
              .alignItems(VerticalAlign.Center)
              .hoverEffect(HoverEffect.Highlight)
              .focusable(true)
              .focusBox(this.focusRing())
              .onKeyEvent((event: KeyEvent) => {
                if (this.activates(event)) {
                  this.useDevice(device);
                }
              })
              .onClick(() => this.useDevice(device))
            }, (device: FoundDevice) => device.id)
          }
          .width('100%')
          .margin({ top: 8 })
        }
      } else {
        Row({ space: 10 }) {
          Column({ space: 3 }) {
            Text(this.hostName.length > 0 ? this.hostName : this.t('mac.paired'))
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.palette().text)
            Text(this.fpShort())
              .fontSize(11)
              .fontColor(this.palette().muted)
              .fontFamily('monospace')
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text(this.t('mac.pinned'))
            .fontSize(11)
            .fontColor(this.palette().ok)
            .padding({ left: 9, right: 9, top: 4, bottom: 4 })
            .borderRadius(12)
            .backgroundColor(this.palette().okSoft)
            .border({ width: 1, color: this.palette().okLine })

          Text(this.t('mac.pairAgain'))
            .fontSize(12)
            .fontColor(this.palette().muted)
            .padding({ left: 8, right: 2, top: 2, bottom: 2 })
            .hoverEffect(HoverEffect.Highlight)
            .focusable(true)
            .focusBox(this.focusRing())
            .onKeyEvent((event: KeyEvent) => {
              if (this.activates(event)) {
                this.showPairForm = !this.showPairForm;
              }
            })
            .onClick(() => {
              this.showPairForm = !this.showPairForm;
            })

          Text(this.t('mac.forget'))
            .fontSize(12)
            .fontColor(this.palette().muted)
            .padding({ left: 8, right: 2, top: 2, bottom: 2 })
            .hoverEffect(HoverEffect.Highlight)
            .focusable(true)
            .focusBox(this.focusRing())
            .onKeyEvent((event: KeyEvent) => {
              if (this.activates(event)) {
                this.confirmForget();
              }
            })
            .onClick(() => this.confirmForget())
        }
        .width('100%')
        .margin({ top: 16 })
        .alignItems(VerticalAlign.Center)

        if (this.showRepair()) {
          Row({ space: 8 }) {
            Text(this.t('hero.localIp'))
              .fontSize(11)
              .fontColor(this.palette().muted)
            Blank()
            Text(this.localIp.length > 0 ? this.localIp : this.t('hero.noIp'))
              .fontSize(12)
              .fontColor(this.localIp.length > 0 ? this.palette().text : this.palette().muted)
              .fontFamily('monospace')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 9, bottom: 9 })
          .margin({ top: 14 })
          .borderRadius(10)
          .backgroundColor(this.palette().inset)
          .border({ width: 1, color: this.palette().strokeSoft })
          .alignItems(VerticalAlign.Center)

          Row({ space: 10 }) {
            TextInput({ text: this.address, placeholder: '192.168.1.20' })
              .layoutWeight(1)
              .height(42)
              .borderRadius(10)
              .backgroundColor(this.palette().field)
              .border({ width: 1, color: this.palette().stroke })
              .fontColor(this.palette().text)
              .placeholderColor(this.palette().muted)
              .fontSize(14)
              .enterKeyType(EnterKeyType.Go)
              .onChange((value: string) => {
                this.address = value;
              })
              .onSubmit(() => this.startPair())

            Button(this.t('action.pairShort'), { type: ButtonType.Normal, stateEffect: true })
              .height(42)
              .borderRadius(10)
              .padding({ left: 20, right: 20 })
              .backgroundColor(this.palette().accent)
              .linearGradient({ angle: 120, colors: [[this.palette().accent, 0.0], [this.palette().accent2, 1.0]] })
              .shadow({ radius: 10, color: this.primaryShadow(), offsetY: 4 })
              .fontColor(this.palette().onAccent)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .onClick(() => this.startPair())

            if (this.isBusy()) {
              LoadingProgress()
                .width(22)
                .height(22)
                .color(this.palette().accent)
            }
          }
          .width('100%')
          .margin({ top: 10 })
          .alignItems(VerticalAlign.Center)
        } else {
          Row() {
            Column({ space: 3 }) {
              Text(this.t('mac.autoConnect'))
                .fontSize(14)
                .fontColor(this.palette().text)
              Text(this.t('mac.autoConnectHint'))
                .fontSize(11)
                .fontColor(this.palette().muted)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Toggle({ type: ToggleType.Switch, isOn: this.autoConnect })
              .selectedColor(this.palette().accent)
              .onChange((on: boolean) => {
                this.autoConnect = on;
                Store.setBool('autoConnect', on);
              })
          }
          .width('100%')
          .margin({ top: 14 })
          .alignItems(VerticalAlign.Center)
        }
      }

      }
      .width('100%')
      .padding(20)
      .margin(1.5)
      .backgroundColor(this.palette().surface)
      .borderRadius(20.5)
    }
    .width('100%')
    .borderRadius(22)
    .linearGradient({ angle: 140, colors: [[this.palette().accent, 0.0], [this.palette().accent2, 1.0]] })
    .shadow({ radius: 30, color: this.palette().shadow, offsetY: 12 })
  }

  /** The connected panel's big machine: a monitor drawn with shapes, inside a rounded tile. */
  @Builder
  computerIcon() {
    Column() {
      Column({ space: 5 }) {
        Column()
          .width(58)
          .height(38)
          .borderRadius(8)
          .border({ width: 1.5, color: this.palette().accent })
          .backgroundColor(this.palette().accentSoft)

        Column()
          .width(10)
          .height(5)
          .backgroundColor(this.palette().accent)

        Row()
          .width(34)
          .height(5)
          .borderRadius(2)
          .backgroundColor(this.palette().accent)
      }
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
    }
    .width(108)
    .height(108)
    .borderRadius(30)
    .backgroundColor(this.palette().inset)
    .border({ width: 1, color: this.palette().strokeSoft })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /** One half of the quick-actions card: an icon, a title, a hint, and a jump to its page. */
  @Builder
  quickActionZone(glyph: string, titleKey: string, hintKey: string, target: string) {
    Row({ space: 12 }) {
      Row() {
        Text(glyph)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.palette().accent)
      }
      .width(38)
      .height(38)
      .borderRadius(12)
      .backgroundColor(this.palette().accentSoft)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)

      Column({ space: 2 }) {
        Text(this.t(titleKey))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.palette().text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.t(hintKey))
          .fontSize(11)
          .fontColor(this.palette().muted)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text('›')
        .fontSize(17)
        .fontColor(this.palette().muted)
    }
    .layoutWeight(1)
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .borderRadius(14)
    .alignItems(VerticalAlign.Center)
    .hoverEffect(HoverEffect.Highlight)
    .focusable(true)
    .focusBox(this.focusRing())
    .onKeyEvent((event: KeyEvent) => {
      if (this.activates(event)) {
        this.page = target;
      }
    })
    .onClick(() => {
      this.page = target;
    })
  }

  /** The quick actions: a jump to the Files page on the left, to the Clipboard page on the right. */
  @Builder
  quickActionsCard() {
    Row() {
      this.quickActionZone('↑', 'overview.quickFiles', 'overview.quickFilesHint', 'files')

      Divider()
        .vertical(true)
        .height(44)
        .color(this.palette().strokeSoft)
        .strokeWidth(1)

      this.quickActionZone('≡', 'overview.quickClipboard', 'overview.quickClipboardHint', 'clipboard')
    }
    .width('100%')
    .padding(8)
    .backgroundColor(this.palette().surface)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().stroke })
    .shadow({ radius: 22, color: this.palette().shadow, offsetY: 8 })
    .alignItems(VerticalAlign.Center)
  }

  /** The Overview's send panel: a drop zone for a quick send, with the live progress under it. */
  @Builder
  overviewSendCard() {
    Column({ space: 12 }) {
      Row() {
        this.cardTitle('overview.quickFiles')

        Blank()

        if (this.records.length > 0) {
          Text(this.t('files.recordsClear'))
            .fontSize(12)
            .fontColor(this.palette().muted)
            .padding({ left: 8, right: 2, top: 2, bottom: 2 })
            .hoverEffect(HoverEffect.Highlight)
            .focusable(true)
            .focusBox(this.focusRing())
            .onKeyEvent((event: KeyEvent) => {
              if (this.activates(event)) {
                this.clearHistory();
              }
            })
            .onClick(() => this.clearHistory())
        }

        Text(this.t('files.pick'))
          .fontSize(12)
          .fontColor(this.status === 'online' ? this.palette().accent : this.palette().muted)
          .padding({ left: 8, right: 2, top: 2, bottom: 2 })
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event)) {
              this.pickAndSend();
            }
          })
          .onClick(() => this.pickAndSend())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Column() {
        Text(this.t('files.dropHere'))
          .fontSize(12)
          .fontColor(this.dragOver ? this.palette().accent : this.palette().muted)
          .textAlign(TextAlign.Center)
          .width('100%')
      }
      .width('100%')
      .padding({ top: 20, bottom: 20 })
      .borderRadius(14)
      .backgroundColor(this.dragOver ? this.palette().accentSoft : this.palette().inset)
      .border({
        width: this.dragOver ? 2 : 1,
        color: this.dragOver ? this.palette().accent : this.palette().strokeSoft,
        style: this.dragOver ? BorderStyle.Solid : BorderStyle.Dashed
      })

      ForEach(this.fileJobs, (job: FileJob) => {
        this.jobRow(job)
      }, (job: FileJob) => job.id + '/' + job.state)

      // The transfer history, newest first, so this panel shows past sends alongside live jobs.
      // No height('100%') on this card: a grid cell does not share the row height here, so a
      // percentage only fills the page. The card instead stretches to the clipboard card's
      // measured height (clipCardHeight) so the two panels end level.
      if (this.records.length === 0) {
        Column({ space: 6 }) {
          Text(this.t('files.recordsEmpty'))
            .fontSize(12)
            .fontColor(this.palette().muted)
          Text(this.t('files.recordsEmptyHint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
        }
        .width('100%')
        .padding({ top: 20, bottom: 20 })
        .alignItems(HorizontalAlign.Center)
      } else {
        Divider()
          .color(this.palette().strokeSoft)
          .strokeWidth(1)

        Scroll() {
          Column({ space: 10 }) {
            ForEach(this.records, (rec: TransferRecord) => {
              this.recordRow(rec)
            }, (rec: TransferRecord) => rec.dir + '/' + rec.at + '/' + rec.name + '/' + rec.state)
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxHeight: 420 })
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.None)
        .align(Alignment.Top)
      }
    }
    .width('100%')
    .constraintSize({ minHeight: this.clipCardHeight })
    .padding(18)
    .backgroundColor(this.palette().surface)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().stroke })
    .shadow({ radius: 22, color: this.palette().shadow, offsetY: 8 })
    .onDragEnter(() => {
      this.dragOver = true;
    })
    .onDragLeave(() => {
      this.dragOver = false;
    })
    .onDrop((event: DragEvent) => {
      this.onFilesDrop(event);
    })
  }

  /** The Overview's clipboard panel: the synced records, newest first, capped to the card. */
  @Builder
  overviewClipboardCard() {
    Column({ space: 12 }) {
      Row() {
        this.cardTitle('overview.quickClipboard')

        Blank()

        if (this.clipRecords.length > 0) {
          Text(this.t('clipboard.recordsClear'))
            .fontSize(12)
            .fontColor(this.palette().muted)
            .padding({ left: 8, right: 2, top: 2, bottom: 2 })
            .hoverEffect(HoverEffect.Highlight)
            .focusable(true)
            .focusBox(this.focusRing())
            .onKeyEvent((event: KeyEvent) => {
              if (this.activates(event)) {
                this.clearClipRecords();
              }
            })
            .onClick(() => this.clearClipRecords())
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.clipRecords.length === 0) {
        Column({ space: 6 }) {
          Text(this.t('clipboard.recordsEmpty'))
            .fontSize(12)
            .fontColor(this.palette().muted)
          Text(this.t('clipboard.recordsEmptyHint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
        }
        .width('100%')
        .padding({ top: 20, bottom: 20 })
        .alignItems(HorizontalAlign.Center)
      } else {
        Scroll() {
          Column({ space: 10 }) {
            ForEach(this.clipRecords, (rec: ClipRecord) => {
              this.clipRecordRow(rec)
            }, (rec: ClipRecord) => rec.at + '/' + rec.dir + '/' + rec.pinned)
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxHeight: 420 })
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.None)
        .align(Alignment.Top)
      }
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette().surface)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().stroke })
    .shadow({ radius: 22, color: this.palette().shadow, offsetY: 8 })
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      const h: number = Number(newArea.height);
      if (h > 0 && Math.abs(h - this.clipCardHeight) >= 0.5) {
        this.clipCardHeight = h;
      }
    })
  }

  @Builder
  stepsCard() {
    Column({ space: 14 }) {
      this.cardTitle('steps.title')

      this.stepRow('1', 'steps.1')
      this.stepRow('2', 'steps.2')
      this.stepRow('3', 'steps.3')

      Divider()
        .color(this.palette().strokeSoft)
        .strokeWidth(1)
        .margin({ top: 2, bottom: 2 })

      Row() {
        Text(this.t('steps.screen'))
          .fontSize(12)
          .fontColor(this.palette().dim)
        Blank()
        Text(this.displayText)
          .fontSize(12)
          .fontColor(this.palette().text)
          .fontFamily('monospace')
      }
      .width('100%')
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette().surfaceDeep)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().strokeSoft })
    .shadow({ radius: 18, color: this.palette().shadow, offsetY: 6 })
  }

  @Builder
  themeChoice(mode: string) {
    Text(this.t(themeLabelKey(mode)))
      .fontSize(11)
      .fontColor(this.themeMode === mode ? this.palette().onAccent : this.palette().muted)
      .fontWeight(this.themeMode === mode ? FontWeight.Medium : FontWeight.Normal)
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .padding({ left: 9, right: 9, top: 5, bottom: 5 })
      .borderRadius(8)
      .backgroundColor(this.themeMode === mode ? this.palette().accent : '#00000000')
      .hoverEffect(HoverEffect.Highlight)
      .focusable(true)
      .focusBox(this.focusRing())
      .onKeyEvent((event: KeyEvent) => {
        if (this.activates(event)) {
          this.setThemeMode(mode);
        }
      })
      .onClick(() => this.setThemeMode(mode))
  }

  @Builder
  langChoice(mode: string) {
    Text(this.langLabel(mode))
      .fontSize(11)
      .fontColor(this.langMode === mode ? this.palette().onAccent : this.palette().muted)
      .fontWeight(this.langMode === mode ? FontWeight.Medium : FontWeight.Normal)
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .padding({ left: 9, right: 9, top: 5, bottom: 5 })
      .borderRadius(8)
      .backgroundColor(this.langMode === mode ? this.palette().accent : '#00000000')
      .hoverEffect(HoverEffect.Highlight)
      .focusable(true)
      .focusBox(this.focusRing())
      .onKeyEvent((event: KeyEvent) => {
        if (this.activates(event)) {
          this.setLangMode(mode);
        }
      })
      .onClick(() => this.setLangMode(mode))
  }

  @Builder
  appearanceCard() {
    Column({ space: 14 }) {
      Text(this.t('appearance.hint'))
        .fontSize(11)
        .fontColor(this.palette().muted)
        .width('100%')

      Row({ space: 2 }) {
        this.themeChoice(MODE_LIGHT)
        this.themeChoice(MODE_DARK)
        this.themeChoice(MODE_AUTO)
      }
      .width('100%')
      .padding(3)
      .backgroundColor(this.palette().chip)
      .borderRadius(10)
      .border({ width: 1, color: this.palette().stroke })

      Text(this.t('appearance.language'))
        .fontSize(10)
        .fontColor(this.palette().muted)
        .width('100%')

      Row({ space: 2 }) {
        this.langChoice(MODE_EN)
        this.langChoice(MODE_ZH)
        this.langChoice(MODE_AUTO)
      }
      .width('100%')
      .padding(3)
      .backgroundColor(this.palette().chip)
      .borderRadius(10)
      .border({ width: 1, color: this.palette().stroke })
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette().surface)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().stroke })
    .shadow({ radius: 22, color: this.palette().shadow, offsetY: 8 })
  }

  @Builder
  clipboardAuth() {
    if (this.clipPersistent) {
      // The persistent permission is held: nothing to click, just a green state.
      Row({ space: 10 }) {
        Text('●')
          .fontSize(10)
          .fontColor(this.palette().ok)

        Column({ space: 3 }) {
          Text(this.t('clipboard.permGranted'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.palette().ok)
          Text(this.t('clipboard.permGrantedHint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
            .lineHeight(16)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .padding(12)
      .borderRadius(10)
      .backgroundColor(this.palette().okSoft)
      .border({ width: 1, color: this.palette().okLine })
      .alignItems(VerticalAlign.Center)
    } else {
      // Not granted: a red state pointing at the system setting (the request happens on its own
      // when the switch is turned on, so there is no button to click here).
      Row({ space: 10 }) {
        Text('●')
          .fontSize(10)
          .fontColor(this.palette().bad)

        Column({ space: 3 }) {
          Text(this.t('clipboard.permDenied'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.palette().bad)
          Text(this.t('clipboard.permDeniedHint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
            .lineHeight(16)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .padding(12)
      .borderRadius(10)
      .backgroundColor(this.palette().dangerSoft)
      .border({ width: 1, color: this.palette().bad })
      .alignItems(VerticalAlign.Center)
    }
  }

  @Builder
  mouseCard() {
    Column({ space: 16 }) {
      Row() {
        Column({ space: 3 }) {
          Text(this.t('computer.accept'))
            .fontSize(14)
            .fontColor(this.palette().text)
          Text(this.t('computer.acceptHint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.accept })
          .selectedColor(this.palette().accent)
          .onChange((on: boolean) => {
            this.accept = on;
            Store.setBool('acceptInput', on);
            const client = this.client;
            if (client !== null) {
              client.setAcceptInput(on);
            }
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Divider()
        .color(this.palette().strokeSoft)
        .strokeWidth(1)

      Column({ space: 4 }) {
        Row() {
          Text(this.t('computer.speed'))
            .fontSize(14)
            .fontColor(this.palette().text)
          Blank()
          Text(this.speed.toFixed(2) + '×')
            .fontSize(12)
            .fontColor(this.palette().accent)
            .fontFamily('monospace')
        }
        .width('100%')

        Slider({ value: this.speed, min: 0.25, max: 3, step: 0.25 })
          .width('100%')
          .selectedColor(this.palette().accent)
          .trackThickness(4)
          .onChange((value: number, mode: SliderChangeMode) => {
            // Apply while dragging so the pointer follows the slider, but write preferences only
            // when the drag settles: a `flush()` per frame is a disk write per frame.
            this.speed = value;
            const client = this.client;
            if (client !== null) {
              client.driven.speed = value;
            }
            if (mode !== SliderChangeMode.Moving) {
              Store.setNumber('speed', value);
            }
          })
      }
      .width('100%')

      Divider()
        .color(this.palette().strokeSoft)
        .strokeWidth(1)

      Column({ space: 4 }) {
        Row() {
          Text(this.t('computer.wheel'))
            .fontSize(14)
            .fontColor(this.palette().text)
          Blank()
          Text(this.wheelSpeed.toFixed(2) + '×')
            .fontSize(12)
            .fontColor(this.palette().accent)
            .fontFamily('monospace')
        }
        .width('100%')

        Slider({ value: this.wheelSpeed, min: 0.25, max: 3, step: 0.25 })
          .width('100%')
          .selectedColor(this.palette().accent)
          .trackThickness(4)
          .onChange((value: number, mode: SliderChangeMode) => {
            this.wheelSpeed = value;
            const client = this.client;
            if (client !== null) {
              client.driven.wheelSpeed = value;
            }
            if (mode !== SliderChangeMode.Moving) {
              Store.setNumber('wheelSpeed', value);
            }
          })
      }
      .width('100%')

      Row() {
        Column({ space: 3 }) {
          Text(this.t('computer.invert'))
            .fontSize(14)
            .fontColor(this.palette().text)
          Text(this.t('computer.invertHint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.invertScroll })
          .selectedColor(this.palette().accent)
          .onChange((on: boolean) => {
            this.invertScroll = on;
            Store.setBool('invertScroll', on);
            const client = this.client;
            if (client !== null) {
              client.driven.invertScroll = on;
            }
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette().surface)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().stroke })
    .shadow({ radius: 22, color: this.palette().shadow, offsetY: 8 })
  }

  @Builder
  keyboardCard() {
    Column({ space: 14 }) {
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Center,
        space: { main: LengthMetrics.vp(12), cross: LengthMetrics.vp(10) } }) {
        Column({ space: 3 }) {
          Text(this.t('computer.layout'))
            .fontSize(14)
            .fontColor(this.palette().text)
          Text(this.t('computer.layoutHint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
        }
        .alignItems(HorizontalAlign.Start)
        .constraintSize({ minWidth: 150 })

        Select(this.layoutOptions())
          .selected(this.layoutIndex())
          .value(this.layoutLabel())
          .height(34)
          .width(164)
          .constraintSize({ maxWidth: '100%' })
          .backgroundColor(this.palette().field)
          .fontColor(this.palette().text)
          .font({ size: 12 })
          .selectedOptionFontColor(this.palette().text)
          .onSelect((index: number) => {
            this.setKeyboardLayout(LAYOUTS[index].id);
          })
      }
      .width('100%')
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette().surface)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().stroke })
    .shadow({ radius: 22, color: this.palette().shadow, offsetY: 8 })
  }

  @Builder
  clipboardCard() {
    Column({ space: 14 }) {
      Row() {
        Column({ space: 3 }) {
          Text(this.t('clipboard.enable'))
            .fontSize(14)
            .fontColor(this.palette().text)
          Text(this.t('clipboard.hint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
            .lineHeight(16)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.clipboard })
          .selectedColor(this.palette().accent)
          .onChange((on: boolean) => this.setClipboard(on))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.clipboard) {
        this.clipboardAuth()

        if (!this.macClipboard) {
          Text(this.t('clipboard.macOff'))
            .fontSize(11)
            .fontColor(this.palette().warn)
            .lineHeight(16)
            .width('100%')
        }

        if (this.clipNote.length > 0) {
          Text(this.clipNote)
            .fontSize(11)
            .fontColor(this.palette().muted)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
      }
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette().surface)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().stroke })
    .shadow({ radius: 22, color: this.palette().shadow, offsetY: 8 })
  }

  @Builder
  notesCard() {
    Column({ space: 14 }) {
      this.cardTitle('notes.title')

      this.noteRow('notes.injection')
      this.noteRow('notes.wheel')
      this.noteRow('notes.command')
      this.noteRow('notes.sleep')
      this.noteRow('notes.window')
      this.noteRow('notes.layout')
      this.noteRow('notes.clipboard')
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette().surfaceDeep)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().strokeSoft })
    .shadow({ radius: 18, color: this.palette().shadow, offsetY: 6 })
  }

  @Builder
  pairOverlay() {
    Column() {
      Column({ space: 18 }) {
        Column({ space: 6 }) {
          Text(this.t('pair.title'))
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.palette().text)
          Text(this.t('pair.hint'))
            .fontSize(12)
            .fontColor(this.palette().dim)
            .textAlign(TextAlign.Center)
        }
        .alignItems(HorizontalAlign.Center)

        Row({ space: 8 }) {
          ForEach(this.code.split(''), (digit: string, index: number) => {
            Row() {
              Text(digit)
                .fontSize(26)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.palette().text)
            }
            .height(58)
            .layoutWeight(1)
            .borderRadius(12)
            .backgroundColor(this.palette().field)
            .border({ width: 1, color: this.palette().strokeStrong })
            .justifyContent(FlexAlign.Center)
            .alignItems(VerticalAlign.Center)
          }, (digit: string, index: number) => index.toString())
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)

        Text(this.t('pair.allow'))
          .fontSize(11)
          .fontColor(this.palette().muted)
          .textAlign(TextAlign.Center)
          .lineHeight(17)

        Row({ space: 10 }) {
          Button(this.t('pair.cancel'), { type: ButtonType.Normal, stateEffect: true })
            .layoutWeight(1)
            .height(44)
            .borderRadius(11)
            .backgroundColor(this.palette().button)
            .fontColor(this.palette().text)
            .fontSize(14)
            .id('pairCancel')
            .defaultFocus(true)
            .groupDefaultFocus(true)
            .onClick(() => this.cancelPair())
          Button(this.t('pair.confirm'), { type: ButtonType.Normal, stateEffect: true })
            .layoutWeight(1)
            .height(44)
            .borderRadius(11)
            .backgroundColor(this.palette().ok)
            .fontColor(this.palette().onOk)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .onClick(() => this.confirmPair())
        }
        .width('100%')
      }
      .width('100%')
      .constraintSize({ maxWidth: 420 })
      .padding(24)
      .backgroundColor(this.palette().surface)
      .borderRadius(22)
      .border({ width: 1, color: this.palette().strokeStrong })
      .shadow({ radius: 40, color: this.palette().shadowStrong, offsetY: 18 })
      // A focus group: while the dialog is up, Tab cycles between its buttons instead of walking
      // the page behind. PRIOR makes the group the first choice when focus is assigned.
      .focusScopeId('pairDialog', true)
      .focusScopePriority('pairDialog', FocusPriority.PRIOR)
      // A click on the card must not reach the scrim's dismiss handler below.
      .onClick(() => {})
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .backgroundColor(this.palette().scrim)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    // Clicking the scrim is the same as Cancel: the pairing attempt ends and can be started again.
    .onClick(() => this.cancelPair())
  }

  @Builder
  logPanel() {
    Column({ space: 8 }) {
      Row() {
        Text(this.t('log.title'))
          .fontSize(12)
          .fontColor(this.palette().dim)
        Blank()
        Text(this.showLog ? this.t('log.hide') : this.t('log.show'))
          .fontSize(12)
          .fontColor(this.palette().accent)
          .padding({ left: 8, right: 2, top: 2, bottom: 2 })
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event)) {
              this.toggleLog();
            }
          })
          .onClick(() => this.toggleLog())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.showLog) {
        Scroll() {
          Column({ space: 2 }) {
            if (this.logLines.length === 0) {
              Text(this.t('log.empty'))
                .fontSize(11)
                .fontColor(this.palette().muted)
                .width('100%')
            } else {
              ForEach(this.logLines, (line: string) => {
                Text(line)
                  .fontSize(10)
                  .fontColor(this.palette().dim)
                  .fontFamily('monospace')
                  .width('100%')
                  .textAlign(TextAlign.Start)
              }, (line: string, index: number) => index.toString() + line)
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .constraintSize({ maxHeight: 120 })
        .scrollBar(BarState.Auto)
        .padding(10)
        .backgroundColor(this.palette().inset)
        .borderRadius(10)
        .border({ width: 1, color: this.palette().strokeSoft })
        .align(Alignment.TopStart)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  detailsOverlay() {
    Column() {
      Column({ space: 16 }) {
        Column({ space: 4 }) {
          Text(this.t('problem.title'))
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.palette().text)
          Text(this.address.length > 0
            ? this.t('problem.at', [this.address, this.port])
            : this.t('problem.mac'))
            .fontSize(11)
            .fontColor(this.palette().muted)
        }
        .alignItems(HorizontalAlign.Start)

        Text(this.lastError.length > 0 ? this.lastError : this.message)
          .fontSize(13)
          .fontColor(this.palette().text)
          .lineHeight(19)
          .width('100%')
          .padding(12)
          .borderRadius(10)
          .backgroundColor(this.palette().inset)
          .border({ width: 1, color: this.palette().strokeSoft })

        Column({ space: 10 }) {
          this.noteRow('problem.running')
          this.noteRow('problem.network')
          this.noteRow('problem.pair')
          this.noteRow('problem.injection')
        }
        .width('100%')

        this.logPanel()

        Button(this.t('problem.close'), { type: ButtonType.Normal, stateEffect: true })
          .width('100%')
          .height(42)
          .borderRadius(11)
          .backgroundColor(this.palette().button)
          .fontColor(this.palette().text)
          .fontSize(14)
          .id('detailsClose')
          .defaultFocus(true)
          .groupDefaultFocus(true)
          .onClick(() => {
            this.closeDetails();
          })
      }
      .width('100%')
      .constraintSize({ maxWidth: 460 })
      .padding(22)
      .backgroundColor(this.palette().surface)
      .borderRadius(20)
      .border({ width: 1, color: this.palette().strokeStrong })
      .shadow({ radius: 36, color: this.palette().shadowStrong, offsetY: 16 })
      .focusScopeId('detailsDialog', true)
      .focusScopePriority('detailsDialog', FocusPriority.PRIOR)
      .onClick(() => {})
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .backgroundColor(this.palette().scrim)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    // Clicking the scrim closes the dialog, like the Close button.
    .onClick(() => {
      this.closeDetails();
    })
  }

  /** The 'Mac wants to send a file' dialog: receive it or refuse, before the offer times out. */
  @Builder
  askOverlay() {
    Column() {
      Column({ space: 18 }) {
        Column({ space: 6 }) {
          Text(this.t('files.askTitle'))
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.palette().text)
          Text(this.t('files.askHint', [
            this.hostName.length > 0 ? this.hostName : this.t('action.theMac'),
            this.askName,
            this.formatBytes(this.askSize)
          ]))
            .fontSize(12)
            .fontColor(this.palette().dim)
            .textAlign(TextAlign.Center)
            .lineHeight(18)
        }
        .alignItems(HorizontalAlign.Center)

        Row({ space: 10 }) {
          Button(this.t('files.askRefuse'), { type: ButtonType.Normal, stateEffect: true })
            .layoutWeight(1)
            .height(44)
            .borderRadius(11)
            .backgroundColor(this.palette().button)
            .fontColor(this.palette().text)
            .fontSize(14)
            .id('askRefuse')
            .defaultFocus(true)
            .groupDefaultFocus(true)
            .onClick(() => this.answerAsk(false))
          Button(this.t('files.askAccept'), { type: ButtonType.Normal, stateEffect: true })
            .layoutWeight(1)
            .height(44)
            .borderRadius(11)
            .backgroundColor(this.palette().ok)
            .fontColor(this.palette().onOk)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .onClick(() => this.answerAsk(true))
        }
        .width('100%')
      }
      .width('100%')
      .constraintSize({ maxWidth: 420 })
      .padding(24)
      .backgroundColor(this.palette().surface)
      .borderRadius(22)
      .border({ width: 1, color: this.palette().strokeStrong })
      .shadow({ radius: 40, color: this.palette().shadowStrong, offsetY: 18 })
      .focusScopeId('askDialog', true)
      .focusScopePriority('askDialog', FocusPriority.PRIOR)
      .onClick(() => {})
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .backgroundColor(this.palette().scrim)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    // A click on the scrim is a refusal, not an accidental acceptance.
    .onClick(() => this.answerAsk(false))
  }

  /** One clipboard record shown in full, scrollable and copyable, over the history. */
  @Builder
  clipPreviewOverlay() {
    Column() {
      Column({ space: 16 }) {
        Text(this.t('clipboard.viewTitle'))
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.palette().text)
          .width('100%')

        Scroll() {
          Text(this.clipPreview)
            .fontSize(13)
            .fontColor(this.palette().text)
            .lineHeight(20)
            .width('100%')
            .textAlign(TextAlign.Start)
            .copyOption(CopyOptions.LocalDevice)
        }
        .width('100%')
        .constraintSize({ maxHeight: 320 })
        .scrollBar(BarState.Auto)
        .align(Alignment.TopStart)
        .padding(12)
        .backgroundColor(this.palette().inset)
        .borderRadius(10)
        .border({ width: 1, color: this.palette().strokeSoft })

        Button(this.t('clipboard.close'), { type: ButtonType.Normal, stateEffect: true })
          .width('100%')
          .height(42)
          .borderRadius(11)
          .backgroundColor(this.palette().button)
          .fontColor(this.palette().text)
          .fontSize(14)
          .id('clipPreviewClose')
          .defaultFocus(true)
          .groupDefaultFocus(true)
          .onClick(() => {
            this.showClipPreview = false;
          })
      }
      .width('100%')
      .constraintSize({ maxWidth: 460 })
      .padding(22)
      .backgroundColor(this.palette().surface)
      .borderRadius(20)
      .border({ width: 1, color: this.palette().strokeStrong })
      .shadow({ radius: 36, color: this.palette().shadowStrong, offsetY: 16 })
      .focusScopeId('clipPreviewDialog', true)
      .focusScopePriority('clipPreviewDialog', FocusPriority.PRIOR)
      .onClick(() => {})
    }
    .width('100%')
    .height('100%')
    .padding(24)
    .backgroundColor(this.palette().scrim)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .onClick(() => {
      this.showClipPreview = false;
    })
  }

  /**
   * A settings section's heading: outside its card, top-left, bigger and bolder than a card
   * title, with the gradient marker.
   */
  @Builder
  sectionTitle(key: string, first: boolean) {
    Row({ space: 10 }) {
      Column()
        .width(5)
        .height(18)
        .borderRadius(3)
        .linearGradient({ angle: 180, colors: [[this.palette().accent, 0.0], [this.palette().accent2, 1.0]] })
        .accessibilityLevel('no')
      Text(this.t(key))
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.palette().text)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .margin({ top: first ? 0 : 28, bottom: 12 })
  }

  @Builder
  connectPage() {
    Column({ space: 18 }) {
      this.pairCard()

      GridRow({ columns: 12, gutter: 18 }) {
        GridCol({ span: { xs: 12, lg: 7 } }) {
          this.stepsCard()
        }
        GridCol({ span: { xs: 12, lg: 5 } }) {
          this.notesCard()
        }
      }
      .width('100%')
    }
    .width('100%')
    .constraintSize({ maxWidth: 1160 })
    .padding({ left: 24, right: 24, top: 26, bottom: 26 })
  }

  @Builder
  overviewPage() {
    Column({ space: 18 }) {
      this.statusHero()

      this.quickActionsCard()

      GridRow({ columns: 12, gutter: 18 }) {
        GridCol({ span: { xs: 12, lg: 6 } }) {
          this.overviewSendCard()
        }
        GridCol({ span: { xs: 12, lg: 6 } }) {
          this.overviewClipboardCard()
        }
      }
      .width('100%')
    }
    .width('100%')
    .constraintSize({ maxWidth: 1160 })
    .padding({ left: 24, right: 24, top: 26, bottom: 26 })
  }

  @Builder
  mousePage() {
    Column() {
      this.sectionTitle('mouse.section', true)
      this.mouseCard()

      this.sectionTitle('keyboard.section', false)
      this.keyboardCard()
    }
    .width('100%')
    .constraintSize({ maxWidth: 820 })
    .padding({ left: 24, right: 24, top: 26, bottom: 26 })
  }

  /** One remembered clipboard item: an arrow, the content, the direction, a pin and a Copy link. */
  @Builder
  clipRecordRow(rec: ClipRecord) {
    Row({ space: 10 }) {
      Text(rec.dir === 'out' ? '↑' : '↓')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(rec.dir === 'out' ? this.palette().accent : this.palette().ok)
        .width(24)
        .height(24)
        .textAlign(TextAlign.Center)
        .borderRadius(12)
        .backgroundColor(this.palette().strokeSoft)

      Column({ space: 3 }) {
        Text(rec.text)
          .fontSize(13)
          .fontColor(this.palette().text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.directionCaption(rec.dir, rec.peer) + ' · ' + this.formatRelative(rec.at))
          .fontSize(10)
          .fontColor(this.palette().muted)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      // The content opens the full-text dialog; the links beside it do their own jobs.
      .hoverEffect(HoverEffect.Highlight)
      .onClick(() => this.openClipPreview(rec))

      Text(rec.pinned ? '★' : '☆')
        .fontSize(13)
        .fontColor(rec.pinned ? this.palette().accent : this.palette().muted)
        .padding({ left: 4, right: 4, top: 2, bottom: 2 })
        .hoverEffect(HoverEffect.Highlight)
        .focusable(true)
        .focusBox(this.focusRing())
        .onKeyEvent((event: KeyEvent) => {
          if (this.activates(event)) {
            this.toggleClipPin(rec);
          }
        })
        .onClick(() => this.toggleClipPin(rec))

      Text(this.t('clipboard.copy'))
        .fontSize(12)
        .fontColor(this.palette().accent)
        .padding({ left: 8, right: 2, top: 2, bottom: 2 })
        .hoverEffect(HoverEffect.Highlight)
        .focusable(true)
        .focusBox(this.focusRing())
        .onKeyEvent((event: KeyEvent) => {
          if (this.activates(event)) {
            this.copyClipRecord(rec);
          }
        })
        .onClick(() => this.copyClipRecord(rec))

      Text(this.t('clipboard.delete'))
        .fontSize(12)
        .fontColor(this.palette().muted)
        .padding({ left: 8, right: 2, top: 2, bottom: 2 })
        .hoverEffect(HoverEffect.Highlight)
        .focusable(true)
        .focusBox(this.focusRing())
        .onKeyEvent((event: KeyEvent) => {
          if (this.activates(event)) {
            this.deleteClipRecord(rec);
          }
        })
        .onClick(() => this.deleteClipRecord(rec))
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(12)
    .backgroundColor(this.palette().inset)
    .border({
      width: 1,
      color: rec.pinned ? this.palette().accent : this.palette().strokeSoft
    })
    .alignItems(VerticalAlign.Center)
  }

  /** The clipboard history: every text that crossed the wire, newest first, with Copy links. */
  @Builder
  clipRecordsCard() {
    Column({ space: 10 }) {
      if (this.clipRecords.length > 0) {
        Row() {
          Blank()
          Text(this.t('clipboard.recordsClear'))
            .fontSize(12)
            .fontColor(this.palette().muted)
            .padding({ left: 8, right: 2, top: 2, bottom: 2 })
            .hoverEffect(HoverEffect.Highlight)
            .focusable(true)
            .focusBox(this.focusRing())
            .onKeyEvent((event: KeyEvent) => {
              if (this.activates(event)) {
                this.clearClipRecords();
              }
            })
            .onClick(() => this.clearClipRecords())
        }
        .width('100%')
      }
      if (this.clipRecords.length === 0) {
        Column({ space: 6 }) {
          Text(this.t('clipboard.recordsEmpty'))
            .fontSize(12)
            .fontColor(this.palette().muted)
          Text(this.t('clipboard.recordsEmptyHint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
        }
        .width('100%')
        .padding({ top: 20, bottom: 20 })
        .alignItems(HorizontalAlign.Center)
      } else {
        ForEach(this.clipRecords, (rec: ClipRecord) => {
          this.clipRecordRow(rec)
        }, (rec: ClipRecord) => rec.at + '/' + rec.dir + '/' + rec.pinned)
      }
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette().surface)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().stroke })
    .shadow({ radius: 22, color: this.palette().shadow, offsetY: 8 })
  }

  @Builder
  clipboardPage() {
    Column() {
      this.sectionTitle('clipboard.title', true)
      this.clipboardCard()

      this.sectionTitle('clipboard.records', false)
      this.clipRecordsCard()
    }
    .width('100%')
    .constraintSize({ maxWidth: 820 })
    .padding({ left: 24, right: 24, top: 26, bottom: 26 })
  }

  /** A transfer in flight (either direction), with its progress, inside the send card. */
  @Builder
  jobRow(job: FileJob) {
    Column({ space: 6 }) {
      Row() {
        Text(job.name)
          .fontSize(13)
          .fontColor(this.palette().text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(job.dir === 'in' ? '↓' : '↑')
          .fontSize(12)
          .fontColor(job.dir === 'in' ? this.palette().ok : this.palette().accent)
          .padding({ left: 6 })
          .accessibilityLevel('no')
        Text(this.t('files.state.' + job.state))
          .fontSize(11)
          .fontColor(this.jobStateColor(job.state))
          .padding({ left: 8 })
        if (this.jobCancellable(job)) {
          Text(this.t('files.cancel'))
            .fontSize(11)
            .fontColor(this.palette().muted)
            .padding({ left: 10, right: 2, top: 2, bottom: 2 })
            .hoverEffect(HoverEffect.Highlight)
            .focusable(true)
            .focusBox(this.focusRing())
            .onKeyEvent((event: KeyEvent) => {
              if (this.activates(event)) {
                this.cancelJob(job);
              }
            })
            .onClick(() => this.cancelJob(job))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      JobProgressView({
        job: job,
        barColor: this.jobStateColor(job.state),
        trackColor: this.palette().strokeSoft,
        textColor: this.palette().muted,
        noteColor: job.state === 'error' ? this.palette().bad : this.palette().muted
      })
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(12)
    .backgroundColor(this.palette().inset)
    .border({ width: 1, color: this.palette().strokeSoft })
  }

  /** One finished transfer in the history card: an arrow, the direction, and where it went. */
  @Builder
  recordRow(rec: TransferRecord) {
    Row({ space: 10 }) {
      Text(rec.dir === 'out' ? '↑' : '↓')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(rec.dir === 'out' ? this.palette().accent : this.palette().ok)
        .width(24)
        .height(24)
        .textAlign(TextAlign.Center)
        .borderRadius(12)
        .backgroundColor(this.palette().strokeSoft)

      Column({ space: 3 }) {
        Text(rec.name)
          .fontSize(13)
          .fontColor(this.palette().text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.dirCaption(rec) + ' · ' + this.formatBytes(rec.size) + ' · ' + this.formatRelative(rec.at))
          .fontSize(10)
          .fontColor(this.palette().muted)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (rec.dir === 'out' && rec.note.length > 0) {
          Text(rec.note)
            .fontSize(10)
            .fontColor(this.palette().muted)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (rec.dir === 'out') {
        Text(this.t('files.state.' + rec.state))
          .fontSize(11)
          .fontColor(this.jobStateColor(rec.state))
          .padding({ left: 8 })
      }
      if (rec.dir === 'in' && rec.path.length > 0) {
        Text(this.t('files.view'))
          .fontSize(12)
          .fontColor(this.palette().accent)
          .padding({ left: 8, right: 2, top: 2, bottom: 2 })
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event)) {
              this.viewInFolder(rec);
            }
          })
          .onClick(() => this.viewInFolder(rec))
      }
      Text(this.t('files.delete'))
        .fontSize(12)
        .fontColor(this.palette().muted)
        .padding({ left: 8, right: 2, top: 2, bottom: 2 })
        .hoverEffect(HoverEffect.Highlight)
        .focusable(true)
        .focusBox(this.focusRing())
        .onKeyEvent((event: KeyEvent) => {
          if (this.activates(event)) {
            this.deleteFileRecord(rec);
          }
        })
        .onClick(() => this.deleteFileRecord(rec))
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(12)
    .backgroundColor(this.palette().inset)
    .border({ width: 1, color: this.palette().strokeSoft })
    .alignItems(VerticalAlign.Center)
  }

  /** One of the history card's direction-filter choices. */
  @Builder
  filterChip(mode: string, key: string) {
    Text(this.t(key))
      .fontSize(11)
      .fontWeight(this.recordsFilter === mode ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.recordsFilter === mode ? this.palette().onAccent : this.palette().muted)
      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
      .borderRadius(12)
      .backgroundColor(this.recordsFilter === mode ? this.palette().accent : '#00000000')
      .hoverEffect(HoverEffect.Highlight)
      .focusable(true)
      .focusBox(this.focusRing())
      .onKeyEvent((event: KeyEvent) => {
        if (this.activates(event)) {
          this.recordsFilter = mode;
        }
      })
      .onClick(() => {
        this.recordsFilter = mode;
      })
  }

  /** The dedicated transfer-history area: every sent and received file, newest first. */
  @Builder
  recordsCard() {
    Column({ space: 10 }) {
      Row() {
        Row({ space: 4 }) {
          this.filterChip('all', 'files.filterAll')
          this.filterChip('in', 'files.filterIn')
          this.filterChip('out', 'files.filterOut')
        }
        .padding(3)
        .borderRadius(14)
        .backgroundColor(this.palette().chip)
        .border({ width: 1, color: this.palette().strokeSoft })
        .alignItems(VerticalAlign.Center)

        Blank()
          .layoutWeight(1)

        Text(this.t('files.recordsClear'))
          .fontSize(12)
          .fontColor(this.palette().muted)
          .padding({ left: 8, right: 2, top: 2, bottom: 2 })
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event)) {
              this.clearHistory();
            }
          })
          .onClick(() => this.clearHistory())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.records.length === 0) {
        Column({ space: 6 }) {
          Text(this.t('files.recordsEmpty'))
            .fontSize(12)
            .fontColor(this.palette().muted)
          Text(this.t('files.recordsEmptyHint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
        }
        .width('100%')
        .padding({ top: 20, bottom: 20 })
        .alignItems(HorizontalAlign.Center)
      } else if (this.filteredRecords().length === 0) {
        Text(this.t('files.filterEmpty'))
          .fontSize(11)
          .fontColor(this.palette().muted)
          .width('100%')
          .padding({ top: 14, bottom: 14 })
          .textAlign(TextAlign.Center)
      } else {
        ForEach(this.filteredRecords(), (rec: TransferRecord) => {
          this.recordRow(rec)
        }, (rec: TransferRecord) => rec.dir + '/' + rec.at + '/' + rec.name + '/' + rec.state)
      }
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette().surface)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().stroke })
    .shadow({ radius: 22, color: this.palette().shadow, offsetY: 8 })
  }

  @Builder
  sendCard() {
    Column({ space: 14 }) {
      Row() {
        Text(this.t('files.hint'))
          .fontSize(11)
          .fontColor(this.palette().muted)
          .lineHeight(16)
          .layoutWeight(1)
        Button(this.t('files.pick'), { type: ButtonType.Normal, stateEffect: true })
          .height(34)
          .borderRadius(9)
          .padding({ left: 14, right: 14 })
          .backgroundColor(this.palette().accent)
          .linearGradient({ angle: 120, colors: [[this.palette().accent, 0.0], [this.palette().accent2, 1.0]] })
          .fontColor(this.palette().onAccent)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .enabled(this.status === 'online')
          .opacity(this.status === 'online' ? 1 : 0.5)
          .onClick(() => this.pickAndSend())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(this.t('files.dropHere'))
        .fontSize(11)
        .fontColor(this.dragOver ? this.palette().accent : this.palette().muted)
        .width('100%')
        .padding({ top: this.dragOver ? 10 : 0, bottom: this.dragOver ? 10 : 0 })
        .textAlign(TextAlign.Center)
        .borderRadius(10)
        .backgroundColor(this.dragOver ? this.palette().accentSoft : '#00000000')
        .border({ width: 1, color: this.dragOver ? this.palette().accent : '#00000000' })

      ForEach(this.fileJobs, (job: FileJob) => {
        this.jobRow(job)
      }, (job: FileJob) => job.id + '/' + job.state)

      Divider()
        .color(this.palette().strokeSoft)
        .strokeWidth(1)

      Row() {
        Column({ space: 3 }) {
          Text(this.t('files.mouseFirst'))
            .fontSize(13)
            .fontColor(this.palette().text)
          Text(this.t('files.mouseFirstHint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.mouseFirst })
          .selectedColor(this.palette().accent)
          .onChange((on: boolean) => this.setMouseFirst(on))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Divider()
        .color(this.palette().strokeSoft)
        .strokeWidth(1)

      Row() {
        Column({ space: 3 }) {
          Text(this.t('files.sendLimit'))
            .fontSize(13)
            .fontColor(this.palette().text)
          Text(this.t('files.sendLimitHint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Text('−')
          .fontSize(16)
          .fontColor(this.palette().text)
          .width(34)
          .height(36)
          .textAlign(TextAlign.Center)
          .borderRadius(10)
          .backgroundColor(this.palette().button)
          .border({ width: 1, color: this.palette().stroke })
          .opacity(this.sendLimit <= 1 ? 0.5 : 1)
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event) && this.sendLimit > 1) {
              this.stepSendLimit(-1);
            }
          })
          .onClick(() => {
            if (this.sendLimit > 1) {
              this.stepSendLimit(-1);
            }
          })

        TextInput({ text: this.sendLimitText })
          .width(56)
          .height(36)
          .margin({ left: 6, right: 6 })
          .borderRadius(10)
          .backgroundColor(this.palette().field)
          .border({ width: 1, color: this.palette().stroke })
          .fontColor(this.palette().text)
          .fontSize(14)
          .textAlign(TextAlign.Center)
          .type(InputType.Number)
          .maxLength(2)
          .enterKeyType(EnterKeyType.Done)
          .onChange((value: string) => {
            this.sendLimitText = value;
          })
          .onSubmit(() => this.saveSendLimitText())
          .onBlur(() => this.saveSendLimitText())

        Text('+')
          .fontSize(16)
          .fontColor(this.palette().text)
          .width(34)
          .height(36)
          .textAlign(TextAlign.Center)
          .borderRadius(10)
          .backgroundColor(this.palette().button)
          .border({ width: 1, color: this.palette().stroke })
          .opacity(this.sendLimit >= 10 ? 0.5 : 1)
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event) && this.sendLimit < 10) {
              this.stepSendLimit(1);
            }
          })
          .onClick(() => {
            if (this.sendLimit < 10) {
              this.stepSendLimit(1);
            }
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette().surface)
    .borderRadius(20)
    .border({
      width: this.dragOver ? 2 : 1,
      color: this.dragOver ? this.palette().accent : this.palette().stroke
    })
    .shadow({ radius: 22, color: this.palette().shadow, offsetY: 8 })
    .onDragEnter(() => {
      this.dragOver = true;
    })
    .onDragLeave(() => {
      this.dragOver = false;
    })
    .onDrop((event: DragEvent) => {
      this.onFilesDrop(event);
    })
  }

  @Builder
  receiveCard() {
    Column({ space: 14 }) {
      Text(this.t('files.receiveHint'))
        .fontSize(11)
        .fontColor(this.palette().muted)
        .lineHeight(16)
        .width('100%')

      Row({ space: 14 }) {
        Column({ space: 3 }) {
          Text(this.t('files.location'))
            .fontSize(13)
            .fontColor(this.palette().text)
          Text(this.receiveLocationLabel())
            .fontSize(11)
            .fontColor(this.palette().muted)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.receiveMode === 'custom') {
          Text(this.t('files.locationReset'))
            .fontSize(12)
            .fontColor(this.palette().muted)
            .padding({ left: 8, right: 2, top: 2, bottom: 2 })
            .hoverEffect(HoverEffect.Highlight)
            .focusable(true)
            .focusBox(this.focusRing())
            .onKeyEvent((event: KeyEvent) => {
              if (this.activates(event)) {
                this.resetReceiveDir();
              }
            })
            .onClick(() => this.resetReceiveDir())
        }

        Text(this.t('files.locationChange'))
          .fontSize(12)
          .fontColor(this.palette().accent)
          .padding({ left: 8, right: 2, top: 2, bottom: 2 })
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event)) {
              this.pickReceiveDir();
            }
          })
          .onClick(() => this.pickReceiveDir())

        Text(this.t('files.openFolder'))
          .fontSize(12)
          .fontColor(this.palette().accent)
          .padding({ left: 8, right: 2, top: 2, bottom: 2 })
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event)) {
              this.openReceiveFolder();
            }
          })
          .onClick(() => this.openReceiveFolder())
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 11, bottom: 11 })
      .borderRadius(12)
      .backgroundColor(this.palette().inset)
      .border({ width: 1, color: this.palette().strokeSoft })
      .alignItems(VerticalAlign.Center)

      Row() {
        Column({ space: 3 }) {
          Text(this.t('files.askIncoming'))
            .fontSize(13)
            .fontColor(this.palette().text)
          Text(this.t('files.askIncomingHint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.askIncoming })
          .selectedColor(this.palette().accent)
          .onChange((on: boolean) => this.setAskIncoming(on))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette().surface)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().stroke })
    .shadow({ radius: 22, color: this.palette().shadow, offsetY: 8 })
  }

  @Builder
  filesPage() {
    Column() {
      this.sectionTitle('nav.files', true)
      this.sendCard()

      this.sectionTitle('files.receive', false)
      this.receiveCard()

      this.sectionTitle('files.records', false)
      this.recordsCard()
    }
    .width('100%')
    .constraintSize({ maxWidth: 820 })
    .padding({ left: 24, right: 24, top: 26, bottom: 26 })
  }

  @Builder
  nameCard() {
    Column({ space: 14 }) {
      Text(this.t('general.nameHint'))
        .fontSize(11)
        .fontColor(this.palette().muted)
        .width('100%')

      TextInput({ text: this.deviceName })
        .width('100%')
        .height(42)
        .borderRadius(10)
        .backgroundColor(this.palette().field)
        .border({ width: 1, color: this.palette().stroke })
        .fontColor(this.palette().text)
        .fontSize(14)
        .maxLength(64)
        .enterKeyType(EnterKeyType.Done)
        .onChange((value: string) => {
          this.deviceName = value;
        })
        .onSubmit(() => this.saveDeviceName())
        .onBlur(() => this.saveDeviceName())
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette().surface)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().stroke })
    .shadow({ radius: 22, color: this.palette().shadow, offsetY: 8 })
  }

  /** The records preferences on the General page: the shared keep-count and the exit wipe. */
  @Builder
  recordsSettingsCard() {
    Column({ space: 14 }) {
      Row() {
        Column({ space: 3 }) {
          Text(this.t('general.recordsLimit'))
            .fontSize(14)
            .fontColor(this.palette().text)
          Text(this.t('general.recordsLimitHint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Text('−')
          .fontSize(16)
          .fontColor(this.palette().text)
          .width(34)
          .height(36)
          .textAlign(TextAlign.Center)
          .borderRadius(10)
          .backgroundColor(this.palette().button)
          .border({ width: 1, color: this.palette().stroke })
          .opacity(this.historyLimit <= 1 ? 0.5 : 1)
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event) && this.historyLimit > 1) {
              this.stepHistoryLimit(-1);
            }
          })
          .onClick(() => {
            if (this.historyLimit > 1) {
              this.stepHistoryLimit(-1);
            }
          })

        TextInput({ text: this.historyLimitText })
          .width(56)
          .height(36)
          .margin({ left: 6, right: 6 })
          .borderRadius(10)
          .backgroundColor(this.palette().field)
          .border({ width: 1, color: this.palette().stroke })
          .fontColor(this.palette().text)
          .fontSize(14)
          .textAlign(TextAlign.Center)
          .type(InputType.Number)
          .maxLength(5)
          .enterKeyType(EnterKeyType.Done)
          .onChange((value: string) => {
            this.historyLimitText = value;
          })
          .onSubmit(() => this.saveHistoryLimit())
          .onBlur(() => this.saveHistoryLimit())

        Text('+')
          .fontSize(16)
          .fontColor(this.palette().text)
          .width(34)
          .height(36)
          .textAlign(TextAlign.Center)
          .borderRadius(10)
          .backgroundColor(this.palette().button)
          .border({ width: 1, color: this.palette().stroke })
          .opacity(this.historyLimit >= 10000 ? 0.5 : 1)
          .hoverEffect(HoverEffect.Highlight)
          .focusable(true)
          .focusBox(this.focusRing())
          .onKeyEvent((event: KeyEvent) => {
            if (this.activates(event) && this.historyLimit < 10000) {
              this.stepHistoryLimit(1);
            }
          })
          .onClick(() => {
            if (this.historyLimit < 10000) {
              this.stepHistoryLimit(1);
            }
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row() {
        Column({ space: 3 }) {
          Text(this.t('general.clearOnExit'))
            .fontSize(14)
            .fontColor(this.palette().text)
          Text(this.t('general.clearOnExitHint'))
            .fontSize(11)
            .fontColor(this.palette().muted)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.clearOnExit })
          .selectedColor(this.palette().accent)
          .onChange((on: boolean) => {
            this.clearOnExit = on;
            Store.setBool('clearHistoryOnExit', on);
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette().surface)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().stroke })
    .shadow({ radius: 22, color: this.palette().shadow, offsetY: 8 })
  }

  @Builder
  aboutCard() {
    Column({ space: 12 }) {
      Row() {
        Text(this.t('general.version'))
          .fontSize(13)
          .fontColor(this.palette().dim)
        Blank()
        Text(this.versionName.length > 0 ? this.versionName : '—')
          .fontSize(13)
          .fontColor(this.palette().text)
          .fontFamily('monospace')
      }
      .width('100%')

      Divider()
        .color(this.palette().strokeSoft)
        .strokeWidth(1)

      Row() {
        Text(this.t('general.protocol'))
          .fontSize(13)
          .fontColor(this.palette().dim)
        Blank()
        Text('v' + PROTOCOL_VERSION)
          .fontSize(13)
          .fontColor(this.palette().text)
          .fontFamily('monospace')
      }
      .width('100%')

      Divider()
        .color(this.palette().strokeSoft)
        .strokeWidth(1)

      Text(this.t('general.aboutText'))
        .fontSize(11)
        .fontColor(this.palette().muted)
        .lineHeight(17)
        .width('100%')
    }
    .width('100%')
    .padding(18)
    .backgroundColor(this.palette().surfaceDeep)
    .borderRadius(20)
    .border({ width: 1, color: this.palette().strokeSoft })
    .shadow({ radius: 18, color: this.palette().shadow, offsetY: 6 })
  }

  @Builder
  generalPage() {
    Column() {
      this.sectionTitle('appearance.title', true)
      this.appearanceCard()

      this.sectionTitle('general.name', false)
      this.nameCard()

      this.sectionTitle('general.records', false)
      this.recordsSettingsCard()

      this.sectionTitle('general.about', false)
      this.aboutCard()
    }
    .width('100%')
    .constraintSize({ maxWidth: 820 })
    .padding({ left: 24, right: 24, top: 26, bottom: 26 })
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .linearGradient({ angle: 165, colors: [[this.palette().bgTop, 0.0], [this.palette().bgBottom, 1.0]] })

      // Ambient glows: a faint accent tint top-right, accent2 bottom-left, fading to nothing.
      Column()
        .width(720)
        .height(720)
        .radialGradient({ center: [360, 360], radius: 360,
          colors: [[this.palette().glowA, 0.0], ['#00000000', 1.0]] })
        .offset({ x: 430, y: -310 })
        .accessibilityLevel('no')

      Column()
        .width(640)
        .height(640)
        .radialGradient({ center: [320, 320], radius: 320,
          colors: [[this.palette().glowB, 0.0], ['#00000000', 1.0]] })
        .offset({ x: -470, y: 390 })
        .accessibilityLevel('no')

      Row() {
        this.sidebar()

        Scroll() {
          Column() {
            if (this.page === 'overview') {
              this.overviewPage()
            } else if (this.page === 'connect') {
              this.connectPage()
            } else if (this.page === 'mouse') {
              this.mousePage()
            } else if (this.page === 'clipboard') {
              this.clipboardPage()
            } else if (this.page === 'files') {
              this.filesPage()
            } else {
              this.generalPage()
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Center)
        }
        .layoutWeight(1)
        .height('100%')
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.None)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')

      if (this.showCode && this.code.length === 6) {
        this.pairOverlay()
      }

      if (this.showDetails) {
        this.detailsOverlay()
      }

      if (this.showAsk) {
        this.askOverlay()
      }

      if (this.showClipPreview) {
        this.clipPreviewOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }
}

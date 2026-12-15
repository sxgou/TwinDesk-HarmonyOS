// TwinDesk clipboard text.
//
// Receiving is uncomplicated: `clip` carries {text} and writing it to the system pasteboard needs
// no permission. Sending needs to read the pasteboard, which `ohos.permission.READ_PASTEBOARD`
// guards. On a PC/2in1 the app can hold that permission (a restricted one, declared in
// module.json5 and requested at runtime when the share switch is turned on): the system grants
// it silently and it stays granted, so copies made here reach the Mac by themselves —
// `persistent` marks that state. `setPersistent()` is the bridge between the page's permission
// request and the watcher.
//
// The protocol's optional fields are sent the conservative way: text only, no pictures, no queue.
// Images from the Mac are ignored, and an incoming copy is remembered so it is not echoed back.

import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { Msg, T, utf8 } from './Protocol';
import { Log } from './Log';
import { Store } from './Store';

/** TwinDesk's own limit for clipboard text (UTF-8 bytes). */
export const CLIP_MAX_BYTES: number = 256 * 1024;

/** A history record only keeps items up to this size; larger ones still sync but are not kept. */
const CLIP_RECORD_MAX_BYTES: number = 8 * 1024;

/** One clipboard-history row: what went where, and the text to copy back. */
export class ClipRecord {
  text: string = '';
  /** 'out' (sent to the Mac) or 'in' (applied here from the Mac). */
  dir: string = 'in';
  at: number = 0;
  /** The Mac involved, for the direction caption. */
  peer: string = '';
  /** A pinned record floats to the top and survives the limit and the clear button. */
  pinned: boolean = false;
}

/** A clipboard record as it sits in the settings. */
class StoredClip {
  text: string = '';
  dir: string = 'in';
  at: number = 0;
  peer: string = '';
  pinned: boolean = false;
}

export class ClipboardSync {
  private send: (msg: Msg) => void;
  /** The user's switch; off means neither direction. */
  enabled: boolean = false;
  /** The persistent READ_PASTEBOARD grant is active: no Paste click is needed. */
  persistent: boolean = false;
  /** Apply the Mac's copies here. */
  receive: boolean = true;
  /** The Mac's last clip.policy: false means it does not take ours. */
  peerAccepts: boolean = true;
  /** A session is open; automatic sends go nowhere while this is false. */
  connected: boolean = false;
  /** UI feedback: 'policy' (on/off), 'received', 'sent', 'error' (with a message). */
  onEvent: (kind: string, detail: string) => void = (kind: string, detail: string) => {};
  /** The clipboard history, newest first; the page copies this on every change. */
  records: ClipRecord[] = [];
  /** The history changed; the page refreshes its copy. */
  onRecords: () => void = () => {};

  private lastApplied: string = '';
  private lastSent: string = '';
  private watching: boolean = false;
  private onPasteboardUpdate: () => void = () => {
    this.autoSend();
  };

  constructor(send: (msg: Msg) => void) {
    this.send = send;
    this.loadRecords();
  }

  /** True for messages this module owns, so the driven side does not see them. */
  handle(msg: Msg): boolean {
    switch (msg.t) {
      case T.CLIP_POLICY: {
        const off = msg.accept === false;
        this.peerAccepts = !off;
        this.onEvent('policy', off ? 'off' : 'on');
        return true;
      }
      case T.CLIP_REQUEST:
        // The Mac lost focus and asks for the newest copy. The watcher sends it automatically.
        return true;
      case T.CLIP:
        this.onClip(msg.text ?? '');
        return true;
      case T.CLIP_IMAGE:
      case T.CLIP_IMAGE_PART:
        // Text only: the Mac's pictures are not applied.
        return true;
      default:
        return false;
    }
  }

  setEnabled(on: boolean): void {
    if (on === this.enabled) {
      return;
    }
    this.enabled = on;
    if (!on) {
      this.stopWatching();
    }
    this.sendPolicy();
    if (on) {
      // Best effort without the Paste click: on a device where reading is already permitted this
      // arms the watcher and no button is needed.
      this.arm();
    }
  }

  /**
   * The page asked the system for the persistent clipboard-read permission and this is the
   * answer. A `true` arms the watcher right away: with the permission held, the read works and
   * every copy goes to the Mac without a Paste click. A `false` falls back to the Paste control.
   */
  setPersistent(on: boolean): void {
    this.persistent = on;
    if (on && this.enabled) {
      this.arm();
      this.requestFromPeer();
    }
  }

  /**
   * Tries to start watching. With the persistent permission held this works; without it
   * HarmonyOS refuses the read and the page shows the not-allowed state.
   */
  async arm(): Promise<boolean> {
    if (!this.enabled) {
      return false;
    }
    if (this.watching) {
      return true;
    }
    try {
      await pasteboard.getSystemPasteboard().getData();
    } catch (err) {
      return false;
    }
    return this.startWatching();
  }

  /** A session is ready: tell the Mac what this side accepts. */
  onWelcome(): void {
    this.connected = true;
    this.peerAccepts = true;
    this.sendPolicy();
    if (this.enabled) {
      // Keep watching and ask the Mac for its current copy; the page shows the state if it fails.
      this.arm();
      this.requestFromPeer();
    }
  }

  /** The session closed: stop counting copies as sent until the next welcome. */
  onClosed(): void {
    this.connected = false;
  }

  private sendPolicy(): void {
    const msg = new Msg(T.CLIP_POLICY);
    msg.accept = this.enabled && this.receive;
    msg.images = false;
    msg.queue = false;
    this.send(msg);
  }

  private onClip(text: string): void {
    if (!this.enabled || !this.receive || text.length === 0) {
      return;
    }
    if (text === this.lastApplied || text === this.lastSent) {
      return;
    }
    if (utf8(text).length > CLIP_MAX_BYTES) {
      Log.add('Ignored a clipboard item over ' + Math.round(CLIP_MAX_BYTES / 1024) + ' KB');
      return;
    }
    // Remember it before setData: its own pasteboard update event must not echo it back.
    this.lastApplied = text;
    this.apply(text);
  }

  private apply(text: string): void {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        Log.add('Clipboard: applied ' + text.length + ' characters from the other computer');
        this.onEvent('received', text.length.toString());
        this.rememberClip(text, 'in');
      }).catch((err: BusinessError) => {
        Log.add('Could not write the clipboard: ' + err.message);
        this.onEvent('error', err.message);
      });
    } catch (err) {
      const reason = (err as BusinessError).message;
      Log.add('Could not create the clipboard item: ' + reason);
      this.onEvent('error', reason);
    }
  }

  private sendText(text: string): boolean {
    if (!this.connected) {
      return false;
    }
    if (text.length === 0 || text === this.lastSent || text === this.lastApplied) {
      return false;
    }
    if (utf8(text).length > CLIP_MAX_BYTES) {
      Log.add('Did not send a clipboard item over ' + Math.round(CLIP_MAX_BYTES / 1024) + ' KB');
      return false;
    }
    const msg = new Msg(T.CLIP);
    msg.text = text;
    this.send(msg);
    this.lastSent = text;
    Log.add('Clipboard: sent ' + text.length + ' characters to the other computer');
    this.onEvent('sent', text.length.toString());
    this.rememberClip(text, 'out');
    return true;
  }

  /**
   * With the read permission held, watch the system clipboard so copies made on this PC go to
   * the Mac by themselves. A refused read stops the watch and asks the page to re-request.
   */
  private startWatching(): boolean {
    if (this.watching) {
      return true;
    }
    try {
      pasteboard.getSystemPasteboard().on('update', this.onPasteboardUpdate);
      this.watching = true;
      Log.add('Clipboard: automatic sending is on for this run');
      this.onEvent('armed', '');
      return true;
    } catch (err) {
      Log.add('Could not watch the clipboard: ' + (err as BusinessError).message);
      return false;
    }
  }

  private stopWatching(): void {
    if (!this.watching) {
      return;
    }
    this.watching = false;
    try {
      pasteboard.getSystemPasteboard().off('update', this.onPasteboardUpdate);
    } catch (err) {
      // It may already be gone after the app was backgrounded.
    }
  }

  private async autoSend(): Promise<void> {
    if (!this.connected || !this.enabled || !this.peerAccepts || !this.watching) {
      return;
    }
    let text = '';
    try {
      const data = await pasteboard.getSystemPasteboard().getData();
      text = data.getPrimaryText();
    } catch (err) {
      // The grant ended (its setting changed): stop and ask the page to re-request.
      this.stopWatching();
      Log.add('Clipboard read ended: ' + (err as BusinessError).message);
      this.onEvent('manual', '');
      return;
    }
    this.sendText(text);
  }

  /**
   * Asks the Mac to send its current clipboard (TwinDesk answers with a `clip` if it changed). This
   * also fetches a copy made before this session or before Clipboard was switched on here.
   */
  requestFromPeer(): boolean {
    if (!this.enabled) {
      return false;
    }
    this.send(new Msg(T.CLIP_REQUEST));
    return true;
  }

  /** How many clipboard records to keep; one setting shared with the file history. */
  clipLimit(): number {
    const limit = Store.number('historyLimit', 20);
    return limit > 0 ? limit : 20;
  }

  /** The shared records limit changed: re-apply it to what is kept right now. */
  applyLimit(): void {
    this.trimToLimit();
    this.saveRecords();
    this.onRecords();
  }

  /**
   * Trims the history to the limit. Pinned records are immune: the oldest unpinned one goes
   * first, and a history of nothing but pinned records keeps its length.
   */
  private trimToLimit(): void {
    let dropped = false;
    while (this.records.length > this.clipLimit()) {
      let victim = -1;
      for (let i = this.records.length - 1; i >= 0; i--) {
        if (!this.records[i].pinned) {
          victim = i;
          break;
        }
      }
      if (victim < 0) {
        break;
      }
      this.records.splice(victim, 1);
      dropped = true;
    }
    if (dropped) {
      this.sortRecords();
    }
  }

  /** Pinned records first, then the rest, each group newest first. */
  private sortRecords(): void {
    this.records.sort((a: ClipRecord, b: ClipRecord): number => {
      if (a.pinned !== b.pinned) {
        return a.pinned ? -1 : 1;
      }
      return b.at - a.at;
    });
  }

  /** Pins (or unpins) one record: a pinned record floats up and survives limits and clears. */
  setPinned(rec: ClipRecord, pinned: boolean): void {
    for (const item of this.records) {
      if (item.text === rec.text && item.at === rec.at) {
        item.pinned = pinned;
        break;
      }
    }
    this.sortRecords();
    this.saveRecords();
    this.onRecords();
    Log.add('Clipboard: ' + (pinned ? 'pinned' : 'unpinned') + ' a record');
  }

  /** Removes one record from the history; the others stay. */
  deleteRecord(rec: ClipRecord): void {
    this.records = this.records.filter((item: ClipRecord): boolean =>
      !(item.text === rec.text && item.at === rec.at));
    this.saveRecords();
    this.onRecords();
  }

  /** Puts a history record's text back on the system clipboard without echoing it to the Mac. */
  copyRecord(text: string): boolean {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      // Remember it before setData: its own pasteboard update must not be sent back to the Mac.
      this.lastApplied = text;
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        Log.add('Clipboard: put ' + text.length + ' characters back from the history');
      }).catch((err: BusinessError) => {
        Log.add('Could not write the clipboard: ' + err.message);
        this.onEvent('error', err.message);
      });
      return true;
    } catch (err) {
      Log.add('Could not create the clipboard item: ' + (err as BusinessError).message);
      return false;
    }
  }

  /** Wipes the clipboard history; pinned records are kept, as their pin promises. */
  clearRecords(): void {
    this.records = this.records.filter((rec: ClipRecord): boolean => rec.pinned);
    this.saveRecords();
    this.onRecords();
    Log.add('Clipboard history cleared');
  }

  private peerName(): string {
    const host = Store.host();
    return host !== null ? host.name : 'Other computer';
  }

  private loadRecords(): void {
    const out: ClipRecord[] = [];
    try {
      const list = JSON.parse(Store.text('clipList', '[]')) as StoredClip[];
      for (const item of list) {
        if (typeof item.text === 'string' && item.text.length > 0) {
          const rec = new ClipRecord();
          rec.text = item.text;
          rec.dir = item.dir === 'out' ? 'out' : 'in';
          rec.at = typeof item.at === 'number' ? item.at : 0;
          rec.peer = typeof item.peer === 'string' ? item.peer : '';
          rec.pinned = item.pinned === true;
          out.push(rec);
        }
      }
    } catch (err) {
      // A corrupt record list must not take the sync down with it.
      Log.add('Could not load the clipboard history: ' + (err as BusinessError).message);
    }
    this.records = out;
    this.sortRecords();
  }

  private rememberClip(text: string, dir: string): void {
    if (utf8(text).length > CLIP_RECORD_MAX_BYTES) {
      return; // Too big to keep; it still synced.
    }
    const known = this.records.find((rec: ClipRecord): boolean => rec.text === text);
    if (known !== undefined) {
      // A repeat of any record (pinned ones included) refreshes it and moves it up.
      known.at = Date.now();
      known.dir = dir;
    } else {
      const rec = new ClipRecord();
      rec.text = text;
      rec.dir = dir;
      rec.at = Date.now();
      rec.peer = this.peerName();
      this.records.unshift(rec);
    }
    this.sortRecords();
    this.trimToLimit();
    this.saveRecords();
    this.onRecords();
  }

  private saveRecords(): void {
    const list: StoredClip[] = [];
    for (const rec of this.records) {
      const item = new StoredClip();
      item.text = rec.text;
      item.dir = rec.dir;
      item.at = rec.at;
      item.peer = rec.peer;
      item.pinned = rec.pinned;
      list.push(item);
    }
    Store.setText('clipList', JSON.stringify(list));
  }
}

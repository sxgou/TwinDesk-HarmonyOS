// TwinDesk file sharing over the session: `file.offer` / `file.accept` / `file.chunk` /
// `file.end` / `file.done`, mirroring shared/protocol.js.
//
// Sending reads files the picker handed over (a `file://` URI is opened directly), streams
// 64 KiB base64 chunks and closes with the running SHA-256; the Mac answers where the file
// landed. Incoming files land in the user's chosen folder — staged in the app's cache and
// copied in once complete, because a picker folder only opens files that already exist —
// or, by default, the TwinDesk folder in Downloads; never the app's own storage. An
// unwritable destination refuses the transfer instead.
//
// A batch (a multi-file Send or paste on the Mac) shares one `batch` id across its offers;
// each offer's `rel` keeps the folders it had at the Mac, and once every file has finished
// the receiver answers `files.done`. A `file.cancel` with `pause` ends a sender's batch
// quietly, without that answer.

import { Environment, fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { base64, hex, Msg, randomHex, T } from './Protocol';
import { Store } from './Store';
import { Log } from './Log';

/** The protocol's chunk size (base64 of 64 KiB stays under the 16 MiB frame limit). */
const CHUNK: number = 64 * 1024;
/**
 * Pacing for streaming out. A gap after each chunk keeps the socket queue shallow, so the ping
 * (and the Mac's mouse events) never sit behind megabytes of file data: a rising RTT means the
 * link is saturating, so the gap grows; a healthy RTT narrows it back.
 */
const PACE_MIN_MS: number = 2;
const PACE_MAX_MS: number = 40;
/** The cap under 'transfer speed first': the gap stays small so the pipe stays full. */
const PACE_MAX_FAST_MS: number = 10;
const PACE_HIGH_RTT_MS: number = 80;
const PACE_LOW_RTT_MS: number = 40;
const ACCEPT_TIMEOUT_MS: number = 30000;
const DONE_TIMEOUT_MS: number = 60000;
/** The protocol's largest file (16 TiB); an offer above it is refused as 'too_big'. */
const FILE_MAX_BYTES: number = 16 * 1024 * 1024 * 1024 * 1024;
/** A batch path deeper than this is flattened to its last segments, so a hostile rel cannot go deep. */
const MAX_REL_DEPTH: number = 8;

/** A transfer in flight (either direction) as the send card shows it; @Observed so the progress view can follow it in place. */
@Observed
export class FileJob {
  readonly id: string;
  name: string;
  /** 'out' (this PC sends) or 'in' (the Mac sends). */
  dir: string = 'out';
  size: number = 0;
  sent: number = 0;
  /** The smoothed live rate while streaming, in bytes per second. */
  speed: number = 0;
  /** When the job started, so records sort across directions. */
  at: number = 0;
  /** queued | offering | sending | ending | done | cancelled | refused | error */
  state: string = 'offering';
  /** Where the Mac saved it, or why it failed. */
  note: string = '';

  constructor(id: string, name: string) {
    this.id = id;
    this.name = name;
  }
}

export class ReceivedFile {
  name: string;
  size: number = 0;
  at: number = 0;
  /** Where the file landed: a real path (Downloads) or a folder-URI child (a picked folder). */
  path: string = '';
  /** The Mac that sent it, for the direction caption. */
  peer: string = '';

  constructor(name: string) {
    this.name = name;
  }
}

/**
 * One row of the transfer-history card: a received file (dir 'in') or a finished send
 * (dir 'out'). Live send progress lives in FileJob and the send card, not here.
 */
export class TransferRecord {
  name: string;
  /** 'out' (sent to the Mac) or 'in' (received from it). */
  dir: string = 'in';
  size: number = 0;
  at: number = 0;
  /** How it ended: done, cancelled, refused or error. */
  state: string = 'done';
  /** Where a received file landed ('' for outgoing), a real path or a folder-URI child. */
  path: string = '';
  /** The other side's name, for the direction caption. */
  peer: string = '';
  /** Where the Mac saved a sent file. */
  note: string = '';

  constructor(name: string) {
    this.name = name;
  }
}

/** A received-file record kept in the settings: files in the picked folder cannot be re-listed (fs takes sandbox paths only at this API level), so their records travel in the preferences. */
class StoredReceived {
  name: string = '';
  path: string = '';
  size: number = 0;
  at: number = 0;
  peer: string = '';
}

/** A sent-file record kept in the settings, so the history survives a restart. */
class StoredSent {
  name: string = '';
  size: number = 0;
  at: number = 0;
  peer: string = '';
  note: string = '';
  state: string = 'done';
}

/** An outgoing job waiting for (or in) its transfer. */
class PendingOut {
  job: FileJob;
  /** The picker URI, so a send stopped by a fallen limit can be offered again later. */
  uri: string;
  file: fs.File;
  acceptTimer: number = -1;
  doneTimer: number = -1;

  constructor(job: FileJob, uri: string, file: fs.File) {
    this.job = job;
    this.uri = uri;
    this.file = file;
  }
}

/** An incoming transfer being assembled. */
class IncomingIn {
  id: string;
  name: string;
  size: number;
  path: string;
  file: fs.File;
  md: cryptoFramework.Md;
  /** The cleaned path inside the receive folder: a batch keeps the Mac's folder structure. */
  rel: string;
  /** Its batch id, '' for a lone Send from the Mac's menus. */
  batch: string;
  /**
   * True while the bytes go to a sandbox temp first: a picker folder only opens files that
   * already exist, so the finished temp is copied into it (fs.copy) when the end arrives.
   */
  temp: boolean;
  /** The live row the send card shows while the file streams in. */
  job: FileJob;
  got: number = 0;
  /** Hash updates are chained so chunks are digested in arrival order. */
  chain: Promise<void> = Promise.resolve();
  /** Repaint state: the progress row refreshes at ~10 Hz, not per chunk. */
  paintedAt: number = 0;
  paintedGot: number = 0;
  speed: number = 0;

  constructor(id: string, name: string, size: number, path: string, file: fs.File,
    md: cryptoFramework.Md, temp: boolean, job: FileJob, rel: string, batch: string) {
    this.id = id;
    this.name = name;
    this.size = size;
    this.path = path;
    this.file = file;
    this.md = md;
    this.temp = temp;
    this.job = job;
    this.rel = rel;
    this.batch = batch;
  }
}

/** A send waiting for a free slot under the 'files at once' limit. */
class QueuedOut {
  uri: string;
  job: FileJob;

  constructor(uri: string, job: FileJob) {
    this.uri = uri;
    this.job = job;
  }
}

/** An offer waiting for the user's yes or no ('ask before receiving' is on). */
class PendingAsk {
  id: string;
  name: string;
  size: number;
  rel: string;
  /** Its batch id, '' for a lone file. */
  batch: string;
  timer: number = -1;

  constructor(id: string, name: string, size: number, rel: string, batch: string) {
    this.id = id;
    this.name = name;
    this.size = size;
    this.rel = rel;
    this.batch = batch;
  }
}

/**
 * A batch arriving from the Mac. The receiver counts every offer that reaches a terminal
 * state (landed, refused or cancelled) and answers files.done when all `count` are done.
 */
class IncomingBatch {
  batch: string;
  count: number;
  done: number = 0;
  ok: number = 0;
  /** The folder the batch landed in, reported back in files.done. */
  where: string;

  constructor(batch: string, count: number, where: string) {
    this.batch = batch;
    this.count = count;
    this.where = where;
  }
}

/** An incoming transfer that was successfully opened, with its destination and hasher. */
class OpenedIncoming {
  path: string;
  file: fs.File;
  md: cryptoFramework.Md;
  temp: boolean;

  constructor(path: string, file: fs.File, md: cryptoFramework.Md, temp: boolean) {
    this.path = path;
    this.file = file;
    this.md = md;
    this.temp = temp;
  }
}

function decodeB64(text: string): Uint8Array {
  return new util.Base64Helper().decodeSync(text);
}

/** No path separators, no traversals, a sane length. */
function sanitizeName(name: string): string {
  let clean = name.replace(new RegExp('[/\\\\:*?"<>|]', 'g'), '_');
  if (clean.length > 180) {
    clean = clean.substring(0, 180);
  }
  if (clean === '' || clean === '.' || clean === '..') {
    clean = 'file';
  }
  return clean;
}

/**
 * The safe relative path an offer's `rel` becomes: every folder kept, each segment cleaned
 * like a name, traversals dropped, the depth capped, and the file's own name as fallback.
 */
function sanitizeRel(rel: string, name: string): string {
  const parts: string[] = [];
  const raw = rel.length > 0 ? rel : name;
  for (const piece of raw.split('/')) {
    if (piece.length === 0 || piece === '.' || piece === '..') {
      continue;
    }
    parts.push(sanitizeName(piece));
  }
  if (parts.length === 0) {
    return name;
  }
  const kept = parts.length > MAX_REL_DEPTH + 1 ? parts.slice(parts.length - MAX_REL_DEPTH - 1) : parts;
  return kept.join('/');
}

function nameFromUri(uri: string): string {
  const noQuery = uri.split('?')[0];
  const last = noQuery.substring(noQuery.lastIndexOf('/') + 1);
  let decoded = last;
  try {
    decoded = decodeURIComponent(last);
  } catch (err) {
    // Keep the raw form; sanitizeName still makes it safe.
  }
  return sanitizeName(decoded);
}

export class FileTransfer {
  private send: (msg: Msg) => void;
  /** The page copies these into its state on every change. */
  jobs: FileJob[] = [];
  received: ReceivedFile[] = [];
  /** The merged, newest-first transfer history the records card renders. */
  history: TransferRecord[] = [];
  onChange: () => void = () => {};
  /**
   * Finished transfers and location trouble, reported to the page: 'received' (a file landed,
   * detail is its path), 'sent' (the Mac confirmed, detail is where it landed), 'locationLost'
   * (the saved custom folder stopped answering and was dropped).
   */
  onEvent: (kind: string, name: string, size: number, detail: string) => void =
    (kind: string, name: string, size: number, detail: string) => {};

  private pending: Map<string, PendingOut> = new Map<string, PendingOut>();
  private incoming: Map<string, IncomingIn> = new Map<string, IncomingIn>();
  /** Batches still collecting their files, keyed by the Mac's batch id. */
  private batches: Map<string, IncomingBatch> = new Map<string, IncomingBatch>();
  /** Offers held back for the user's answer while 'ask before receiving' is on. */
  private asks: Map<string, PendingAsk> = new Map<string, PendingAsk>();
  /** Sends waiting for a free slot under the 'files at once' limit. */
  private outQueue: QueuedOut[] = [];
  /** File bytes moved since the session opened, for the connection stats. */
  sessionSent: number = 0;
  sessionGot: number = 0;

  constructor(send: (msg: Msg) => void, rttNow: () => number = () => 0) {
    this.send = send;
    this.rttNow = rttNow;
  }

  /** The session's current ping, for pacing the outgoing stream. */
  private rttNow: () => number = () => 0;

  private wait(ms: number): Promise<void> {
    return new Promise<void>((resolve: (value: void) => void) => {
      setTimeout(resolve, ms);
    });
  }

  /**
   * Where incoming files land by default: the TwinDesk folder in the user's Downloads
   * (a 2in1/PC capability).
   */
  private dir(): string {
    try {
      return Environment.getUserDownloadDir() + '/TwinDesk';
    } catch (err) {
      return '';
    }
  }

  /** The folder picked earlier through the picker, '' when the default is in force. */
  private customDirUri(): string {
    return Store.text('receiveDirUri', '');
  }

  /**
   * Where received files go right now: 'custom' (a picker folder) or 'download'. This is
   * read straight from the settings: fs has no URI-capable probe at this API level
   * (listFileSync takes sandbox paths only, statSync takes URIs from API 22), so whether
   * the folder still answers shows up when a file is actually opened in it — and a folder
   * that cannot be woken up at launch is dropped by the page, from the activation result.
   */
  locationMode(): string {
    if (this.customDirUri().length > 0) {
      return 'custom';
    }
    return 'download';
  }

  /** The TwinDesk folder in the user's Downloads (sandbox-mapped path). */
  downloadDirPath(): string {
    return this.dir();
  }

  /** Creates the receive folder so it is there before the first file arrives. */
  ensureDir(): void {
    const dir = this.dir();
    if (dir.length === 0) {
      return;
    }
    try {
      fs.mkdirSync(dir, true);
    } catch (err) {
      // Exists already: fine.
    }
  }

  private changed(): void {
    try {
      this.rebuildHistory();
    } catch (err) {
      // The history is cosmetic; a broken record must never break the transfer flow around it.
      Log.add('Could not rebuild the history: ' + (err as Error).message);
    }
    this.onChange();
  }

  /** The shared records limit changed: rebuild so the new cap applies right away. */
  applyHistoryLimit(): void {
    this.changed();
  }

  /** A session opened: the byte counters describe this connection, not the app's whole run. */
  resetSessionStats(): void {
    this.sessionSent = 0;
    this.sessionGot = 0;
  }

  /** The paired Mac's name, for the direction captions. */
  private peerName(): string {
    const host = Store.host();
    return host !== null ? host.name : 'Other computer';
  }

  /** How many transfer records to keep; 20 unless the setting says otherwise. */
  private historyLimit(): number {
    const limit = Store.number('historyLimit', 20);
    return limit > 0 ? limit : 20;
  }

  /** Rebuilds the transfer history (received files and finished sends), newest first. */
  private rebuildHistory(): void {
    const out: TransferRecord[] = [];
    for (const file of this.received) {
      const rec = new TransferRecord(file.name);
      rec.dir = 'in';
      rec.size = file.size;
      rec.at = file.at;
      rec.path = file.path;
      rec.state = 'done';
      rec.peer = file.peer.length > 0 ? file.peer : this.peerName();
      out.push(rec);
    }
    for (const item of this.loadSent()) {
      const rec = new TransferRecord(item.name);
      rec.dir = 'out';
      rec.size = item.size;
      rec.at = item.at;
      rec.note = item.note;
      rec.state = item.state;
      rec.peer = item.peer;
      out.push(rec);
    }
    out.sort((a: TransferRecord, b: TransferRecord): number => b.at - a.at);
    while (out.length > this.historyLimit()) {
      out.pop();
    }
    this.history = out;
  }

  /**
   * Wipes the transfer history: the persisted records and the view. The files themselves stay
   * on disk; a cleared marker hides the ones in Downloads that the next scan would re-list.
   */
  clearHistory(): void {
    Store.clear('receivedList');
    Store.clear('sentList');
    Store.clear('hiddenReceived');
    Store.setNumber('historyClearedAt', Date.now());
    this.received = [];
    this.rebuildHistory();
    this.onChange();
    Log.add('Transfer history cleared');
  }

  /** The Downloads paths whose records were deleted one by one, so a scan skips them. */
  private hiddenReceived(): string[] {
    try {
      return JSON.parse(Store.text('hiddenReceived', '[]')) as string[];
    } catch (err) {
      return [];
    }
  }

  /**
   * Deletes one history record. Sent records leave the persisted list; a record of a file the
   * scan found on disk (Downloads) cannot be un-listed, so its path is hidden from the next
   * scan instead — the file itself stays where it is.
   */
  deleteRecord(rec: TransferRecord): void {
    if (rec.dir === 'out') {
      let list: StoredSent[] = [];
      try {
        list = JSON.parse(Store.text('sentList', '[]')) as StoredSent[];
      } catch (err) {
        list = [];
      }
      const kept = list.filter((item: StoredSent): boolean =>
        !(item.name === rec.name && item.at === rec.at && item.size === rec.size));
      if (kept.length !== list.length) {
        Store.setText('sentList', JSON.stringify(kept));
      }
      this.changed();
      return;
    }
    let list: StoredReceived[] = [];
    try {
      list = JSON.parse(Store.text('receivedList', '[]')) as StoredReceived[];
    } catch (err) {
      list = [];
    }
    const kept = list.filter((item: StoredReceived): boolean => !(item.path === rec.path && item.at === rec.at));
    if (kept.length !== list.length) {
      // It was a record of a file in the picked folder: dropping it is enough.
      Store.setText('receivedList', JSON.stringify(kept));
      this.changed();
      return;
    }
    if (rec.path.length > 0) {
      // It was listed from disk: hide the path so the next scan does not bring it back.
      const hidden = this.hiddenReceived();
      if (hidden.indexOf(rec.path) < 0) {
        hidden.push(rec.path);
        Store.setText('hiddenReceived', JSON.stringify(hidden));
      }
      this.scan();
    }
  }

  /** Lists what earlier runs received, so the page starts honest. */
  scan(): void {
    const out: ReceivedFile[] = [];
    const custom = this.customDirUri();
    if (custom.length > 0) {
      this.loadCustomReceived(custom, out);
    }
    this.scanInto(this.dir(), out);
    out.sort((a: ReceivedFile, b: ReceivedFile): number => b.at - a.at);
    this.received = out;
    this.changed();
  }

  private scanInto(dir: string, out: ReceivedFile[], depth: number = 0): void {
    // Files that predate the last history clear, and ones whose record was deleted, are gone.
    const clearedAt = Store.number('historyClearedAt', 0);
    const hidden = this.hiddenReceived();
    try {
      for (const name of fs.listFileSync(dir)) {
        const path = dir + '/' + name;
        try {
          const stat = fs.statSync(path);
          if (stat.isDirectory()) {
            // A batch's folders live inside the receive folder: list what they hold too.
            if (depth < MAX_REL_DEPTH) {
              this.scanInto(path, out, depth + 1);
            }
          } else if (stat.mtime * 1000 > clearedAt && hidden.indexOf(path) < 0) {
            const file = new ReceivedFile(name);
            file.size = stat.size;
            file.at = stat.mtime * 1000;
            file.path = path;
            out.push(file);
          }
        } catch (err) {
          // A file that vanished mid-scan is skipped.
        }
      }
    } catch (err) {
      // No directory (or no permission) there: nothing to add.
    }
  }

  /** Offers picker URIs to the Mac, at most 'files at once' at a time; the rest queue up. */
  async sendUris(uris: string[]): Promise<void> {
    let added = false;
    for (const uri of uris) {
      const job = new FileJob(randomHex(8), nameFromUri(uri));
      job.state = 'queued';
      job.at = Date.now();
      // The batch shows in pick order: the file going out sits on top and the rest queue
      // beneath it, each in the order it will leave.
      this.jobs.push(job);
      this.outQueue.push(new QueuedOut(uri, job));
      added = true;
    }
    if (added) {
      this.changed();
    }
    this.pumpOut();
  }

  /** How many files may travel to the Mac at once; 2 unless the setting says otherwise. */
  private sendLimit(): number {
    const limit = Store.number('maxParallelSends', 2);
    return limit >= 1 ? limit : 2;
  }

  /**
   * The 'files at once' limit changed: queued sends start right away, and sends that no
   * longer fit stop and queue again — the oldest ones keep going, the newest go back.
   */
  applySendLimit(): void {
    const started: PendingOut[] = [];
    this.pending.forEach((entry: PendingOut) => {
      if (entry.job.state === 'offering' || entry.job.state === 'sending') {
        started.push(entry);
      }
    });
    let excess = started.length - this.sendLimit();
    while (excess > 0 && started.length > 0) {
      const entry = started.pop();
      if (entry === undefined) {
        break;
      }
      this.requeueOut(entry);
      excess--;
    }
    this.pumpOut();
    this.changed();
  }

  /**
   * A started send no longer fits the limit: the Mac drops its half-finished copy and the
   * file returns to the head of the queue, to start over once a slot is free again.
   */
  private requeueOut(entry: PendingOut): void {
    const job = entry.job;
    const cancel = new Msg(T.FILE_CANCEL);
    cancel.id = job.id;
    this.send(cancel);
    this.closePending(job.id);
    job.state = 'queued';
    job.sent = 0;
    job.speed = 0;
    job.note = '';
    this.outQueue.unshift(new QueuedOut(entry.uri, job));
    Log.add('The send limit fell; ' + job.name + ' queues again');
  }

  /** Starts queued sends while slots under the limit are free. */
  private pumpOut(): void {
    while (this.outQueue.length > 0 && this.pending.size < this.sendLimit()) {
      const next = this.outQueue.shift();
      if (next === undefined) {
        break;
      }
      this.offerOut(next);
    }
  }

  /** Replays the records of files that landed in the picked folder in earlier runs. */
  private loadCustomReceived(custom: string, out: ReceivedFile[]): void {
    try {
      const list = JSON.parse(Store.text('receivedList', '[]')) as StoredReceived[];
      for (const item of list) {
        // A record written before a field existed misses it; every field is re-checked so an
        // older record can never poison the history with an undefined value.
        if (typeof item.name === 'string' && typeof item.path === 'string' &&
          item.path.indexOf(custom) === 0) {
          const file = new ReceivedFile(item.name);
          file.size = typeof item.size === 'number' ? item.size : 0;
          file.at = typeof item.at === 'number' ? item.at : 0;
          file.path = item.path;
          file.peer = typeof item.peer === 'string' ? item.peer : '';
          out.push(file);
        }
      }
    } catch (err) {
      // Nothing remembered (or a corrupt record): fine.
    }
  }

  /** Keeps a record of a file that landed in the picked folder, so it stays listed after a restart. */
  private rememberCustomReceived(path: string, name: string, size: number, custom: string): void {
    if (path.indexOf(custom) !== 0) {
      return;
    }
    let list: StoredReceived[] = [];
    try {
      list = JSON.parse(Store.text('receivedList', '[]')) as StoredReceived[];
    } catch (err) {
      list = [];
    }
    const item = new StoredReceived();
    item.name = name;
    item.path = path;
    item.size = size;
    item.at = Date.now();
    item.peer = this.peerName();
    list.unshift(item);
    while (list.length > this.historyLimit()) {
      list.pop();
    }
    Store.setText('receivedList', JSON.stringify(list));
  }

  /** The persisted sent-file records, newest first, re-checked field by field. */
  private loadSent(): StoredSent[] {
    const out: StoredSent[] = [];
    try {
      const list = JSON.parse(Store.text('sentList', '[]')) as StoredSent[];
      for (const item of list) {
        const clean = new StoredSent();
        clean.name = typeof item.name === 'string' ? item.name : '';
        clean.size = typeof item.size === 'number' ? item.size : 0;
        clean.at = typeof item.at === 'number' ? item.at : 0;
        clean.peer = typeof item.peer === 'string' ? item.peer : '';
        clean.note = typeof item.note === 'string' ? item.note : '';
        clean.state = typeof item.state === 'string' && item.state.length > 0 ? item.state : 'done';
        out.push(clean);
      }
    } catch (err) {
      // Nothing remembered (or a corrupt record): fine.
    }
    return out;
  }

  /** Keeps a record of a file the Mac took over, so the history survives a restart. */
  private rememberSent(job: FileJob): void {
    let list: StoredSent[] = [];
    try {
      list = JSON.parse(Store.text('sentList', '[]')) as StoredSent[];
    } catch (err) {
      list = [];
    }
    const item = new StoredSent();
    item.name = job.name;
    item.size = job.size;
    item.at = Date.now();
    item.peer = this.peerName();
    item.note = job.note;
    item.state = job.state;
    list.unshift(item);
    while (list.length > this.historyLimit()) {
      list.pop();
    }
    Store.setText('sentList', JSON.stringify(list));
  }

  /** Drops a finished job from the live list: its history row takes over from here. */
  private removeJob(id: string): void {
    this.jobs = this.jobs.filter((job: FileJob): boolean => job.id !== id);
  }

  /**
   * A send reached a terminal state (done, cancelled, refused or failed): it leaves the send
   * card and becomes a history record showing how it ended.
   */
  private retireOut(job: FileJob): void {
    this.rememberSent(job);
    this.removeJob(job.id);
  }

  /** Takes a queued send into the air: opens the file and offers it to the Mac. */
  private offerOut(item: QueuedOut): void {
    const job = item.job;
    let file: fs.File | null = null;
    try {
      file = fs.openSync(item.uri, fs.OpenMode.READ_ONLY);
      const stat = fs.statSync(file.fd);
      job.size = stat.size;
    } catch (err) {
      job.state = 'error';
      job.note = (err as Error).message;
      this.retireOut(job);
      this.changed();
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (closeErr) {
          // Already closed.
        }
      }
      return;
    }
    const opened = file;
    const id = job.id;
    job.state = 'offering';
    const entry = new PendingOut(job, item.uri, opened);
    this.pending.set(id, entry);
    entry.acceptTimer = setTimeout(() => {
      if (job.state === 'offering') {
        job.state = 'error';
        job.note = 'timeout';
        this.dropPending(id);
        this.retireOut(job);
        this.changed();
        Log.add('The other computer did not accept ' + job.name + ' in time');
      }
    }, ACCEPT_TIMEOUT_MS);
    const offer = new Msg(T.FILE_OFFER);
    offer.id = id;
    offer.name = job.name;
    offer.size = job.size;
    offer.index = 1;
    offer.count = 1;
    this.send(offer);
    this.changed();
    Log.add('Offered ' + job.name + ' (' + job.size + ' bytes) to the other computer');
  }

  /** True for messages this module owns, so nothing else sees them. */
  handle(msg: Msg): boolean {
    switch (msg.t) {
      case T.FILE_ACCEPT: {
        const entry = this.pending.get(msg.id ?? '');
        if (entry !== undefined) {
          clearTimeout(entry.acceptTimer);
          entry.acceptTimer = -1;
          // A repeat accept (the Mac's retry or resume attempt) must not start a second stream:
          // two loops would interleave their chunks and the Mac would reject them as out of
          // order. Only an offered, not yet streaming job reacts to an accept at all.
          if (entry.job.state === 'offering') {
            this.streamOut(entry);
          } else {
            Log.add('Ignored a repeat accept for ' + entry.job.name + ' (' + entry.job.state + ')');
          }
        }
        return true;
      }
      case T.FILE_REFUSE: {
        const entry = this.pending.get(msg.id ?? '');
        if (entry !== undefined) {
          entry.job.state = 'refused';
          this.dropPending(msg.id ?? '');
          this.retireOut(entry.job);
          this.changed();
        }
        return true;
      }
      case T.FILE_DONE: {
        const entry = this.pending.get(msg.id ?? '');
        if (entry !== undefined) {
          clearTimeout(entry.doneTimer);
          entry.doneTimer = -1;
          if (msg.ok === true) {
            entry.job.state = 'done';
            entry.job.note = msg.path ?? '';
            // The finished job becomes a persisted record; the live row is retired.
            this.retireOut(entry.job);
            this.onEvent('sent', entry.job.name, entry.job.size, msg.path ?? '');
          } else {
            entry.job.state = 'error';
            entry.job.note = msg.error ?? '';
            Log.add('The other computer rejected ' + entry.job.name + ' after ' +
              Math.round(entry.job.sent / 1024) + ' KB: ' + (msg.error ?? 'unknown error'));
            this.retireOut(entry.job);
          }
          this.dropPending(msg.id ?? '');
          this.changed();
        }
        return true;
      }
      case T.FILE_OFFER:
        this.onOffer(msg);
        return true;
      case T.FILE_CHUNK:
        this.onChunk(msg);
        return true;
      case T.FILE_END:
        this.onEnd(msg);
        return true;
      case T.FILE_CANCEL:
        this.onCancel(msg.id ?? '', msg.pause === true);
        return true;
      case T.FILES_DONE:
        // The batch-level ack; per-file results already updated the jobs.
        return true;
      default:
        return false;
    }
  }

  /**
   * Cancels a job in flight. An outgoing one tells the Mac to drop its half-finished copy; an
   * incoming one drops this side's partial file and tells the Mac to stop sending. Finished and
   * already-cancelled jobs are left alone.
   */
  cancelJob(id: string): void {
    // A queued send never reached the wire: retire it without telling the Mac.
    for (let i = 0; i < this.outQueue.length; i++) {
      const item = this.outQueue[i];
      if (item.job.id === id) {
        this.outQueue.splice(i, 1);
        item.job.state = 'cancelled';
        this.retireOut(item.job);
        this.changed();
        return;
      }
    }
    const entry = this.pending.get(id);
    if (entry !== undefined) {
      entry.job.state = 'cancelled';
      this.dropPending(id);
      const cancel = new Msg(T.FILE_CANCEL);
      cancel.id = id;
      this.send(cancel);
      this.retireOut(entry.job);
      this.changed();
      return;
    }
    const inc = this.incoming.get(id);
    if (inc !== undefined) {
      this.incoming.delete(id);
      try {
        fs.closeSync(inc.file);
        fs.unlinkSync(inc.path);
      } catch (err) {
        // Best effort cleanup of the partial file.
      }
      const cancel = new Msg(T.FILE_CANCEL);
      cancel.id = id;
      this.send(cancel);
      inc.job.state = 'cancelled';
      this.removeJob(id);
      // The Mac's sender counts a cancelled file against its batch, and still waits for this
      // side's files.done, so the batch has to advance here as well.
      this.batchStep(inc.batch, false);
      this.changed();
      Log.add('Cancelled receiving ' + inc.name);
    }
  }

  private async streamOut(entry: PendingOut): Promise<void> {
    const job = entry.job;
    job.state = 'sending';
    this.changed();
    // The user's priority: 'smooth' lets the gap grow wide so the pointer stays responsive;
    // 'fast' caps it low, favouring throughput over mouse smoothness.
    const paceMax = Store.text('transferPriority', 'smooth') === 'fast' ? PACE_MAX_FAST_MS : PACE_MAX_MS;
    try {
      const md = cryptoFramework.createMd('SHA256');
      const buf = new ArrayBuffer(CHUNK);
      let seq = 0;
      let pace = PACE_MIN_MS;
      let painted = 0;
      let paintedAt = Date.now();
      let paintedSent = 0;
      while (job.sent < job.size) {
        // A cancel removes the entry from the map; the loop stops instead of streaming on.
        if (this.pending.get(job.id) !== entry) {
          return;
        }
        const n = fs.readSync(entry.file.fd, buf);
        if (n <= 0) {
          break;
        }
        const bytes = new Uint8Array(buf.slice(0, n));
        await md.update({ data: bytes });
        const chunk = new Msg(T.FILE_CHUNK);
        chunk.id = job.id;
        chunk.seq = seq;
        chunk.data = base64(bytes);
        this.send(chunk);
        job.sent += n;
        this.sessionSent += n;
        seq++;
        // Pacing: follow the ping. The wait also yields the main thread between the base64 and
        // masking work of each chunk, so mouse events keep flowing while a file streams out.
        const rtt = this.rttNow();
        if (rtt > PACE_HIGH_RTT_MS) {
          pace = Math.min(pace + 1, paceMax);
        } else if (rtt > 0 && rtt < PACE_LOW_RTT_MS && pace > PACE_MIN_MS) {
          pace--;
        }
        await this.wait(pace);
        // Repaint the progress at ~10 Hz; per-chunk renders flood the page during a fast stream.
        const now = Date.now();
        if (now - painted >= 100) {
          // The live rate: an average over the window, smoothed so the number does not flicker.
          const dt = now - paintedAt;
          if (dt > 0) {
            const rate = (job.sent - paintedSent) * 1000 / dt;
            job.speed = job.speed > 0 ? job.speed * 0.6 + rate * 0.4 : rate;
          }
          paintedAt = now;
          paintedSent = job.sent;
          painted = now;
          this.changed();
        }
      }
      if (this.pending.get(job.id) !== entry) {
        return;
      }
      const digest = await md.digest();
      const end = new Msg(T.FILE_END);
      end.id = job.id;
      end.sha256 = hex(digest.data);
      this.send(end);
      job.state = 'ending';
      this.changed();
      entry.doneTimer = setTimeout(() => {
        if (job.state === 'ending') {
          job.state = 'error';
          job.note = 'timeout';
          this.dropPending(job.id);
          this.retireOut(job);
          this.changed();
        }
      }, DONE_TIMEOUT_MS);
    } catch (err) {
      if (this.pending.get(job.id) === entry) {
        job.state = 'error';
        job.note = (err as Error).message;
        this.dropPending(job.id);
        this.retireOut(job);
        this.changed();
      }
    }
  }

  private dropPending(id: string): void {
    this.closePending(id);
    // A finished send frees a slot: queued sends may start now.
    this.pumpOut();
  }

  /** Timer and file-handle cleanup as an outgoing entry leaves the pending map. */
  private closePending(id: string): void {
    const entry = this.pending.get(id);
    if (entry === undefined) {
      return;
    }
    if (entry.acceptTimer >= 0) {
      clearTimeout(entry.acceptTimer);
    }
    if (entry.doneTimer >= 0) {
      clearTimeout(entry.doneTimer);
    }
    try {
      fs.closeSync(entry.file);
    } catch (err) {
      // Already closed.
    }
    this.pending.delete(id);
  }

  private sendRefuse(id: string, why: string): void {
    const refuse = new Msg(T.FILE_REFUSE);
    refuse.id = id;
    refuse.why = why;
    this.send(refuse);
  }

  /** Whether the user wants to confirm every incoming file before it starts. */
  private askIncoming(): boolean {
    return Store.bool('askBeforeReceive', false);
  }

  /**
   * Opens the destination and accepts the offer: the live row joins the send card, and chunks
   * stream in from here.
   */
  private startIncoming(id: string, name: string, size: number, rel: string, batch: string): void {
    const opened = this.openIncoming(rel, id);
    if (opened === null) {
      this.sendRefuse(id, 'storage');
      this.batchStep(batch, false);
      Log.add('Could not receive ' + name + ': no writable folder');
      return;
    }
    const job = new FileJob(id, name);
    job.dir = 'in';
    job.size = size;
    job.at = Date.now();
    job.state = 'sending';
    this.jobs.unshift(job);
    this.incoming.set(id, new IncomingIn(id, name, size, opened.path, opened.file,
      opened.md, opened.temp, job, rel, batch));
    const accept = new Msg(T.FILE_ACCEPT);
    accept.id = id;
    this.send(accept);
    this.changed();
    Log.add('Receiving ' + name + (opened.temp ? ' (staged)' : ' into ' + opened.path));
  }

  /** The user answered the 'receive this?' dialog. */
  answerIncoming(id: string, accept: boolean): void {
    const ask = this.asks.get(id);
    if (ask === undefined) {
      return;
    }
    if (ask.timer >= 0) {
      clearTimeout(ask.timer);
    }
    this.asks.delete(id);
    if (accept) {
      this.startIncoming(id, ask.name, ask.size, ask.rel, ask.batch);
    } else {
      this.sendRefuse(id, 'declined');
      this.batchStep(ask.batch, false);
      Log.add('Refused ' + ask.name);
    }
  }

  private onOffer(msg: Msg): void {
    const id = msg.id ?? '';
    if (id.length === 0 || this.incoming.has(id) || this.asks.has(id)) {
      return;
    }
    const name = sanitizeName(msg.name ?? 'file');
    const size = Number(msg.size);
    // A batch is only a batch when the Mac names it and counts at least one file in it.
    const batch = typeof msg.batch === 'string' ? msg.batch : '';
    const count = Number(msg.count);
    const batched = batch.length > 0 && Number.isInteger(count) && count >= 1;
    if (batch.length > 0 && !batched) {
      this.sendRefuse(id, 'bad_message');
      Log.add('Refused ' + name + ': malformed batch');
      return;
    }
    // The same bounds the Mac's own receiver enforces: a finite size inside the protocol cap.
    if (!Number.isFinite(size) || size < 0 || size > FILE_MAX_BYTES) {
      this.sendRefuse(id, 'too_big');
      this.batchStep(batch, false);
      Log.add('Refused ' + name + ' (' + size + ' bytes)');
      return;
    }
    const rel = sanitizeRel(msg.rel ?? '', name);
    // Count the offer now, even if the user is asked first: a decline finishes its slot too.
    if (batched) {
      this.batchFor(batch, count);
    }
    if (this.askIncoming()) {
      // Hold the offer for the user's answer; the Mac's own accept timeout still applies.
      const ask = new PendingAsk(id, name, size, rel, batched ? batch : '');
      this.asks.set(id, ask);
      ask.timer = setTimeout(() => {
        if (this.asks.get(id) === ask) {
          this.asks.delete(id);
          this.batchStep(ask.batch, false);
          this.onEvent('askTimeout', ask.name, 0, id);
          Log.add('Nobody answered about ' + ask.name + ' in time');
        }
      }, ACCEPT_TIMEOUT_MS);
      this.onEvent('ask', name, size, id);
      Log.add('Asking whether to receive ' + name);
      return;
    }
    this.startIncoming(id, name, size, rel, batched ? batch : '');
  }

  /** Where received files land right now, as the Mac's files.done reports it back. */
  private receiveLocation(): string {
    const custom = this.customDirUri();
    return custom.length > 0 ? custom : this.dir();
  }

  /** Registers a batch's first offer (later offers only widen the expected count). */
  private batchFor(batch: string, count: number): IncomingBatch {
    const known = this.batches.get(batch);
    if (known !== undefined) {
      if (count > known.count) {
        known.count = count;
      }
      return known;
    }
    const added = new IncomingBatch(batch, count, this.receiveLocation());
    this.batches.set(batch, added);
    return added;
  }

  /**
   * One file of a batch reached a terminal state: landed (ok) or not. When every file has
   * finished, answer files.done — the Mac's sender keeps its batch open until then.
   */
  private batchStep(batch: string, ok: boolean): void {
    if (batch.length === 0) {
      return;
    }
    const b = this.batches.get(batch);
    if (b === undefined) {
      return;
    }
    b.done++;
    if (ok) {
      b.ok++;
    }
    if (b.done < b.count) {
      return;
    }
    this.batches.delete(batch);
    const done = new Msg(T.FILES_DONE);
    done.batch = batch;
    done.ok = b.ok === b.count;
    done.where = b.where;
    done.files = b.ok;
    this.send(done);
    Log.add('Batch ' + batch + ' finished: ' + b.ok + '/' + b.count + ' files');
  }

  /** The app's cache, where a transfer into the picked folder is staged. */
  private cacheDir(): string {
    const context = Store.context;
    return context !== null ? context.cacheDir : '';
  }

  /**
   * Prepares an incoming transfer: with a picked folder the bytes go to a sandbox temp
   * first and are copied in when the transfer ends (a picker folder only opens files that
   * already exist — fs.copy is what creates inside it); without one they stream straight
   * into Downloads/TwinDesk.
   */
  private openIncoming(rel: string, id: string): OpenedIncoming | null {
    const custom = this.customDirUri();
    const cache = this.cacheDir();
    if (custom.length > 0 && cache.length > 0) {
      const tempPath = cache + '/' + id + '.part';
      try {
        const file = fs.openSync(tempPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
        const md = cryptoFramework.createMd('SHA256');
        return new OpenedIncoming(tempPath, file, md, true);
      } catch (err) {
        Log.add('Could not stage ' + rel + ': ' + (err as Error).message);
        // Fall through to the direct fallback below.
      }
    }
    const download = this.dir();
    if (download.length === 0) {
      return null;
    }
    try {
      fs.mkdirSync(download, true);
    } catch (err) {
      // Exists already.
    }
    return this.openIn(download, rel);
  }

  /** Creates the folders above `path`; a batch's rel may name folders that do not exist yet. */
  private ensureParent(path: string): void {
    const at = path.lastIndexOf('/');
    if (at <= 0) {
      return;
    }
    try {
      fs.mkdirSync(path.substring(0, at), true);
    } catch (err) {
      // Exists already (or cannot be made: open below reports it).
    }
  }

  /**
   * The relative path `rel` takes inside `dir`, timestamping only the file's own name when a
   * file is already there, so its folders stay as the Mac had them.
   */
  private freeName(dir: string, rel: string): string {
    try {
      const probe = fs.openSync(dir + '/' + rel, fs.OpenMode.READ_ONLY);
      try {
        fs.closeSync(probe);
      } catch (err) {
        // Already closed.
      }
    } catch (err) {
      return rel;
    }
    const at = rel.lastIndexOf('/');
    const base = at >= 0 ? rel.substring(0, at + 1) : '';
    const name = at >= 0 ? rel.substring(at + 1) : rel;
    return base + Date.now() + '-' + name;
  }

  /** Streams a relative path straight into `dir` (a real path), renaming on a collision. */
  private openIn(dir: string, rel: string): OpenedIncoming | null {
    const path = dir + '/' + this.freeName(dir, rel);
    this.ensureParent(path);
    try {
      const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      const md = cryptoFramework.createMd('SHA256');
      return new OpenedIncoming(path, file, md, false);
    } catch (err) {
      Log.add('Could not create ' + rel + ' in the receive location: ' + (err as Error).message);
      return null;
    }
  }

  /**
   * Moves a finished staging temp into the picked folder (fs.copy creates inside a picker
   * folder, where openSync cannot), falling back to Downloads/TwinDesk. A batch's folders
   * are recreated when the picked folder takes them; a flat file name is the fallback.
   */
  private async placeTemp(inc: IncomingIn): Promise<string> {
    const custom = this.customDirUri();
    if (custom.length > 0) {
      const paths = [inc.rel];
      if (inc.rel !== inc.name) {
        paths.push(inc.name);
      }
      for (const rel of paths) {
        const finalName = this.freeName(custom, rel);
        const dest = custom + '/' + finalName;
        this.ensureParent(dest);
        try {
          await fs.copy(fileUri.getUriFromPath(inc.path), dest);
          return dest;
        } catch (err) {
          Log.add('Could not place ' + rel + ' into the receive folder: ' + (err as Error).message);
        }
      }
    }
    const download = this.dir();
    if (download.length === 0) {
      return '';
    }
    try {
      fs.mkdirSync(download, true);
    } catch (err) {
      // Exists already.
    }
    const finalName = this.freeName(download, inc.rel);
    const dest = download + '/' + finalName;
    this.ensureParent(dest);
    try {
      fs.copyFileSync(inc.path, dest);
    } catch (err) {
      Log.add('Could not place ' + inc.rel + ' into Downloads: ' + (err as Error).message);
      return '';
    }
    return dest;
  }

  /** Ends a broken incoming transfer: drops the partial, tells the Mac, counts the batch. */
  private abortIncoming(inc: IncomingIn, error: string): void {
    this.incoming.delete(inc.id);
    try {
      fs.closeSync(inc.file);
      fs.unlinkSync(inc.path);
    } catch (err) {
      // Best effort cleanup of the partial file.
    }
    inc.job.state = 'error';
    inc.job.note = error;
    this.removeJob(inc.id);
    const done = new Msg(T.FILE_DONE);
    done.id = inc.id;
    done.ok = false;
    done.error = error;
    this.send(done);
    this.batchStep(inc.batch, false);
    this.changed();
    Log.add('Gave up on ' + inc.name + ': ' + error);
  }

  private onChunk(msg: Msg): void {
    const inc = this.incoming.get(msg.id ?? '');
    if (inc === undefined) {
      return;
    }
    let bytes: Uint8Array;
    try {
      bytes = decodeB64(msg.data ?? '');
    } catch (err) {
      this.abortIncoming(inc, 'bad_chunk');
      return;
    }
    // The offer declared the size; data beyond it is a broken or hostile sender.
    if (inc.got + bytes.length > inc.size) {
      this.abortIncoming(inc, 'size mismatch');
      return;
    }
    try {
      // A decoded chunk may be a view into a larger buffer; hand the kit exactly its bytes.
      const buffer = bytes.slice().buffer as ArrayBuffer;
      fs.writeSync(inc.file.fd, buffer);
      inc.chain = inc.chain.then(() => inc.md.update({ data: bytes }));
      inc.got += bytes.length;
      this.sessionGot += bytes.length;
      // Repaint the incoming progress at ~10 Hz: per-chunk renders flood the page.
      const now = Date.now();
      if (now - inc.paintedAt >= 100) {
        const dt = now - inc.paintedAt;
        const rate = dt > 0 ? (inc.got - inc.paintedGot) * 1000 / dt : 0;
        inc.speed = inc.speed > 0 ? inc.speed * 0.6 + rate * 0.4 : rate;
        inc.job.sent = inc.got;
        inc.job.speed = inc.speed;
        inc.paintedAt = now;
        inc.paintedGot = inc.got;
        this.changed();
      }
    } catch (err) {
      Log.add('Chunk failed for ' + inc.name + ': ' + (err as Error).message);
      this.abortIncoming(inc, 'storage');
    }
  }

  private async onEnd(msg: Msg): Promise<void> {
    const id = msg.id ?? '';
    const inc = this.incoming.get(id);
    if (inc === undefined) {
      return;
    }
    if (inc.got !== inc.size) {
      this.abortIncoming(inc, 'size mismatch');
      return;
    }
    this.incoming.delete(id);
    try {
      fs.closeSync(inc.file);
    } catch (err) {
      // Already closed.
    }
    let shaOk = true;
    const claimed = msg.sha256 ?? '';
    if (claimed.length > 0) {
      try {
        await inc.chain;
        const digest = await inc.md.digest();
        shaOk = hex(digest.data) === claimed;
        if (!shaOk) {
          Log.add('Checksum mismatch for ' + inc.name + ' (kept anyway)');
        }
      } catch (err) {
        shaOk = false;
      }
    }
    let landed = inc.path;
    if (inc.temp) {
      landed = await this.placeTemp(inc);
      try {
        fs.unlinkSync(inc.path);
      } catch (err) {
        // Best effort cleanup of the staging temp.
      }
    }
    if (landed.length === 0) {
      Log.add('Lost ' + inc.name + ': no writable folder');
      inc.job.state = 'error';
      this.removeJob(id);
      const done = new Msg(T.FILE_DONE);
      done.id = id;
      done.ok = false;
      done.error = 'storage';
      this.send(done);
      this.batchStep(inc.batch, false);
      this.changed();
      return;
    }
    inc.job.state = 'done';
    this.removeJob(id);
    const file = new ReceivedFile(inc.name);
    file.size = inc.got;
    file.at = Date.now();
    file.path = landed;
    file.peer = this.peerName();
    this.received.unshift(file);
    this.changed();
    this.onEvent('received', inc.name, inc.got, landed);
    const custom = this.customDirUri();
    if (custom.length > 0) {
      this.rememberCustomReceived(landed, inc.name, inc.got, custom);
    }
    const done = new Msg(T.FILE_DONE);
    done.id = id;
    done.ok = shaOk;
    done.path = inc.name;
    this.send(done);
    this.batchStep(inc.batch, shaOk);
    Log.add('Received ' + inc.name + ' (' + inc.got + ' bytes)');
  }

  /**
   * The Mac cancelled a file in flight. A pause ends the sender's batch quietly, so no
   * files.done is due for the files that never came; a plain cancel counts this one failed.
   */
  private onCancel(id: string, pause: boolean): void {
    const ask = this.asks.get(id);
    if (ask !== undefined) {
      if (ask.timer >= 0) {
        clearTimeout(ask.timer);
      }
      this.asks.delete(id);
      if (pause) {
        this.batches.delete(ask.batch);
      } else {
        this.batchStep(ask.batch, false);
      }
      this.onEvent('askTimeout', ask.name, 0, id);
      this.changed();
      Log.add('The other computer withdrew its offer of ' + ask.name);
      return;
    }
    const out = this.pending.get(id);
    if (out !== undefined) {
      out.job.state = 'cancelled';
      out.job.note = pause ? 'paused by the other computer' : 'cancelled by the other computer';
      this.dropPending(id);
      this.retireOut(out.job);
      this.changed();
      Log.add('The other computer stopped receiving ' + out.job.name);
      return;
    }
    const inc = this.incoming.get(id);
    if (inc === undefined) {
      return;
    }
    this.incoming.delete(id);
    try {
      fs.closeSync(inc.file);
      fs.unlinkSync(inc.path);
    } catch (err) {
      // Best effort cleanup of the partial file.
    }
    inc.job.state = 'cancelled';
    inc.job.note = pause ? 'paused by the other computer' : 'cancelled by the other computer';
    this.removeJob(id);
    if (pause) {
      this.batches.delete(inc.batch);
      Log.add('The other computer paused its batch; ' + inc.name + ' ended quietly');
    } else {
      this.batchStep(inc.batch, false);
      Log.add('Sender cancelled ' + inc.name);
    }
    this.changed();
  }

  /** The session ended: drop what was in flight without touching finished jobs. */
  onClosed(): void {
    // Sends still waiting for a slot never reached the Mac; they end here too.
    while (this.outQueue.length > 0) {
      const item = this.outQueue.shift();
      if (item !== undefined) {
        item.job.state = 'error';
        item.job.note = 'connection closed';
        this.retireOut(item.job);
      }
    }
    const ids: string[] = [];
    const gone: FileJob[] = [];
    this.pending.forEach((entry: PendingOut, id: string) => {
      if (entry.job.state === 'offering' || entry.job.state === 'sending' ||
        entry.job.state === 'ending') {
        entry.job.state = 'error';
        entry.job.note = 'connection closed';
        ids.push(id);
        gone.push(entry.job);
      }
    });
    for (const id of ids) {
      this.dropPending(id);
    }
    for (const job of gone) {
      this.retireOut(job);
    }
    // No files.done can reach a dead link, so the batch counts are dropped with the transfers.
    this.batches.clear();
    const incomingIds: string[] = [];
    this.incoming.forEach((inc: IncomingIn) => {
      incomingIds.push(inc.id);
    });
    for (const id of incomingIds) {
      const inc = this.incoming.get(id);
      if (inc === undefined) {
        continue;
      }
      this.incoming.delete(id);
      try {
        fs.closeSync(inc.file);
        fs.unlinkSync(inc.path);
      } catch (err) {
        // Best effort cleanup of the partial file.
      }
      inc.job.state = 'error';
      inc.job.note = 'connection closed';
      this.removeJob(id);
    }
    // Offers still waiting for the user's answer cannot be answered on a dead link.
    const askIds: string[] = [];
    this.asks.forEach((ask: PendingAsk) => {
      askIds.push(ask.id);
    });
    for (const id of askIds) {
      const ask = this.asks.get(id);
      if (ask !== undefined && ask.timer >= 0) {
        clearTimeout(ask.timer);
      }
      this.asks.delete(id);
      if (ask !== undefined) {
        this.onEvent('askTimeout', ask.name, 0, id);
      }
    }
    this.changed();
  }
}


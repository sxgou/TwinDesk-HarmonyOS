// The TwinDesk session: pairing, hello, liveness, reconnect, and handing input messages
// to the driven-side state machine.
//
// Pairing (guest side), mirroring shared/protocol.js and the Android client:
//   pair.start {v, id, name, os, commit}   commit = sha256(nonce)
//   pair.nonce {nonce}                     the Mac's nonce
//   pair.reveal {nonce}                    our nonce, checked against the commitment
//   both show the same 6-digit code derived from the certificate fingerprint and both nonces
//   pair.confirm                           the person here says the codes match
//   pair.ok {token, macId, macName}        the Mac's user clicked Allow
//
// The token is what hello carries on every later connection; the certificate fingerprint
// is pinned, so a different host on the same address is refused.

import { HostRecord, Store } from './Store';
import { ClipboardSync } from './Clipboard';
import { KvmDriven } from './KvmDriven';
import { FileTransfer } from './Files';
import { Log } from './Log';
import {
  DEFAULT_PORT,
  fromHex,
  HELLO_TIMEOUT_MS,
  isHex,
  Msg,
  PING_MS,
  PROTOCOL_VERSION,
  randomHex,
  sasCode,
  sha256Hex,
  SILENCE_MS,
  T
} from './Protocol';
import { WsTransport } from './WsTransport';

export interface ClientEvents {
  onStatus: (state: string, message: string) => void;
  onPairCode: (code: string) => void;
  onPaired: (host: HostRecord) => void;
  onForgotten: () => void;
  onWhere: (where: string) => void;
  /** The Mac's cursor lock (kvm.lock); only meaningful while driven. */
  onLock: (on: boolean) => void;
  /** Round trip of our own ping, in ms; -1 when unknown. */
  onRtt: (ms: number) => void;
  /** An automatic reconnect was scheduled: attempt number and the delay in ms. */
  onRetry: (attempt: number, delayMs: number) => void;
  /** The Mac tried to cross but injection is not granted: ask for it (throttled by the page). */
  onNeedAuthorization: () => void;
  /** The Mac's input method language changed (k.kd `im`); '' when it types without one. */
  onInputMethod: (im: string) => void;
}

export class TwinDeskClient {
  private events: ClientEvents;
  private kvm: KvmDriven;
  private clip: ClipboardSync;
  private fileTx: FileTransfer;
  private ws: WsTransport | null = null;

  private state: string = 'idle';
  private host: HostRecord | null = null;
  private address: string = '';
  private port: number = DEFAULT_PORT;
  private pairMode: boolean = false;
  private pairNw: string = '';
  private pairPhase: string = 'none';
  private lastRx: number = 0;
  /** The last ping measurement, for the file stream's pacing. */
  private rtt: number = 0;
  /** When the session went online (Date.now()), 0 while it is not; for the connection stats. */
  private onlineAt: number = 0;
  private pingTimer: number = -1;
  private reconnectTimer: number = -1;
  private helloTimer: number = -1;
  private stopped: boolean = true;
  private attempts: number = 0;
  private generation: number = 0;

  constructor(events: ClientEvents) {
    this.events = events;
    this.clip = new ClipboardSync((msg: Msg) => this.send(msg));
    this.fileTx = new FileTransfer((msg: Msg) => this.send(msg), (): number => this.rtt);
    this.kvm = new KvmDriven((msg: Msg) => this.send(msg),
      (where: string) => this.events.onWhere(where),
      (on: boolean) => this.events.onLock(on),
      () => this.events.onNeedAuthorization(),
      (im: string) => this.events.onInputMethod(im));
  }

  get driven(): KvmDriven {
    return this.kvm;
  }

  get clipboard(): ClipboardSync {
    return this.clip;
  }

  get files(): FileTransfer {
    return this.fileTx;
  }

  /** When this session went online (0 while it is not), for the uptime readout. */
  get onlineSince(): number {
    return this.onlineAt;
  }

  get status(): string {
    return this.state;
  }

  get pairedHost(): HostRecord | null {
    return this.host;
  }

  get fingerprint(): string {
    const ws = this.ws;
    return ws === null ? '' : ws.fingerprint;
  }

  /** Starts pairing with a Mac at an address. The host's certificate must be readable. */
  async pair(address: string, port: number): Promise<void> {
    this.stop();
    this.address = address;
    this.port = port > 0 ? port : DEFAULT_PORT;
    this.pairMode = true;
    this.pairPhase = 'none';
    this.pairNw = '';
    this.stopped = false;
    this.attempts = 0;
    await this.open();
  }

  /** Connects to the stored host with its token. */
  async connect(): Promise<void> {
    const host = Store.host();
    if (host === null) {
      this.setStatus('idle', 'Pair with another computer first');
      return;
    }
    this.stop();
    this.host = host;
    this.address = host.address;
    this.port = host.port;
    this.pairMode = false;
    this.stopped = false;
    this.attempts = 0;
    await this.open();
  }

  confirmPair(): void {
    if (this.pairPhase !== 'code') {
      return;
    }
    this.pairPhase = 'waiting';
    this.send(new Msg(T.PAIR_CONFIRM));
    this.setStatus('waiting', 'Waiting for the other computer to allow this computer');
  }

  disconnect(): void {
    this.kvm.leave();
    this.stop();
    this.clip.onClosed();
    this.fileTx.onClosed();
    this.kvm.reset();
    this.setStatus('idle', 'Disconnected');
  }

  forget(): void {
    this.stop();
    this.clip.onClosed();
    this.fileTx.onClosed();
    this.kvm.reset();
    Store.forgetHost();
    this.host = null;
    this.setStatus('idle', 'Pairing forgotten');
  }

  /** Sends our monitor geometry again (after a resolution change). */
  sendDisplays(): void {
    if (this.state === 'online') {
      this.send(this.kvm.displays());
    }
  }

  setAcceptInput(on: boolean): void {
    this.kvm.acceptInput = on;
    if (!on) {
      this.kvm.leave();
    }
  }

  private async open(): Promise<void> {
    this.setStatus('connecting', 'Connecting to ' + this.address + ':' + this.port);
    const generation = ++this.generation;
    const ws = new WsTransport({
      onOpen: () => {
        if (generation === this.generation) {
          this.onOpen();
        }
      },
      onText: (text: string) => {
        if (generation === this.generation) {
          this.onText(text);
        }
      },
      onClose: (why: string) => {
        if (generation === this.generation) {
          this.onClose(why);
        }
      }
    });
    this.ws = ws;
    try {
      await ws.connect(this.address, this.port, 6000);
    } catch (err) {
      const message = (err as Error).message;
      if (generation === this.generation) {
        // The transport already reported the close, which scheduled the retry; just make the
        // reason readable here.
        this.setStatus('offline', 'Could not connect: ' + message);
      }
    }
  }

  private onOpen(): void {
    this.lastRx = Date.now();
    if (this.pairMode) {
      this.startPairing();
      return;
    }
    const host = this.host;
    const ws = this.ws;
    if (host !== null && ws !== null && host.fp.length > 0 && ws.fingerprint !== host.fp) {
      // The certificate is what the pairing was bound to. A different one means another
      // machine (or a man in the middle) answers at this address: never send the token.
      this.setStatus('offline', 'The other computer’s certificate changed. Pair again only if you trust it.');
      this.stop();
      return;
    }
    this.sendHello();
  }

  private startPairing(): void {
    this.pairNw = randomHex(16);
    sha256Hex(fromHex(this.pairNw)).then((commit: string) => {
      const start = new Msg(T.PAIR_START);
      start.v = PROTOCOL_VERSION;
      start.id = Store.deviceId();
      start.name = Store.deviceName();
      start.os = 'linux';
      start.commit = commit;
      this.send(start);
      this.setStatus('pairing', 'Pairing: waiting for the other computer’s code');
    }).catch((err: Error) => {
      this.setStatus('offline', 'Pairing failed: ' + err.message);
      this.stop();
    });
  }

  private sendHello(): void {
    const host = this.host;
    if (host === null) {
      return;
    }
    const hello = new Msg(T.HELLO);
    hello.v = PROTOCOL_VERSION;
    hello.id = Store.deviceId();
    hello.name = Store.deviceName();
    hello.os = 'linux';
    hello.token = host.token;
    this.send(hello);
    this.setStatus('connecting', 'Waiting for the other computer');
    clearTimeout(this.helloTimer);
    this.helloTimer = setTimeout(() => {
      if (this.state !== 'online') {
        const ws = this.ws;
        if (ws !== null) {
          ws.close();
        }
      }
    }, HELLO_TIMEOUT_MS);
  }

  private onText(text: string): void {
    this.lastRx = Date.now();
    let msg: Msg;
    try {
      msg = JSON.parse(text) as Msg;
    } catch (err) {
      return;
    }
    switch (msg.t) {
      case T.PAIR_NONCE:
        this.onNonce(msg);
        return;
      case T.PAIR_OK:
        this.onPairOk(msg);
        return;
      case T.PAIR_CANCEL:
        this.setStatus('offline', 'Pairing was cancelled on the other computer');
        this.stop();
        return;
      case T.WELCOME:
        this.onWelcome(msg);
        return;
      case T.ERROR:
        this.onError(msg);
        return;
      case T.PING: {
        const pong = new Msg(T.PONG);
        pong.ts = msg.ts;
        this.send(pong);
        return;
      }
      case T.PONG:
        if (typeof msg.ts === 'number') {
          this.rtt = Math.max(0, Date.now() - msg.ts);
          this.events.onRtt(this.rtt);
        }
        return;
      case T.CLIP:
      case T.CLIP_POLICY:
      case T.CLIP_REQUEST:
      case T.CLIP_IMAGE:
      case T.CLIP_IMAGE_PART:
        if (this.state === 'online') {
          this.clip.handle(msg);
        }
        return;
      case T.FILE_OFFER:
      case T.FILE_ACCEPT:
      case T.FILE_REFUSE:
      case T.FILE_CHUNK:
      case T.FILE_END:
      case T.FILE_DONE:
      case T.FILE_CANCEL:
      case T.FILES_DONE:
        if (this.state === 'online') {
          this.fileTx.handle(msg);
        }
        return;
      default:
        if (this.state === 'online') {
          this.kvm.handle(msg);
        }
        return;
    }
  }

  private onNonce(msg: Msg): void {
    const nonce = msg.nonce ?? '';
    if (!isHex(nonce, 16, 64) || this.pairNw.length === 0) {
      this.setStatus('offline', 'The other computer sent an invalid pairing answer');
      this.stop();
      return;
    }
    const reveal = new Msg(T.PAIR_REVEAL);
    reveal.nonce = this.pairNw;
    this.send(reveal);
    const fp = this.fingerprint;
    sasCode(fp, this.pairNw, nonce).then((code: string) => {
      this.pairPhase = 'code';
      this.setStatus('pairing', 'Compare the code with the other computer');
      this.events.onPairCode(code);
    }).catch((err: Error) => {
      this.setStatus('offline', 'Pairing failed: ' + err.message);
      this.stop();
    });
  }

  private onPairOk(msg: Msg): void {
    if (this.pairPhase !== 'waiting') {
      return;
    }
    const token = msg.token ?? '';
    const id = msg.macId ?? '';
    if (token.length === 0 || id.length === 0) {
      this.setStatus('offline', 'The other computer sent an invalid pairing answer');
      this.stop();
      return;
    }
    const host = new HostRecord();
    host.id = id;
    host.name = (msg.macName ?? 'Other computer').substring(0, 64);
    host.address = this.address;
    host.port = this.port;
    host.fp = this.fingerprint;
    host.token = token;
    Store.saveHost(host);
    this.host = host;
    this.pairMode = false;
    this.pairPhase = 'none';
    Log.add('Paired with ' + host.name);
    this.events.onPaired(host);
    this.sendHello();
  }

  private onWelcome(msg: Msg): void {
    clearTimeout(this.helloTimer);
    this.attempts = 0;
    const name = msg.macName ?? 'Other computer';
    if (this.host !== null) {
      this.host.name = name;
      Store.saveHost(this.host);
    }
    this.setStatus('online', 'Connected to ' + name);
    this.onlineAt = Date.now();
    this.fileTx.resetSessionStats();
    this.send(this.kvm.displays());
    this.clip.onWelcome();
    this.startPing();
  }

  private onError(msg: Msg): void {
    const code = msg.code ?? '';
    const message = msg.message ?? 'The other computer refused the session';
    Log.add('Host error: ' + code + ' ' + message);
    if (code === 'bad_token') {
      Store.forgetHost();
      this.host = null;
      this.events.onForgotten();
      this.setStatus('offline', 'The other computer no longer knows this computer. Pair again.');
      this.stop();
      return;
    }
    this.setStatus('offline', message);
    this.stop();
  }

  private onClose(why: string): void {
    this.stopTimers();
    this.onlineAt = 0;
    this.clip.onClosed();
    this.fileTx.onClosed();
    this.kvm.reset();
    if (this.state === 'online' || this.state === 'connecting' || this.state === 'waiting' ||
      this.state === 'pairing') {
      this.setStatus('offline', why);
    }
    this.scheduleReconnect();
  }

  private startPing(): void {
    this.stopTimers();
    this.pingTimer = setInterval(() => {
      const now = Date.now();
      if (now - this.lastRx > SILENCE_MS) {
        const ws = this.ws;
        if (ws !== null) {
          ws.close();
        }
        return;
      }
      const ping = new Msg(T.PING);
      ping.ts = now;
      this.send(ping);
    }, PING_MS);
  }

  private scheduleReconnect(): void {
    if (this.stopped || this.pairMode) {
      return;
    }
    this.attempts++;
    const delay = Math.min(10000, 500 * this.attempts);
    this.events.onRetry(this.attempts, delay);
    clearTimeout(this.reconnectTimer);
    this.reconnectTimer = setTimeout(() => {
      if (!this.stopped && !this.pairMode) {
        this.open();
      }
    }, delay);
  }

  private stopTimers(): void {
    if (this.pingTimer >= 0) {
      clearInterval(this.pingTimer);
      this.pingTimer = -1;
    }
    clearTimeout(this.helloTimer);
    clearTimeout(this.reconnectTimer);
  }

  private stop(): void {
    this.stopped = true;
    this.generation++;
    this.stopTimers();
    const ws = this.ws;
    this.ws = null;
    if (ws !== null) {
      ws.close();
    }
  }

  private send(msg: Msg): void {
    const ws = this.ws;
    if (ws === null) {
      return;
    }
    ws.sendText(JSON.stringify(msg));
  }

  private setStatus(state: string, message: string): void {
    this.state = state;
    this.events.onStatus(state, message);
  }
}

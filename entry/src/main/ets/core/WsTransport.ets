// A WebSocket client over HarmonyOS's TLSSocket.
//
// Why not @ohos.net.webSocket: TwinDesk pins the host's self-signed certificate and
// derives the pairing code from its SHA-256 fingerprint, and webSocket does not expose
// the peer certificate. TLSSocket does, so the RFC 6455 framing is done here (the
// subset TwinDesk needs: text frames, ping/pong, close, fragmentation).

import { socket } from '@kit.NetworkKit';
import { cert } from '@kit.DeviceCertificateKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { base64, randomBytes, sha1, sha256Hex, utf8 } from './Protocol';
import { Log } from './Log';

const WS_GUID: string = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';
const MAX_FRAME: number = 16 * 1024 * 1024;

export interface WsEvents {
  onOpen: () => void;
  onText: (text: string) => void;
  onClose: (why: string) => void;
}

function toArrayBuffer(data: Uint8Array): ArrayBuffer {
  const copy = new Uint8Array(data.length);
  copy.set(data);
  return copy.buffer as ArrayBuffer;
}

function concat(a: Uint8Array, b: Uint8Array): Uint8Array {
  const out = new Uint8Array(a.length + b.length);
  out.set(a, 0);
  out.set(b, a.length);
  return out;
}

/** Rejects when `work` takes longer than `ms`, so a silent address cannot hang the UI. */
function withTimeout<T>(work: Promise<T>, ms: number, message: string): Promise<T> {
  return new Promise<T>((resolve: (value: T) => void, reject: (why: Error) => void) => {
    const timer: number = setTimeout(() => reject(new Error(message)), ms);
    work.then((value: T) => {
      clearTimeout(timer);
      resolve(value);
    }).catch((err: Error) => {
      clearTimeout(timer);
      reject(err);
    });
  });
}

/** SHA-256 of the certificate's DER bytes: the value the Mac calls fingerprint256. */
async function fingerprintOf(blob: cert.EncodingBlob): Promise<string> {
  if (blob.encodingFormat !== cert.EncodingFormat.FORMAT_PEM) {
    return sha256Hex(blob.data);
  }
  // PEM: drop the armor and decode the base64 body back to DER.
  const text = util.TextDecoder.create('utf-8').decodeToString(blob.data);
  const body = text.replace(/-----BEGIN CERTIFICATE-----/g, '')
    .replace(/-----END CERTIFICATE-----/g, '')
    .replace(/\s+/g, '');
  return sha256Hex(new util.Base64Helper().decodeSync(body));
}

export class WsTransport {
  private tls: socket.TLSSocket | null = null;
  private incoming: Uint8Array = new Uint8Array(0);
  private handshakeDone: boolean = false;
  private closed: boolean = false;
  private closeReported: boolean = false;
  private events: WsEvents;
  private decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
  private fragmentOpcode: number = 0;
  private fragments: Uint8Array = new Uint8Array(0);
  private expectAccept: string = '';
  private settleOpen: () => void = () => {};
  private settleFail: (why: string) => void = () => {};

  /** SHA-256 of the host's certificate, lowercase hex, no colons. */
  fingerprint: string = '';

  constructor(events: WsEvents) {
    this.events = events;
  }

  async connect(host: string, port: number, timeoutMs: number): Promise<void> {
    const tls = socket.constructTLSSocketInstance();
    this.tls = tls;

    let settleOpen: () => void = () => {};
    let settleFail: (why: string) => void = () => {};
    const opened = new Promise<void>((resolve: () => void, reject: (why: Error) => void) => {
      settleOpen = () => resolve();
      settleFail = (why: string) => reject(new Error(why));
    });
    // A refused handshake is also reported through onClose, and the caller has usually
    // thrown by then: keep the rejection from surfacing as unhandled.
    opened.catch(() => {});
    this.settleOpen = settleOpen;
    this.settleFail = settleFail;

    // Order matters: bind() creates the native TLS socket and its event manager, and on()
    // attaches the listeners to that socket. Called before bind(), on() is silently ignored,
    // which looks exactly like a host that never answers (the 101 arrives, but nothing reads
    // it). So: bind, subscribe, connect, send.
    try {
      await withTimeout(tls.bind({ address: '0.0.0.0', port: 0, family: 1 }), timeoutMs,
        'Could not open a local socket');
    } catch (err) {
      const error = err as Error;
      this.fail(error.message);
      throw error;
    }

    tls.on('message', (info: socket.SocketMessageInfo) => {
      this.onData(new Uint8Array(info.message));
    });
    tls.on('close', () => {
      this.fail(this.handshakeDone ? 'The host closed the connection' : 'Connection closed during the handshake');
    });
    tls.on('error', (err: BusinessError) => {
      this.fail('Network error ' + err.code);
    });

    try {
      await withTimeout(tls.connect({
        address: { address: host, port: port, family: 1 },
        secureOptions: {
          protocols: socket.Protocol.TLSv12
        },
        skipRemoteValidation: true
      }), timeoutMs, 'The other computer did not answer (TLS)');

      const blob = await tls.getRemoteCertificate();
      this.fingerprint = await fingerprintOf(blob);
      try {
        const version = await tls.getProtocol();
        Log.add('TLS ' + version + ', certificate ' + this.fingerprint.substring(0, 16) + '…');
      } catch (err) {
        // Purely informational.
      }

      const key = base64(randomBytes(16));
      this.expectAccept = base64(await sha1(utf8(key + WS_GUID)));
      const request = 'GET / HTTP/1.1\r\n' +
        'Host: ' + host + ':' + port + '\r\n' +
        'Upgrade: websocket\r\n' +
        'Connection: Upgrade\r\n' +
        'Sec-WebSocket-Key: ' + key + '\r\n' +
        'Sec-WebSocket-Version: 13\r\n' +
        '\r\n';
      // Send bytes, not a string: the string overload has been seen to complete without
      // putting anything on the wire on some HarmonyOS builds.
      await tls.send(toArrayBuffer(utf8(request)));
      Log.add('WebSocket upgrade sent to ' + host + ':' + port);

      await withTimeout(opened, timeoutMs, 'No answer from the host');
    } catch (err) {
      const error = err as Error;
      this.fail(error.message);
      throw error;
    }
  }

  sendText(text: string): void {
    this.sendFrame(0x1, utf8(text));
  }

  close(): void {
    if (this.closed) {
      return;
    }
    this.closed = true;
    try {
      this.sendFrame(0x8, new Uint8Array(0));
    } catch (err) {
      // the socket may already be gone
    }
    this.shutdownSocket();
  }

  private shutdownSocket(): void {
    const tls = this.tls;
    this.tls = null;
    if (tls !== null) {
      tls.off('message');
      tls.off('close');
      tls.off('error');
      tls.close().catch(() => {});
    }
  }

  private fail(why: string): void {
    if (this.closed) {
      return;
    }
    this.closed = true;
    this.settleFail(why);
    this.shutdownSocket();
    if (!this.closeReported) {
      this.closeReported = true;
      this.events.onClose(why);
    }
  }

  private onData(chunk: Uint8Array): void {
    if (this.closed) {
      return;
    }
    this.incoming = concat(this.incoming, chunk);
    if (!this.handshakeDone) {
      if (!this.tryHandshake()) {
        return;
      }
    }
    this.readFrames();
  }

  private tryHandshake(): boolean {
    const buf = this.incoming;
    let end = -1;
    for (let i = 0; i + 3 < buf.length; i++) {
      if (buf[i] === 13 && buf[i + 1] === 10 && buf[i + 2] === 13 && buf[i + 3] === 10) {
        end = i + 4;
        break;
      }
    }
    if (end < 0) {
      if (buf.length > 16384) {
        this.fail('The host sent an oversized answer');
      }
      return false;
    }
    const head = this.decoder.decodeToString(buf.slice(0, end));
    this.incoming = buf.slice(end);
    const lines = head.split('\r\n');
    if (lines.length === 0 || lines[0].indexOf(' 101 ') < 0) {
      this.fail('The host refused the WebSocket upgrade: ' + (lines.length > 0 ? lines[0] : ''));
      return false;
    }
    Log.add('Host answered: ' + lines[0]);
    let accept = '';
    for (let i = 1; i < lines.length; i++) {
      const line = lines[i];
      const colon = line.indexOf(':');
      if (colon > 0 && line.substring(0, colon).toLowerCase() === 'sec-websocket-accept') {
        accept = line.substring(colon + 1).trim();
      }
    }
    if (accept !== this.expectAccept) {
      this.fail('The host answered with a bad WebSocket key');
      return false;
    }
    this.handshakeDone = true;
    Log.add('WebSocket open, host certificate ' + this.fingerprint.substring(0, 16) + '…');
    this.settleOpen();
    this.events.onOpen();
    return true;
  }

  private readFrames(): void {
    while (!this.closed) {
      const buf = this.incoming;
      if (buf.length < 2) {
        return;
      }
      const b0 = buf[0];
      const b1 = buf[1];
      const fin = (b0 & 0x80) !== 0;
      const opcode = b0 & 0x0f;
      const masked = (b1 & 0x80) !== 0;
      let length = b1 & 0x7f;
      let offset = 2;
      if (length === 126) {
        if (buf.length < 4) {
          return;
        }
        length = (buf[2] << 8) | buf[3];
        offset = 4;
      } else if (length === 127) {
        if (buf.length < 10) {
          return;
        }
        const high = ((buf[2] << 24) | (buf[3] << 16) | (buf[4] << 8) | buf[5]) >>> 0;
        const low = ((buf[6] << 24) | (buf[7] << 16) | (buf[8] << 8) | buf[9]) >>> 0;
        if (high !== 0) {
          this.fail('Frame too large');
          return;
        }
        length = low;
        offset = 10;
      }
      if (length > MAX_FRAME) {
        this.fail('Frame too large');
        return;
      }
      let mask: Uint8Array | null = null;
      if (masked) {
        if (buf.length < offset + 4) {
          return;
        }
        mask = buf.slice(offset, offset + 4);
        offset += 4;
      }
      if (buf.length < offset + length) {
        return;
      }
      const payload = buf.slice(offset, offset + length);
      this.incoming = buf.slice(offset + length);
      if (mask !== null) {
        for (let i = 0; i < payload.length; i++) {
          payload[i] = payload[i] ^ mask[i % 4];
        }
      }
      this.onFrame(fin, opcode, payload);
    }
  }

  private onFrame(fin: boolean, opcode: number, payload: Uint8Array): void {
    switch (opcode) {
      case 0x0: // continuation
        this.fragments = concat(this.fragments, payload);
        if (this.fragments.length > MAX_FRAME) {
          this.fail('Message too large');
          return;
        }
        if (fin) {
          const full = this.fragments;
          this.fragments = new Uint8Array(0);
          this.deliver(this.fragmentOpcode, full);
        }
        return;
      case 0x1:
      case 0x2:
        if (!fin) {
          this.fragmentOpcode = opcode;
          this.fragments = payload;
          return;
        }
        this.deliver(opcode, payload);
        return;
      case 0x8:
        this.close();
        if (!this.closeReported) {
          this.closeReported = true;
          this.events.onClose('The host closed the session');
        }
        return;
      case 0x9:
        this.sendFrame(0xA, payload);
        return;
      case 0xA:
        return;
      default:
        return;
    }
  }

  private deliver(opcode: number, payload: Uint8Array): void {
    if (opcode !== 0x1 && opcode !== 0x2) {
      return;
    }
    this.events.onText(this.decoder.decodeToString(payload));
  }

  private sendFrame(opcode: number, payload: Uint8Array): void {
    const tls = this.tls;
    if (tls === null) {
      return;
    }
    const length = payload.length;
    const header = new Uint8Array(length < 126 ? 6 : (length <= 0xffff ? 8 : 14));
    header[0] = 0x80 | opcode;
    let offset = 2;
    if (length < 126) {
      header[1] = 0x80 | length;
    } else if (length <= 0xffff) {
      header[1] = 0x80 | 126;
      header[2] = (length >> 8) & 0xff;
      header[3] = length & 0xff;
      offset = 4;
    } else {
      header[1] = 0x80 | 127;
      header[2] = 0;
      header[3] = 0;
      header[4] = 0;
      header[5] = 0;
      header[6] = (length >>> 24) & 0xff;
      header[7] = (length >>> 16) & 0xff;
      header[8] = (length >>> 8) & 0xff;
      header[9] = length & 0xff;
      offset = 10;
    }
    const mask = randomBytes(4);
    header[offset] = mask[0];
    header[offset + 1] = mask[1];
    header[offset + 2] = mask[2];
    header[offset + 3] = mask[3];
    const frame = new Uint8Array(header.length + length);
    frame.set(header, 0);
    for (let i = 0; i < length; i++) {
      frame[header.length + i] = payload[i] ^ mask[i % 4];
    }
    tls.send(toArrayBuffer(frame)).catch((err: BusinessError) => {
      this.fail('Send failed ' + err.code);
    });
  }
}

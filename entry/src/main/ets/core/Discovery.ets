// TwinDesk discovery v2: the Macs (and PCs) on this network announce themselves over UDP 47801.
//
// A host sends a beacon every two seconds and answers a probe with one, so this side only has to
// listen on 47801 and send a broadcast probe now and then. Beacons carry the address to connect to
// (the UDP sender, not a field), the session port, and the certificate fingerprint.
//
// DiscoveryBook is pure (it takes datagrams and a clock), so it is covered by the Node tests. The
// Discovery class is the socket wrapper used by the page.

import { socket } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { Log } from './Log';

export const DISCOVERY_PORT: number = 47801;
const PROTOCOL_VERSION: number = 1;
const STALE_MS: number = 10000;
const TICK_MS: number = 2000;
const PROBE_EVERY: number = 5; // ticks: one probe every 10 s

interface ProbeWire {
  t: string;
  v: number;
  id: string;
}

interface WireDevice {
  t?: string;
  v?: number;
  id?: string;
  name?: string;
  port?: number;
  fp?: string;
  os?: string;
}

export class FoundDevice {
  id: string = '';
  name: string = '';
  address: string = '';
  port: number = 47800;
  fp: string = '';
  os: string = '';
  invited: boolean = false;
  lastSeen: number = 0;
}

export function normalizeFingerprint(fp: string): string {
  return fp.replace(/:/g, '').toLowerCase();
}

export class DiscoveryBook {
  private found: Map<string, FoundDevice> = new Map<string, FoundDevice>();
  private selfId: string;

  constructor(selfId: string) {
    this.selfId = selfId;
  }

  /** One datagram from `address` at `now`; true when the visible list changed. */
  accept(text: string, address: string, now: number): boolean {
    let wire: WireDevice;
    try {
      wire = JSON.parse(text) as WireDevice;
    } catch (err) {
      return false;
    }
    if (wire === null || wire.v !== PROTOCOL_VERSION) {
      return false;
    }
    if (wire.t !== 'beacon' && wire.t !== 'invite') {
      return false;
    }
    const id = wire.id ?? '';
    // Some stacks report an IPv4 datagram as ::ffff:a.b.c.d; the TCP session wants the plain form.
    const from = address.startsWith('::ffff:') ? address.substring(7) : address;
    if (id.length === 0 || id === this.selfId || from.length === 0) {
      return false;
    }
    const port = wire.port !== undefined && wire.port > 0 && wire.port < 65536 ? wire.port : 47800;
    const name = (wire.name !== undefined && wire.name.length > 0 ? wire.name : 'Other computer').substring(0, 100);
    const fp = normalizeFingerprint(wire.fp ?? '');
    const os = wire.os ?? 'mac';
    let device = this.found.get(id);
    const changed = device === undefined || device.name !== name || device.address !== from ||
      device.port !== port || device.fp !== fp || device.os !== os ||
      (wire.t === 'invite' && !device.invited);
    if (device === undefined) {
      device = new FoundDevice();
      device.id = id;
      this.found.set(id, device);
    }
    device.name = name;
    device.address = from;
    device.port = port;
    device.fp = fp;
    device.os = os;
    device.invited = wire.t === 'invite' ? true : device.invited;
    device.lastSeen = now;
    return changed;
  }

  /** Drops devices that stopped announcing themselves; true when something was removed. */
  prune(now: number): boolean {
    let changed = false;
    const gone: string[] = [];
    this.found.forEach((device: FoundDevice, id: string) => {
      if (now - device.lastSeen > STALE_MS) {
        gone.push(id);
      }
    });
    for (const id of gone) {
      this.found.delete(id);
      changed = true;
    }
    return changed;
  }

  /** A copy, invited devices first, then by name. */
  list(): FoundDevice[] {
    const out: FoundDevice[] = [];
    this.found.forEach((device: FoundDevice) => {
      const copy = new FoundDevice();
      copy.id = device.id;
      copy.name = device.name;
      copy.address = device.address;
      copy.port = device.port;
      copy.fp = device.fp;
      copy.os = device.os;
      copy.invited = device.invited;
      copy.lastSeen = device.lastSeen;
      out.push(copy);
    });
    out.sort((a: FoundDevice, b: FoundDevice) => {
      if (a.invited !== b.invited) {
        return a.invited ? -1 : 1;
      }
      return a.name.localeCompare(b.name);
    });
    return out;
  }
}

export class Discovery {
  private book: DiscoveryBook;
  private selfId: string;
  private onChange: (devices: FoundDevice[]) => void;
  private udp: socket.UDPSocket | null = null;
  private decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
  private timer: number = -1;
  private ticks: number = 0;
  private running: boolean = false;

  constructor(selfId: string, onChange: (devices: FoundDevice[]) => void) {
    this.selfId = selfId;
    this.book = new DiscoveryBook(selfId);
    this.onChange = onChange;
  }

  start(): void {
    if (this.running) {
      return;
    }
    this.running = true;
    this.open(DISCOVERY_PORT);
  }

  private open(port: number): void {
    const udp = socket.constructUDPSocketInstance();
    this.udp = udp;
    udp.on('message', (info: socket.SocketMessageInfo) => {
      this.onDatagram(info);
    });
    udp.bind({ address: '0.0.0.0', port: port })
      .then(() => {
        return udp.setExtraOptions({ broadcast: true, reuseAddress: true });
      })
      .then(() => {
        if (!this.running) {
          this.closeSocket(udp);
          return;
        }
        Log.add('Looking for TwinDesk hosts on UDP ' + port);
        this.probe();
        this.timer = setInterval(() => this.tick(), TICK_MS);
      })
      .catch((err: Error) => {
        if (!this.running) {
          this.closeSocket(udp);
          return;
        }
        if (port !== 0) {
          // Another app has 47801: a random port still works, because a host answers a probe to
          // the sender's port (unicast), and the probe repeats every ten seconds.
          Log.add('Discovery port ' + DISCOVERY_PORT + ' is busy; using a direct probe: ' + err.message);
          this.closeSocket(udp);
          this.open(0);
          return;
        }
        Log.add('Discovery unavailable: ' + err.message);
        this.stop();
      });
  }

  private closeSocket(udp: socket.UDPSocket): void {
    if (this.udp === udp) {
      this.udp = null;
    }
    udp.close().catch(() => {});
  }

  stop(): void {
    this.running = false;
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
    const udp = this.udp;
    this.udp = null;
    if (udp !== null) {
      udp.close().catch(() => {});
    }
  }

  /** Asks every host on the network to answer now. */
  refresh(): void {
    this.probe();
  }

  private onDatagram(info: socket.SocketMessageInfo): void {
    let text = '';
    try {
      text = this.decoder.decodeToString(new Uint8Array(info.message));
    } catch (err) {
      return;
    }
    if (this.book.accept(text, info.remoteInfo.address, Date.now())) {
      this.onChange(this.book.list());
    }
  }

  private tick(): void {
    const now = Date.now();
    if (this.book.prune(now)) {
      this.onChange(this.book.list());
    }
    this.ticks++;
    if (this.ticks % PROBE_EVERY === 0) {
      this.probe();
    }
  }

  private probe(): void {
    const udp = this.udp;
    if (udp === null) {
      return;
    }
    const probe: ProbeWire = { t: 'probe', v: PROTOCOL_VERSION, id: this.selfId };
    udp.send({
      data: JSON.stringify(probe),
      address: { address: '255.255.255.255', port: DISCOVERY_PORT }
    }).catch((err: Error) => {
      // Broadcast is often refused on Wi-Fi; the hosts' own beacons still arrive.
      Log.add('Discovery probe failed: ' + err.message);
    });
  }
}

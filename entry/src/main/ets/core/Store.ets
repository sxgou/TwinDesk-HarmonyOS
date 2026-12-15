// Persisted client state: this device's identity, the paired host, and a few settings.
//
// Every preferences call is wrapped: the APIs are declared as throwing (I/O, a full disk, an
// unavailable settings service), and a missing setting must never take the app down.

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { randomHex } from './Protocol';
import { Log } from './Log';

export class HostRecord {
  id: string = '';
  name: string = '';
  address: string = '';
  port: number = 47800;
  fp: string = '';
  token: string = '';
}

export class Store {
  private static prefs: preferences.Preferences | null = null;
  /** The ability context, for runtime permission requests; null before EntryAbility inits it. */
  static context: common.UIAbilityContext | null = null;
  /** Kept when storage is unavailable, so one run still has one identity. */
  private static deviceIdFallback: string = '';

  static init(context: common.UIAbilityContext): void {
    Store.context = context;
    try {
      Store.prefs = preferences.getPreferencesSync(context, { name: 'twindesk' });
    } catch (err) {
      Store.prefs = null;
      Log.add('Settings storage unavailable: ' + (err as Error).message);
    }
  }

  private static read(key: string, fallback: preferences.ValueType): preferences.ValueType {
    const prefs = Store.prefs;
    if (prefs === null) {
      return fallback;
    }
    try {
      return prefs.getSync(key, fallback);
    } catch (err) {
      return fallback;
    }
  }

  private static write(key: string, value: preferences.ValueType): void {
    const prefs = Store.prefs;
    if (prefs === null) {
      return;
    }
    try {
      prefs.putSync(key, value);
      prefs.flush().catch(() => {});
    } catch (err) {
      Log.add('Could not save ' + key + ': ' + (err as Error).message);
    }
  }

  private static remove(key: string): void {
    const prefs = Store.prefs;
    if (prefs === null) {
      return;
    }
    try {
      prefs.deleteSync(key);
      prefs.flush().catch(() => {});
    } catch (err) {
      Log.add('Could not clear ' + key + ': ' + (err as Error).message);
    }
  }

  /** True when a value is stored, which distinguishes "never chosen" from "chosen as default". */
  static has(key: string): boolean {
    const prefs = Store.prefs;
    if (prefs === null) {
      return false;
    }
    try {
      return prefs.hasSync(key);
    } catch (err) {
      return false;
    }
  }

  /** Drops a stored key; used to retire settings whose name or shape changed. */
  static clear(key: string): void {
    Store.remove(key);
  }

  static deviceId(): string {
    let id = Store.read('deviceId', '') as string;
    if (id.length === 0) {
      id = Store.deviceIdFallback.length > 0 ? Store.deviceIdFallback : randomHex(16);
      Store.deviceIdFallback = id;
      Store.write('deviceId', id);
    }
    return id;
  }

  static deviceName(): string {
    let name = Store.read('deviceName', '') as string;
    if (name.length === 0) {
      name = 'HarmonyOS PC';
      Store.write('deviceName', name);
    }
    return name;
  }

  static host(): HostRecord | null {
    const token = Store.read('hostToken', '') as string;
    if (token.length === 0) {
      return null;
    }
    const host = new HostRecord();
    host.id = Store.read('hostId', '') as string;
    host.name = Store.read('hostName', 'Other computer') as string;
    host.address = Store.read('hostAddress', '') as string;
    host.port = Store.read('hostPort', 47800) as number;
    host.fp = Store.read('hostFp', '') as string;
    host.token = token;
    return host;
  }

  /** The active host stays in the old flat keys so existing callers and preferences keep working. */
  private static writeActiveHost(host: HostRecord): void {
    Store.write('hostId', host.id);
    Store.write('hostName', host.name);
    Store.write('hostAddress', host.address);
    Store.write('hostPort', host.port);
    Store.write('hostFp', host.fp);
    Store.write('hostToken', host.token);
  }

  private static copyHost(host: HostRecord): HostRecord {
    const copy = new HostRecord();
    copy.id = host.id;
    copy.name = host.name;
    copy.address = host.address;
    copy.port = host.port;
    copy.fp = host.fp;
    copy.token = host.token;
    return copy;
  }

  private static normalizeHost(item: HostRecord): HostRecord | null {
    const host = new HostRecord();
    host.id = typeof item.id === 'string' ? item.id : '';
    host.name = typeof item.name === 'string' && item.name.length > 0 ? item.name : 'Other computer';
    host.address = typeof item.address === 'string' ? item.address : '';
    host.port = typeof item.port === 'number' && item.port > 0 && item.port <= 65535 ? item.port : 47800;
    host.fp = typeof item.fp === 'string' ? item.fp : '';
    host.token = typeof item.token === 'string' ? item.token : '';
    if (host.id.length === 0 || host.address.length === 0 || host.token.length === 0) {
      return null;
    }
    return host;
  }

  private static readHostList(): HostRecord[] {
    const list: HostRecord[] = [];
    let parsed: HostRecord[] = [];
    try {
      parsed = JSON.parse(Store.text('hosts', '[]')) as HostRecord[];
    } catch (err) {
      return list;
    }
    if (!Array.isArray(parsed)) {
      return list;
    }
    for (let i = 0; i < parsed.length; i++) {
      const item = parsed[i];
      if (item === null || item === undefined) {
        continue;
      }
      const host = Store.normalizeHost(item);
      if (host !== null) {
        list.push(host);
      }
    }
    return list;
  }

  private static writeHostList(list: HostRecord[]): void {
    Store.write('hosts', JSON.stringify(list));
  }

  /**
   * Every saved host, newest first. A host saved by an older version exists only in the flat
   * keys, so it is folded into the list on first read.
   */
  static hosts(): HostRecord[] {
    const list = Store.readHostList();
    const active = Store.host();
    if (active === null) {
      return list;
    }
    let found = -1;
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === active.id) {
        found = i;
        break;
      }
    }
    if (found < 0) {
      const next: HostRecord[] = [Store.copyHost(active)];
      for (let i = 0; i < list.length; i++) {
        next.push(list[i]);
      }
      Store.writeHostList(next);
      return next;
    }
    const fresh = Store.copyHost(active);
    const old = list[found];
    if (old.name !== fresh.name || old.address !== fresh.address || old.port !== fresh.port ||
      old.fp !== fresh.fp || old.token !== fresh.token) {
      list[found] = fresh;
      Store.writeHostList(list);
    }
    return list;
  }

  /** Adds or updates a host in the saved list and makes it the active one. */
  static saveHost(host: HostRecord): void {
    const list = Store.hosts();
    let found = -1;
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === host.id) {
        found = i;
        break;
      }
    }
    if (found >= 0) {
      list[found] = Store.copyHost(host);
    } else {
      const next: HostRecord[] = [Store.copyHost(host)];
      for (let i = 0; i < list.length; i++) {
        next.push(list[i]);
      }
      Store.writeHostList(next);
      Store.writeActiveHost(host);
      return;
    }
    Store.writeHostList(list);
    Store.writeActiveHost(host);
  }

  /** Makes a saved host active without forgetting the others; null when it is not saved. */
  static activateHost(id: string): HostRecord | null {
    if (id.length === 0) {
      return null;
    }
    const list = Store.hosts();
    let found: HostRecord | null = null;
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === id) {
        found = Store.copyHost(list[i]);
        break;
      }
    }
    if (found === null) {
      return null;
    }
    Store.writeActiveHost(found);
    return found;
  }

  /**
   * Forgets one saved host (the active one when no id is given). The active flat keys are only
   * cleared when the active host itself is forgotten, so other saved hosts stay selectable.
   */
  static forgetHost(id?: string): void {
    const activeId = Store.read('hostId', '') as string;
    const activeToken = Store.read('hostToken', '') as string;
    const forgetActive = id === undefined || id.length === 0 || id === activeId;
    const list = Store.readHostList();
    const remaining: HostRecord[] = [];
    for (let i = 0; i < list.length; i++) {
      const host = list[i];
      const sameId = id !== undefined && id.length > 0 && host.id === id;
      const sameActive = forgetActive && host.id === activeId &&
        (activeId.length > 0 || host.token === activeToken);
      if (!sameId && !sameActive) {
        remaining.push(host);
      }
    }
    if (remaining.length !== list.length) {
      Store.writeHostList(remaining);
    }
    if (forgetActive) {
      Store.remove('hostId');
      Store.remove('hostName');
      Store.remove('hostAddress');
      Store.remove('hostPort');
      Store.remove('hostFp');
      Store.remove('hostToken');
    }
  }

  static bool(key: string, fallback: boolean): boolean {
    return Store.read(key, fallback) as boolean;
  }

  static setBool(key: string, value: boolean): void {
    Store.write(key, value);
  }

  static number(key: string, fallback: number): number {
    return Store.read(key, fallback) as number;
  }

  static setNumber(key: string, value: number): void {
    Store.write(key, value);
  }

  static text(key: string, fallback: string): string {
    return Store.read(key, fallback) as string;
  }

  static setText(key: string, value: string): void {
    Store.write(key, value);
  }
}

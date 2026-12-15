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

  static saveHost(host: HostRecord): void {
    Store.write('hostId', host.id);
    Store.write('hostName', host.name);
    Store.write('hostAddress', host.address);
    Store.write('hostPort', host.port);
    Store.write('hostFp', host.fp);
    Store.write('hostToken', host.token);
  }

  static forgetHost(): void {
    Store.remove('hostToken');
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

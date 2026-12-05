// Thin wrapper over the native injection bridge (libentry.so).

import entry from 'libentry.so';

export class Inject {
  /** Primary display size in physical pixels. */
  static setScreen(width: number, height: number): boolean {
    return entry.setScreen(width, height);
  }

  static moveTo(x: number, y: number): boolean {
    const result = entry.moveTo(x, y);
    return result.ok === true;
  }

  /** 0 left, 1 middle, 2 right, 3 forward, 4 back. */
  static button(button: number, down: boolean): boolean {
    return entry.button(button, down);
  }

  static wheel(dx: number, dy: number): boolean {
    return entry.wheel(dx, dy);
  }

  /** DOM KeyboardEvent.code, e.g. "KeyA", "ShiftLeft". */
  static key(code: string, down: boolean): boolean {
    return entry.key(code, down);
  }

  static requestAuthorization(): number {
    return entry.requestAuthorization();
  }

  /** 0 unauthorized, 1 authorizing, 2 authorized, -1 unknown. */
  static authorization(): number {
    return entry.queryAuthorization();
  }

  static releaseAll(): void {
    entry.releaseAll();
  }

  /** The system's Caps Lock switch, for kvm.caps sync. */
  static capsLock(): boolean {
    return entry.capsLock();
  }
}

// TwinDesk input injection bridge (entry/src/main/cpp/napi_init.cpp).
// Coordinates are in the display's own space, as reported by display.getDefaultDisplaySync().

export interface Pointer {
  x: number;
  y: number;
  ok?: boolean;
}

/** Sets the primary display size in pixels. Call again when the display changes. */
export const setScreen: (width: number, height: number) => boolean;

/** Injects an absolute pointer move. Returns the clamped position and whether it worked. */
export const moveTo: (x: number, y: number) => Pointer;

/** Injects a button event at the current position. Injection API order: 0 left, 1 middle, 2 right, 3 forward, 4 back. */
export const button: (button: number, down: boolean) => boolean;

/** Injects a wheel step in vp: positive dy scrolls up, positive dx scrolls left. */
export const wheel: (dx: number, dy: number) => boolean;

/** Injects a key by DOM KeyboardEvent.code (for example "KeyA", "ShiftLeft"). */
export const key: (code: string, down: boolean) => boolean;

/** Opens the system dialog that grants input injection (API 20+, 2in1 only). */
export const requestAuthorization: () => number;

/** 0 unauthorized, 1 authorizing, 2 authorized, -1 unknown. */
export const queryAuthorization: () => number;

/** Releases every button this module believes is held. */
export const releaseAll: () => boolean;

/** The system's Caps Lock switch (kvm.caps sync). */
export const capsLock: () => boolean;

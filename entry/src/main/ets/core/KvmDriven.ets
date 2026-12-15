// The driven side of TwinDesk's cursor sharing.
//
// The Mac owns the input: when its pointer reaches the edge that faces this computer it
// sends kvm.take, and from then on every move, click, wheel step and key arrives here as
// k.mm / k.md / k.wh / k.kd. We inject it, keep our own idea of where the pointer is, and
// when it is pushed back out of the same edge we send kvm.home and the Mac takes over
// again.
//
// The return edge needs no global input monitoring: the only thing moving the pointer
// while we are driven is our own injection, so the position we track is the position on
// screen.

import { DisplayInfo, Msg, Refuse, T } from './Protocol';
import { Inject } from './Inject';
import { KeyLayout } from './KeyLayout';
import { Log } from './Log';

const SIDES: string[] = ['left', 'right', 'top', 'bottom'];

/** TwinDesk's button order (left, right, middle, back, forward) to the injection API's. */
const BUTTONS: number[] = [0, 2, 1, 4, 3];

/** A notched wheel line is about this many vp, the unit the axis injection takes. */
const LINE_VP: number = 40;

/**
 * Move injections are coalesced to at most one every 8ms (125 a second), the cadence of a
 * fast real mouse. See KvmDriven.injectPending for why.
 */
const MIN_INJECT_GAP_MS: number = 8;

/**
 * Drag latch kick: HOS's file manager only lifts a dragged file when the pointer moves at
 * real-flick speed — about 2000 px/s sustained for a few tens of milliseconds — and reads
 * anything slower as drag-select. Once the item is lifted, slow movement drags it fine,
 * so only a burst at flick speed is sped up to DRAG_KICK_V to trip the latch; afterwards
 * the movement is 1:1 with the hand again. The kick arms only when the hand itself moves
 * at DRAG_KICK_ARM_V or faster — a person flinging a file, not one placing a window's
 * resize edge or a slider's thumb — so precise drags are never amplified and never jump.
 * One kick per press: a slow drag never trips it, and a pause does not re-arm it.
 */
const DRAG_KICK_MS: number = 110;
const DRAG_KICK_V: number = 2600;
/** The hand's own speed below which nothing is ever amplified. */
const DRAG_KICK_ARM_V: number = 500;
/** A drag burst must move this far before the kick can arm, so click jitter stays untouched. */
const DRAG_KICK_GATE_PX: number = 8;
/** A pause this long ends the burst, re-opening the travel gate for the next one. */
const DRAG_BURST_GAP_MS: number = 120;

function isSide(value: string): boolean {
  return SIDES.indexOf(value) >= 0;
}

export class KvmDriven {
  private send: (msg: Msg) => void;
  private onWhere: (where: string) => void;
  private onLock: (on: boolean) => void;
  private onNeedAuth: () => void;
  private onInputMethod: (im: string) => void;

  /** "Accept input from this Mac": when false, kvm.take is refused. */
  acceptInput: boolean = true;
  /** Cursor sharing on this pair; the Mac follows it (kvm.link). */
  linkOn: boolean = true;
  /** Pointer speed multiplier, like TwinDesk's own setting. */
  speed: number = 1;
  /** Wheel speed multiplier on top of the line/point conversion. */
  wheelSpeed: number = 1;
  /** TwinDesk's "Reverse scrolling": flips both axes. */
  invertScroll: boolean = false;
  /** Cursor lock: the pointer stays here, no return edge. */
  locked: boolean = false;

  private mode: string = 'home';
  private peerRoute: number = 0;
  private entrySide: string = 'left';
  private layoutSide: string = 'right';
  private mouse: boolean = true;

  /**
   * Pointer positions are kept in the display's own coordinate space, exactly the numbers
   * `display.getDefaultDisplaySync()` reports, because that is the space the injection API
   * accepts (see docs/protocol-notes.md). `density` only converts them to vp for reporting
   * and for the edge resistance.
   */
  private width: number = 1920;
  private height: number = 1080;
  private density: number = 1;
  private resistance: number = 24;

  private px: number = 960;
  private py: number = 540;
  private overflow: number = 0;

  private keysHeld: Map<string, string> = new Map<string, string>();
  private layout: KeyLayout = new KeyLayout();
  private inputMethod: string = '';
  private buttonsDown: Set<number> = new Set<number>();
  private warnedInjection: boolean = false;
  private wheelAccX: number = 0;
  private wheelAccY: number = 0;
  private pageAcc: number = 0;
  /**
   * The Mac delivers its pointer deltas in WebSocket bursts, so injecting each one the
   * moment it arrives floods the system with ~1000 events a second of 1-3px micro moves.
   * Real mice report 60-125 evenly spaced events a second, and apps read that cadence:
   * the file manager, for one, treats a slow crawl of tiny moves as drag-select and only
   * lifts the file when a single move is big enough. Deltas are therefore coalesced:
   * an injection runs at most once every MIN_INJECT_GAP_MS, carrying the accumulated
   * position, which restores a real-mouse cadence and per-event displacement.
   */
  private injectPending: boolean = false;
  private lastInjectX: number = -1;
  private lastInjectY: number = -1;
  private lastInjectMs: number = 0;
  /** Float position at the last flush: the base the drag kick's boost is computed from. */
  private lastFlushX: number = -1;
  private lastFlushY: number = -1;
  /** Drag kick state (see DRAG_KICK_MS above). */
  private dragKickOn: boolean = false;
  private dragKickStartMs: number = 0;
  private dragBurstPx: number = 0;
  private dragLastMoveMs: number = 0;

  constructor(send: (msg: Msg) => void, onWhere: (where: string) => void, onLock: (on: boolean) => void,
    onNeedAuth: () => void, onInputMethod: (im: string) => void) {
    this.send = send;
    this.onWhere = onWhere;
    this.onLock = onLock;
    this.onNeedAuth = onNeedAuth;
    this.onInputMethod = onInputMethod;
  }

  /** The active hardware layout, for moving Mac shortcuts to this layout's letter keys. */
  setKeyboardLayout(id: string): void {
    this.layout.setLayout(id);
  }

  get where(): string {
    return this.mode;
  }

  configure(width: number, height: number, density: number): void {
    this.width = Math.max(2, width);
    this.height = Math.max(2, height);
    this.density = density > 0 ? density : 1;
    // TwinDesk's own default is 24 points of resistance before the pointer goes home.
    this.resistance = 24 * this.density;
    this.px = Math.min(this.px, this.width - 1);
    this.py = Math.min(this.py, this.height - 1);
    Inject.setScreen(Math.round(this.width), Math.round(this.height));
    Log.add('Display ' + Math.round(this.width / this.density) + '×' + Math.round(this.height / this.density) +
      ' vp at ' + this.density.toFixed(2) + '×');
  }

  displays(): Msg {
    const d = new DisplayInfo();
    d.id = '0';
    d.name = 'HarmonyOS';
    d.x = 0;
    d.y = 0;
    // The Mac's crossing map works in points, so convert; the pointer itself stays in the
    // display's own units.
    d.w = Math.round(this.width / this.density);
    d.h = Math.round(this.height / this.density);
    d.scale = this.density;
    d.primary = true;
    const msg = new Msg(T.KVM_DISPLAYS);
    msg.displays = [d];
    return msg;
  }

  /** Returns true when the message was ours to handle. */
  handle(msg: Msg): boolean {
    switch (msg.t) {
      case T.KVM_TAKE:
        this.onTake(msg);
        return true;
      case T.KVM_RELEASE:
        this.onRelease(msg);
        return true;
      case T.KVM_LAYOUT: {
        const side = msg.pcSide ?? '';
        if (isSide(side)) {
          this.layoutSide = side;
        }
        return true;
      }
      case T.KVM_LOCK: {
        const on = msg.on === true;
        if (on !== this.locked) {
          this.locked = on;
          this.onLock(on);
        }
        return true;
      }
      case T.KVM_CAPS:
        this.applyCaps(msg.on === true);
        return true;
      case T.KVM_LINK: {
        const on = msg.on !== false;
        if (on !== this.linkOn) {
          this.linkOn = on;
          Log.add(on ? 'Cursor sharing is on at the other computer' : 'Cursor sharing is off at the other computer');
        }
        return true;
      }
      case T.K_MOVE:
        this.onMove(msg.dx ?? 0, msg.dy ?? 0);
        return true;
      case T.K_DOWN:
        this.onButton(msg.b ?? 0, true);
        return true;
      case T.K_UP:
        this.onButton(msg.b ?? 0, false);
        return true;
      case T.K_WHEEL:
        this.onWheel(msg.dx ?? 0, msg.dy ?? 0, msg.mode ?? 'line');
        return true;
      case T.K_KEY_DOWN:
        this.onKey(msg, true);
        return true;
      case T.K_KEY_UP:
        this.onKey(msg, false);
        return true;
      default:
        return false;
    }
  }

  /** Leaves driven mode locally (the setting was switched off, or the app is closing). */
  leave(): void {
    if (this.mode !== 'driven') {
      return;
    }
    const home = new Msg(T.KVM_HOME);
    home.route = this.peerRoute;
    home.offset = this.edgeOffset();
    this.send(home);
    this.sendCaps();
    this.toHome('home');
  }

  /** The session ended: drop everything held without telling a socket that is gone. */
  reset(): void {
    this.toHome('home');
  }

  private localSide(): string {
    switch (this.layoutSide) {
      case 'left':
        return 'right';
      case 'top':
        return 'bottom';
      case 'bottom':
        return 'top';
      default:
        return 'left';
    }
  }

  private onTake(msg: Msg): void {
    const route = msg.route ?? 0;
    if (this.mode === 'driven' && route <= this.peerRoute) {
      return;
    }
    if (!this.acceptInput) {
      this.refuse(route, Refuse.NOT_ALLOWED);
      Log.add('Refused the other computer: accepting input is off');
      return;
    }
    if (Inject.authorization() !== 2) {
      this.refuse(route, Refuse.NOT_ALLOWED);
      this.onNeedAuth();
      return;
    }
    const first = this.mode !== 'driven';
    if (first) {
      this.releaseAll();
    }
    this.peerRoute = route;
    this.mouse = msg.mouse !== false;
    this.overflow = 0;
    this.mode = 'driven';
    this.warnedInjection = false;
    this.wheelAccX = 0;
    this.wheelAccY = 0;
    this.pageAcc = 0;
    const accept = new Msg(T.KVM_ACCEPT);
    accept.route = route;
    this.send(accept);
    if (this.mouse) {
      const side = msg.side ?? this.localSide();
      this.place(isSide(side) ? side : this.localSide(), msg.offset ?? 0.5);
    }
    Log.add('The other computer took the pointer' + (this.mouse ? '' : ' (keyboard only)'));
    this.onWhere('driven');
  }

  private refuse(route: number, why: string): void {
    const msg = new Msg(T.KVM_REFUSE);
    msg.route = route;
    msg.why = why;
    this.send(msg);
  }

  private onRelease(msg: Msg): void {
    if (this.mode !== 'driven') {
      return;
    }
    if ((msg.route ?? 0) >= this.peerRoute) {
      this.toHome('home');
    }
  }

  private place(side: string, offset: number): void {
    const o = Math.min(1, Math.max(0, offset));
    const maxX = this.width - 1;
    const maxY = this.height - 1;
    switch (side) {
      case 'left':
        this.px = 1;
        this.py = o * this.height;
        break;
      case 'right':
        this.px = maxX;
        this.py = o * this.height;
        break;
      case 'top':
        this.px = o * this.width;
        this.py = 1;
        break;
      default:
        this.px = o * this.width;
        this.py = maxY;
        break;
    }
    this.px = Math.min(maxX, Math.max(1, this.px));
    this.py = Math.min(maxY, Math.max(1, this.py));
    this.entrySide = side;
    this.overflow = 0;
    this.injectPointer();
  }

  private onMove(dx: number, dy: number): void {
    if (this.mode !== 'driven' || !this.mouse) {
      return;
    }
    const maxX = this.width - 1;
    const maxY = this.height - 1;
    let x = this.px + dx * this.speed;
    let y = this.py + dy * this.speed;
    // How far the pointer was pushed past the edge that faces the Mac.
    let over = 0;
    switch (this.entrySide) {
      case 'left':
        over = 1 - x;
        break;
      case 'right':
        over = x - maxX;
        break;
      case 'top':
        over = 1 - y;
        break;
      default:
        over = y - maxY;
        break;
    }
    x = Math.min(maxX, Math.max(1, x));
    y = Math.min(maxY, Math.max(1, y));
    if (over > 0) {
      this.overflow += over;
    } else {
      this.overflow = 0;
    }
    this.px = x;
    this.py = y;
    this.scheduleInject();
    if (!this.locked && this.overflow >= this.resistance) {
      const home = new Msg(T.KVM_HOME);
      home.route = this.peerRoute;
      home.offset = this.edgeOffset();
      this.send(home);
      this.sendCaps();
      Log.add('Pointer back to the other computer');
      this.toHome('home');
    }
  }

  private edgeOffset(): number {
    let value = 0;
    if (this.entrySide === 'left' || this.entrySide === 'right') {
      value = this.py / this.height;
    } else {
      value = this.px / this.width;
    }
    return Math.min(1, Math.max(0, value));
  }

  private injectPointer(): void {
    const x = Math.round(this.px);
    const y = Math.round(this.py);
    this.lastInjectMs = Date.now();
    this.lastInjectX = x;
    this.lastInjectY = y;
    this.lastFlushX = this.px;
    this.lastFlushY = this.py;
    if (!Inject.moveTo(x, y) && !this.warnedInjection) {
      this.warnedInjection = true;
      Log.add('Injection refused: grant input injection first');
    }
  }

  /**
   * Coalesces move injections to a real-mouse cadence (see the field notes above). A delta
   * that arrives at least MIN_INJECT_GAP_MS after the previous injection goes straight
   * through; anything faster is folded into the pending position and flushed by a timer,
   * so the Mac's bursty stream is re-timed into 60-125 events a second.
   */
  private scheduleInject(): void {
    if (this.injectPending) {
      return;
    }
    const since = Date.now() - this.lastInjectMs;
    if (since >= MIN_INJECT_GAP_MS) {
      this.flushInject();
      return;
    }
    this.injectPending = true;
    setTimeout(() => {
      this.injectPending = false;
      this.flushInject();
    }, MIN_INJECT_GAP_MS - since);
  }

  private flushInject(): void {
    if (this.mode !== 'driven') {
      return;
    }
    if (this.lastFlushX < 0) {
      this.lastFlushX = this.px;
      this.lastFlushY = this.py;
    } else if (this.buttonsDown.size > 0 && this.mouse) {
      // Drag latch kick (see DRAG_KICK_MS above), applied to the coalesced delta — exactly
      // the move the target app will see — and written back into px/py so the tracked
      // position never drifts from the real cursor.
      const now = Date.now();
      const dx = this.px - this.lastFlushX;
      const dy = this.py - this.lastFlushY;
      const m = Math.sqrt(dx * dx + dy * dy);
      if (m > 0) {
        const dtMs = now - this.dragLastMoveMs;
        if (dtMs > DRAG_BURST_GAP_MS) {
          // A pause only ends the burst; the press keeps its one kick (see DRAG_KICK_MS).
          this.dragBurstPx = 0;
        }
        this.dragBurstPx += m;
        const kickPx = DRAG_KICK_V * Math.min(dtMs, 20) / 1000;
        let scale = 1;
        if (this.dragKickOn) {
          if (now - this.dragKickStartMs < DRAG_KICK_MS && m < kickPx) {
            scale = kickPx / m;
          }
        } else if (this.dragBurstPx >= DRAG_KICK_GATE_PX &&
          m * 1000 / Math.max(dtMs, 1) >= DRAG_KICK_ARM_V) {
          // The hand itself moves at fling speed: spend this press's kick, this frame too.
          this.dragKickOn = true;
          this.dragKickStartMs = now;
          if (m < kickPx) {
            scale = kickPx / m;
          }
        }
        if (scale !== 1) {
          const maxX = this.width - 1;
          const maxY = this.height - 1;
          this.px = Math.min(maxX, Math.max(1, this.lastFlushX + dx * scale));
          this.py = Math.min(maxY, Math.max(1, this.lastFlushY + dy * scale));
        }
        this.dragLastMoveMs = now;
      }
    }
    this.lastFlushX = this.px;
    this.lastFlushY = this.py;
    const x = Math.round(this.px);
    const y = Math.round(this.py);
    if (x === this.lastInjectX && y === this.lastInjectY) {
      return;
    }
    this.injectPointer();
  }

  private onButton(button: number, down: boolean): void {
    if (this.mode !== 'driven') {
      return;
    }
    // TwinDesk sends the platform's own order: 0 left, 1 right, 2 middle, 3 back, 4 forward.
    // The injection API uses 0 left, 1 middle, 2 right, 3 forward, 4 back (the DOM order).
    const mapped = BUTTONS[button];
    if (mapped === undefined) {
      return;
    }
    if (down) {
      this.buttonsDown.add(mapped);
    } else {
      this.buttonsDown.delete(mapped);
    }
    // Every press gets a fresh drag kick (see DRAG_KICK_MS above).
    this.dragKickOn = false;
    this.dragBurstPx = 0;
    // The button event lands at the last injected position, so a move still waiting on the
    // coalescing timer must go out first or the press would land at a stale point.
    this.flushInject();
    if (!Inject.button(mapped, down)) {
      Log.add('Button injection failed (' + mapped + ')');
    }
  }

  private onWheel(dx: number, dy: number, mode: string): void {
    if (this.mode !== 'driven') {
      return;
    }
    // Terminals (HiShell, less) ignore the wheel but scroll with PageUp/PageDown, so Shift
    // while scrolling means "page": the wheel stays a normal axis scroll otherwise. Shift is
    // released around the page key so the terminal sees a plain PageUp/PageDown, which is
    // what its own scrollback shortcut sends.
    const shifts = this.heldShiftKeys();
    if (shifts.length > 0) {
      this.onWheelAsPage(dx, dy, mode, shifts);
      return;
    }
    // TwinDesk's wire sign is the DOM one: positive dy scrolls down, positive dx scrolls
    // right. The injection API takes vp, positive upwards/leftwards for a scroll, so dy is
    // flipped and horizontal keeps its sign. A notched wheel reports lines, a trackpad
    // reports points; one line is about 40 vp (TwinDesk's Windows helper uses 40 px a line).
    let sx = this.invertScroll ? -dx : dx;
    let sy = this.invertScroll ? dy : -dy;
    if (mode === 'line') {
      sx = sx * LINE_VP;
      sy = sy * LINE_VP;
    }
    sx = Math.max(-2000, Math.min(2000, sx)) * this.wheelSpeed;
    sy = Math.max(-2000, Math.min(2000, sy)) * this.wheelSpeed;
    // Whole vp only: some apps (terminals, editors) scroll by whole steps and ignore a
    // sub-pixel axis value. The remainder is kept for the next event.
    this.wheelAccX += sx;
    this.wheelAccY += sy;
    const ix = Math.trunc(this.wheelAccX);
    const iy = Math.trunc(this.wheelAccY);
    if (ix === 0 && iy === 0) {
      return;
    }
    this.wheelAccX -= ix;
    this.wheelAccY -= iy;
    // The axis event lands at the last injected position; flush any coalesced move first.
    this.flushInject();
    if (!Inject.wheel(ix, iy)) {
      Log.add('Wheel injection failed');
    }
  }

  /** Shift keys this client is holding: Shift + wheel is the "page in a terminal" gesture. */
  private heldShiftKeys(): string[] {
    const out: string[] = [];
    if (this.keysHeld.has('ShiftLeft')) {
      out.push('ShiftLeft');
    }
    if (this.keysHeld.has('ShiftRight')) {
      out.push('ShiftRight');
    }
    return out;
  }

  /**
   * Terminals scroll by page and ignore axis events. One wheel notch is one page; on a
   * trackpad about 160 px of two-finger travel is one page.
   */
  private onWheelAsPage(dx: number, dy: number, mode: string, suppress: string[]): void {
    let delta = dy !== 0 ? dy : dx;
    if (this.invertScroll) {
      delta = -delta;
    }
    // Wire sign: positive scrolls down, so a positive accumulator pages down.
    const perPage = mode === 'line' ? 1 : 160;
    this.pageAcc = Math.max(-8, Math.min(8, this.pageAcc + delta / perPage));
    while (this.pageAcc >= 1) {
      this.pageAcc -= 1;
      this.tapPage(false, suppress);
    }
    while (this.pageAcc <= -1) {
      this.pageAcc += 1;
      this.tapPage(true, suppress);
    }
  }

  private tapPage(up: boolean, suppress: string[]): void {
    const code = up ? 'PageUp' : 'PageDown';
    // The user is holding Shift (that is the gesture): let it go for the key itself, then
    // put it back. The whole sequence runs in one turn, so the remote Shift state cannot
    // change in between.
    for (const held of suppress) {
      Inject.key(held, false);
    }
    const ok = Inject.key(code, true) && Inject.key(code, false);
    for (const held of suppress) {
      Inject.key(held, true);
    }
    if (!ok) {
      Log.add('Could not send ' + code);
    }
  }

  private onKey(msg: Msg, down: boolean): void {
    const code = msg.code ?? '';
    if (this.mode !== 'driven' || code.length === 0) {
      return;
    }
    // TwinDesk tags every typing key with the Mac's input-method language while one is active,
    // and leaves the field out when it is not: a typed key with no `im` means "back to no IME".
    if (down && msg.ch !== undefined) {
      this.setInputMethod(msg.im ?? '');
    }
    // Ctrl/Cmd + a letter is a shortcut: press this layout's key for that letter, not the Mac's
    // physical place (Cmd+Z on a German Mac is the Y key there).
    const target = this.layout.resolve(code, msg.ch ?? '', down);
    if (down) {
      this.keysHeld.set(code, target);
    } else {
      this.keysHeld.delete(code);
    }
    if (!Inject.key(target, down)) {
      Log.add('Unmapped key: ' + code);
    }
  }

  private setInputMethod(im: string): void {
    if (im === this.inputMethod) {
      return;
    }
    this.inputMethod = im;
    this.onInputMethod(im);
  }

  /** kvm.caps from the Mac (it just handed input over): turn our Caps Lock the same way. */
  private applyCaps(on: boolean): void {
    if (this.mode !== 'driven') {
      return;
    }
    if (Inject.capsLock() === on) {
      return;
    }
    if (!Inject.key('CapsLock', true) || !Inject.key('CapsLock', false)) {
      Log.add('Could not sync Caps Lock');
    }
  }

  /** Our input goes home: tell the Mac our Caps Lock (after kvm.home, like TwinDesk). */
  private sendCaps(): void {
    const caps = new Msg(T.KVM_CAPS);
    caps.on = Inject.capsLock();
    this.send(caps);
  }

  private toHome(where: string): void {
    this.releaseAll();
    this.mode = 'home';
    this.overflow = 0;
    if (this.locked) {
      this.locked = false;
      this.onLock(false);
    }
    this.onWhere(where);
  }

  private releaseAll(): void {
    this.keysHeld.forEach((target: string) => {
      Inject.key(target, false);
    });
    this.keysHeld.clear();
    this.layout.reset();
    this.setInputMethod('');
    this.buttonsDown.clear();
    Inject.releaseAll();
  }
}
